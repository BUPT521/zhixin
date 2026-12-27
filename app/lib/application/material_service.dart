import '../domain/models/question.dart' show QuestionText;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import '../domain/models/user_format_exception.dart';
import '../data/asset_store.dart';
import '../data/cloud/server_client.dart' show RequestCancelToken;
import '../data/db/write_transactions.dart';
import '../data/db/undo_changes.dart';
import '../data/repository/action_receipt_repository.dart';
import '../data/repository/link_repository.dart' show putLink;
import '../data/repository/material_repository.dart';
import '../domain/models/chat_message.dart' show MessageRole;
import '../domain/models/chat_message_payload.dart';
import '../domain/models/material.dart';
import '../domain/models/model_usage.dart';
import '../domain/models/server_models.dart';
import '../domain/models/study.dart' show Tag;
import '../domain/models/write_result.dart';
import '../domain/rules/attachments.dart' show pdfPageImagesDirName;
import '../domain/rules/read_visibility.dart';
import '../domain/rules/time_format.dart' show optionalDateTime;
import '../domain/rules/uuid_v5.dart';
import '../domain/rules/uuid_v7.dart';
import 'account_service.dart';
import 'docx_import.dart';
import 'pdf_import.dart';
import 'pdf_parse_cache.dart';
import 'pptx_import.dart';
import 'screen_tables.dart';
import 'service_runtime.dart';
import 'text_import.dart';
import 'user_failure.dart';

part 'pdf_range_job.dart';

/// 一页精细解析的结果。
///
/// [chargedPoints] 是这一次实际结算的积分，命中本机回执时为 0；[reusedPoints]
/// 是复用时此前已经结算的积分，没有复用时为空；两者用于界面区分“本次扣费”
/// 与“复用已扣费结果”。
typedef PdfRefineOutcome = ({
  MaterialPage page,
  double chargedPoints,
  double? reusedPoints,
  String? receiptId,
});

/// 一次笔记写入的结果：新建与追加共用这一份。
///
/// [created] 为真表示这次新建了一份笔记，为假表示把一段正文追加进了已有笔记；
/// [receiptId] 是 72 小时内可撤销的 `action_receipt` 主键，没有接回执仓库时为空。
class NoteWriteResult {
  const NoteWriteResult({
    required this.materialId,
    required this.title,
    required this.created,
    this.receiptId,
  });

  final String materialId;
  final String title;
  final bool created;
  final String? receiptId;
}

/// 笔记详情里的一条来源：`link.kind = origin` 指向的对象解析后的展示数据。
///
/// 笔记的每段转存各写一条 `origin`，因此一份笔记可以有多个来源；两端都未删除
/// 才算有效，来源被删除时 [deleted] 为真，界面显示“来源已删除”且不再提供跳转
/// （01“归属与关联”，清单 B4、B12）。
class NoteOrigin {
  const NoteOrigin({
    required this.table,
    required this.id,
    this.title = '',
    this.detail = '',
    this.pageNo,
    this.materialId,
    this.conversationId,
    this.messageRole,
    this.messageTime,
    this.citations = const [],
    this.deleted = false,
  });

  /// 目标表名；1.0 的笔记来源是 `message`、`question`、`material_page` 与
  /// `conversation`，其他表名按未知来源显示。
  final String table;
  final String id;
  final String title;
  final String detail;
  final MessageRole? messageRole;
  final DateTime? messageTime;
  final List<Citation> citations;

  /// `material_page` 来源的页码。
  final int? pageNo;

  /// `material_page` 来源所属的材料主键。
  final String? materialId;

  /// `message` 来源所在的讨论主键。
  final String? conversationId;

  final bool deleted;
}

/// 编辑期间另一处已更正或追加了正文。用户核对后可以基于新版本继续修改。
class MaterialEditConflict implements Exception {
  const MaterialEditConflict(this.latest);
  final MaterialPage latest;
}

/// 材料页的读写：本地导入、按页精细解析缓存、添加一页与更正页内文字。
class MaterialService {
  MaterialService({
    required this.materials,
    required this.transactions,
    required this.runtime,
    this.receipts,
    this.account,
    this.assets,
    this.confirmSpend,
  });

  final MaterialRepository materials;
  final WriteTransactions transactions;
  final ServiceRuntime runtime;
  final ActionReceiptRepository? receipts;
  final AccountService? account;
  final AssetStore? assets;
  final ConfirmSpend? confirmSpend;

  // 同一数据代次里，同一份 PDF 不并发做两次端侧解析。
  final _importing = <(int, String)>{};

  late final PdfParseCache _parseCache = PdfParseCache(
    filesDir: () => runtime.filesDir,
  );

  final _jobs = <String, PdfRangeJob>{};
  final _busy = <String>{};

  Future<PdfRangeJob> pdfJob(String materialId) async {
    final auth = account;
    final epoch = dataEpoch;
    final identity = auth?.identityEpoch;
    final user = (await auth?.snapshot())?.session?.userId;
    if (user == null ||
        auth == null ||
        auth.identityEpoch != identity ||
        dataEpoch != epoch) {
      throw const UserFailure('请先登录后再精细解析');
    }
    final material = await materials.byId(materialId);
    final hash = material?.sourceFileHash;
    if (hash == null || material?.sourceKind != MaterialSourceKind.pdf) {
      throw const UserFailure('缺少 PDF 原文件');
    }
    final key = sha256
        .convert(utf8.encode(jsonEncode([user, materialId, hash])))
        .toString();
    final job = _jobs.putIfAbsent(
      '$epoch-$identity-$key',
      () => PdfRangeJob._(
        this,
        materialId,
        hash,
        material!.effectiveTotalPages.clamp(0, 5000),
        epoch,
        identity!,
        File(path.join(runtime.filesDir, 'pdf_jobs', '$key.json')),
      ),
    );
    await job._ready;
    job._readChapters(material!.outlineJson);
    job._check();
    return job;
  }

  int get dataEpoch => runtime.dataEpoch;

  Future<List<Material>> list({String? goalId}) =>
      materials.list(goalId: goalId);

  Stream<List<Material>> watchList({String? goalId, ReadVisibility? visible}) =>
      runtime.watch(
        tables: ScreenTables.materialList,
        read: () => list(goalId: goalId),
        visible: visible,
      );

  Stream<Material?> watchMaterial(String id) =>
      runtime.watch(tables: ScreenTables.materialList, read: () => byId(id));

  Stream<List<MaterialPage>> watchPages(String materialId) => runtime.watch(
    tables: ScreenTables.materialPages,
    read: () => pages(materialId),
  );

  Future<Material?> byId(String id) => materials.byId(id);

  /// 删除一份材料：材料与它的页一起进入回收站，回执可按原页清单撤销。
  Future<WriteResult> delete(String materialId) async {
    final current = await materials.byId(materialId);
    if (current == null) return const WriteResult.skipped('这份材料已经不在');
    return transactions.run((txn) async {
      final deletionId = txn.stamp;
      final undo = UndoChanges(txn);
      await undo.captureTree('material', materialId, only: {'deleted_at'});
      final applied = await materials.delete(
        materialId,
        deletionId: deletionId,
        transaction: txn,
      );
      if (applied == null) return const WriteResult.skipped('这份材料已经不在');
      await receipts?.create(
        actionKind: 'delete_material',
        summary: '删除材料：${current.title}',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return txn.result();
    });
  }

  Future<({int? first, int? last})> pageBounds(String materialId) =>
      materials.pageBounds(materialId);

  Future<List<MaterialPage>> pages(String materialId) =>
      materials.pages(materialId);

  Future<MaterialPage?> page(String materialId, int pageNo) =>
      materials.page(materialId, pageNo);

  Future<String> create({
    required String title,
    MaterialSourceKind kind = MaterialSourceKind.text,
    String? sourceRef,
    String? goalId,
  }) {
    return transactions.run(
      (txn) => materials.create(
        title: title,
        kind: kind,
        sourceRef: sourceRef,
        goalId: goalId,
        transaction: txn,
      ),
    );
  }

  /// 新建一条笔记：写一份 `source_kind=note` 材料与正文所在的第 1 页。
  ///
  /// 笔记与导入材料同属知识沉淀载体，1.0.0 不另建笔记表，材料页签、检索与
  /// 引用都按普通材料处理（ADR-0154）。讨论页的“转存为笔记”与本页的
  /// “新建笔记”共用这一条写入；正文之后的改动走 [correctPage]，由它写
  /// `material_page` 与撤销回执。
  Future<String> saveAsNote({
    required String title,
    required String content,
    String? goalId,
  }) {
    final noteTitle = title.trim();
    final noteContent = content.trim();
    if (noteTitle.isEmpty) throw const UserFailure('笔记标题不能为空');
    if (noteContent.isEmpty) throw const UserFailure('笔记正文不能为空');
    return transactions.run(
      (txn) => materials.createWithPages(
        title: noteTitle,
        kind: MaterialSourceKind.manual,
        goalId: goalId,
        totalPages: 1,
        pages: [
          (
            pageNo: 1,
            content: noteContent,
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
        ],
        transaction: txn,
      ),
    );
  }

  /// 两段转存正文之间的分隔线；追加不拆新页，避免两台设备同时追加时撞页码。
  static const String noteBlockSeparator = '\n\n---\n\n';

  /// 追加到已有笔记的正文：上一段末尾接一条分隔线，再写这一段。
  static String appendNoteContent(String current, String block) {
    final head = current.trimRight();
    final tail = block.trim();
    if (tail.isEmpty) return head;
    return head.isEmpty ? tail : '$head$noteBlockSeparator$tail';
  }

  /// 写入一份新笔记：`source_kind=note` 材料、正文所在的第 1 页、消息图片、
  /// `origin` 来源与 72 小时内可撤销的回执整批落在同一个事务里。
  ///
  /// 讨论页转存与题目页存为笔记共用这一条写入；[originTable] 与 [originId]
  /// 声明这份笔记从哪来（`message/<id>` 或 `question/<id>`），没有来源时为空。
  Future<NoteWriteResult> writeNote({
    required String title,
    required String content,
    List<String> imageHashes = const [],
    String? goalId,
    String? originTable,
    String? originId,
    String? summary,
  }) {
    final noteTitle = title.trim();
    final noteContent = content.trim();
    if (noteTitle.isEmpty) throw const UserFailure('笔记标题不能为空');
    if (noteContent.isEmpty) throw const UserFailure('笔记正文不能为空');
    return transactions.run((txn) async {
      final undo = UndoChanges(txn);
      final materialId = await materials.createWithPages(
        title: noteTitle,
        kind: MaterialSourceKind.manual,
        goalId: goalId,
        totalPages: 1,
        pages: [
          (
            pageNo: 1,
            content: noteContent,
            label: null,
            imageHash: null,
            semanticBlocks: null,
          ),
        ],
        transaction: txn,
      );
      await undo.createdTree('material', materialId);
      await materials.setNoteImages(txn, materialId, imageHashes);
      if (originTable != null && originId != null) {
        await putLink(
          txn,
          'origin',
          'material',
          materialId,
          originTable,
          originId,
        );
      }
      final receiptId = await receipts?.create(
        actionKind: 'save_note',
        summary: summary ?? '存为笔记：$noteTitle',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return NoteWriteResult(
        materialId: materialId,
        title: noteTitle,
        created: true,
        receiptId: receiptId,
      );
    });
  }

  /// 把一段正文追加到已有笔记第 1 页的末尾（清单 B12）。
  ///
  /// 正文用 [noteBlockSeparator] 隔开，消息图片并入这一页的图片数组，另写一条
  /// `origin` 指向这段正文的来源；撤销回执记下页面的写前正文、图片与新增的
  /// 来源，撤销之后这一段与那条来源一起消失。正文按整行 LWW 合并：两台设备
  /// 离线同时追加同一份笔记时，同步后保留后写入的那一份。
  Future<NoteWriteResult> appendToNote({
    required String materialId,
    required String content,
    List<String> imageHashes = const [],
    String? originTable,
    String? originId,
    String? summary,
  }) async {
    final block = content.trim();
    if (block.isEmpty) throw const UserFailure('这段正文没有可以保存的内容');
    return transactions.run((txn) async {
      final material = await materials.rowInTransaction(txn, materialId);
      if (material == null || material.deletedAt != null) {
        throw const UserFailure('这份笔记已经不在');
      }
      if (material.sourceKind != MaterialSourceKind.manual.value) {
        throw const UserFailure('只能追加到笔记，材料请单独导入');
      }
      final pageId = materialPageId(materialId, 1);
      final page = await materials.pageById(pageId, transaction: txn);
      if (page == null || page.deletedAt != null) {
        throw const UserFailure('这份笔记还没有第 1 页');
      }
      final nextContent = appendNoteContent(page.content, block);
      final images = <String>[
        ...page.imageHashes,
        for (final hash in imageHashes)
          if (hash.trim().isNotEmpty && !page.imageHashes.contains(hash.trim()))
            hash.trim(),
      ];
      final undo = UndoChanges(txn);
      await undo.capture(
        'material_page',
        pageId,
        only: {'content', 'image_hashes_json'},
      );
      await undo.capture('material', materialId, only: {'updated_at'});
      await materials.correctPage(
        pageId: pageId,
        content: nextContent,
        label: page.label,
        transaction: txn,
      );
      if (images.length != page.imageHashes.length) {
        await materials.setNoteImages(txn, materialId, images);
      }
      if (originTable != null && originId != null) {
        await putLink(
          txn,
          'origin',
          'material',
          materialId,
          originTable,
          originId,
        );
      }
      final receiptId = await receipts?.create(
        actionKind: 'append_note',
        summary: summary ?? '追加到笔记：${material.title}',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return NoteWriteResult(
        materialId: materialId,
        title: material.title,
        created: false,
        receiptId: receiptId,
      );
    });
  }

  Stream<List<NoteOrigin>> watchNoteOrigins(String materialId) => runtime.watch(
    tables: ScreenTables.noteOrigins,
    read: () => noteOrigins(materialId),
  );

  /// 这份笔记的全部来源，按建立时间从早到晚；已删除的来源标成“来源已删除”。
  ///
  /// 只核对来源消息明确引用的页，不从笔记正文猜测出处。
  Future<List<NoteOrigin>> noteOrigins(String materialId) async {
    final rows = await materials.noteOrigins(materialId);
    final citations = await materials.citationsForReading({
      for (final row in rows)
        if (row.messageCitations case final raw?)
          row.targetId: ChatMessagePayload.decode(raw)?.citations ?? const [],
    });

    return rows.map((row) {
      final table = row.targetTable;
      final id = row.targetId;
      switch (table) {
        case 'message':
          final conversationId = row.messageConversationId;
          final title = (row.messageConversationTitle ?? '').trim();
          final deleted =
              row.messageDeletedAt != null ||
              conversationId == null ||
              row.messageConversationTitle == null ||
              row.messageConversationDeletedAt != null;
          return NoteOrigin(
            table: table,
            id: id,
            title: title,
            detail: deleted ? '' : trimOriginTitle(row.messageExcerpt ?? ''),
            messageRole: deleted
                ? null
                : MessageRole.fromValue(row.messageRole),
            messageTime: deleted
                ? null
                : optionalDateTime(row.messageCreatedAt),
            citations: [
              for (final citation in citations[id] ?? const <Citation>[])
                if (citation.materialId != materialId) citation,
            ],
            conversationId: conversationId,
            deleted: deleted,
          );
        case 'question':
          final body = QuestionText.decode(row.questionStem ?? '');
          final stem = body.title.isNotEmpty ? body.title : body.stem.trim();
          return NoteOrigin(
            table: table,
            id: id,
            title: stem.isEmpty ? '题目' : trimOriginTitle(stem),
            detail: '题目',
            deleted: row.questionStem == null || row.questionDeletedAt != null,
          );
        case 'material_page':
          final materialId = row.pageMaterialId;
          final pageNo = row.pageNo;
          final title = (row.pageMaterialTitle ?? '').trim();
          return NoteOrigin(
            table: table,
            id: id,
            title: title,
            detail: pageNo == null ? '材料页' : '第 $pageNo 页',
            pageNo: pageNo,
            materialId: materialId,
            deleted:
                materialId == null ||
                pageNo == null ||
                row.pageDeletedAt != null ||
                row.pageMaterialDeletedAt != null,
          );
        case 'conversation':
          final title = (row.conversationTitle ?? '').trim();
          return NoteOrigin(
            table: table,
            id: id,
            title: title,
            detail: '讨论',
            conversationId: id,
            deleted:
                row.conversationTitle == null ||
                row.conversationDeletedAt != null,
          );
        default:
          return NoteOrigin(table: table, id: id, deleted: true);
      }
    }).toList();
  }

  /// 来源标题：题干按一行显示，过长的部分截断；换行折成空格。
  static String trimOriginTitle(String text) {
    final line = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (line.runes.take(41).length <= 40) return line;
    return '${String.fromCharCodes(line.runes.take(39))}…';
  }

  Future<String> importMaterial({
    required String title,
    required List<MaterialPageDraft> pages,
    MaterialSourceKind kind = MaterialSourceKind.text,
    String? sourceRef,
    String? goalId,
    int? expectedEpoch,
  }) {
    return transactions.run((txn) {
      if (expectedEpoch != null && runtime.dataEpoch != expectedEpoch) {
        throw const UserFailure('数据版本已变更，请重新导入材料');
      }
      return materials.createWithPages(
        title: title,
        pages: pages,
        kind: kind,
        sourceRef: sourceRef,
        goalId: goalId,
        transaction: txn,
      );
    });
  }

  /// 只有用户选定的文本文件有原件。直接分享的文字仍按普通材料保存。
  Future<String> importTextFile({
    required TextImport document,
    required String title,
    required int expectedEpoch,
    String? goalId,
  }) {
    return transactions.run((txn) {
      if (runtime.dataEpoch != expectedEpoch) {
        throw const UserFailure('数据版本已变更，请重新选择文本文件');
      }
      return materials.createWithPages(
        title: title,
        kind: document.sourceKind,
        sourceRef: document.fileName,
        goalId: goalId,
        pages: document.pages,
        sourceFile: (
          name: document.fileName,
          hash: document.hash,
          bytes: document.bytes,
        ),
        transaction: txn,
      );
    });
  }

  Future<String> importDocx({
    required DocxImport document,
    required String title,
    required int expectedEpoch,
    String? goalId,
  }) {
    return transactions.run((txn) {
      if (runtime.dataEpoch != expectedEpoch) {
        throw const UserFailure('数据版本已变更，请重新选择 Word 文件');
      }
      return materials.createWithPages(
        title: title,
        kind: MaterialSourceKind.docx,
        sourceRef: document.fileName,
        goalId: goalId,
        pages: document.sections,
        sourceFile: (
          name: document.fileName,
          hash: document.hash,
          bytes: document.bytes,
        ),
        transaction: txn,
      );
    });
  }

  /// 把端侧解析好的 PPTX 按幻灯片顺序写成材料页。
  Future<String> importPptx({
    required PptxImport document,
    required String title,
    required int expectedEpoch,
    String? goalId,
  }) {
    return transactions.run((txn) {
      if (runtime.dataEpoch != expectedEpoch) {
        throw const UserFailure('数据版本已变更，请重新选择 PPT 文件');
      }
      return materials.createWithPages(
        title: title,
        kind: MaterialSourceKind.pptx,
        sourceRef: document.fileName,
        goalId: goalId,
        pages: document.pages,
        totalPages: document.pages.length,
        sourceFile: (
          name: document.fileName,
          hash: document.hash,
          bytes: document.bytes,
        ),
        transaction: txn,
      );
    });
  }

  /// 端侧用 PDFium 逐页读取文字层并导入；不登录、不联网、不消耗积分。
  ///
  /// 扫描页保留为空正文。精细解析由 [refinePdfPage] 在用户选择某一页后发起。
  Future<({String materialId, int pageCount})> importPdf({
    required String fileName,
    Uint8List? bytes,
    Stream<List<int>>? stream,
    String? title,
    String? goalId,
    int? expectedEpoch,
    PdfImportTask? task,
    void Function(int loaded, int total)? onProgress,
  }) async {
    final epoch = expectedEpoch ?? runtime.dataEpoch;
    _checkPdfImport(epoch, task);
    if ((stream == null) == (bytes == null)) {
      throw ArgumentError('请选择一种 PDF 输入方式');
    }
    final temp = stream == null
        ? null
        : await Directory.systemTemp.createTemp('zhixin-pdf-');
    try {
      File? file;
      if (stream != null) {
        task?.throwIfCancelled();
        file = File(path.join(temp!.path, 'source.pdf'));
        var length = 0;
        await stream
            .map((chunk) {
              task?.throwIfCancelled();
              length += chunk.length;
              if (length > maxPdfBytes) {
                throw const UserFormatException('PDF 文件超过 512 MB 限制');
              }
              return chunk;
            })
            .pipe(file.openWrite());
        task?.throwIfCancelled();
      }
      final hash = file == null
          ? sha256.convert(bytes!).toString()
          : await AssetStore.hashFile(file);
      final key = (epoch, hash);
      if (!_importing.add(key)) throw const UserFailure('此 PDF 正在导入');
      try {
        final parsed = await PdfImport.read(
          fileName,
          bytes,
          file: file,
          hash: hash,
          task: task,
          onProgress: onProgress,
        );
        _checkPdfImport(epoch, task);
        final defaultTitle = title?.trim().isNotEmpty == true
            ? title!.trim()
            : fileName.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');
        final materialId = await transactions.run((txn) async {
          _checkPdfImport(epoch, task);
          return materials.createWithPages(
            title: defaultTitle,
            kind: MaterialSourceKind.pdf,
            sourceRef: fileName,
            goalId: goalId,
            outlineJson: parsed.outlineJson,
            totalPages: parsed.pages.length,
            pages: parsed.pages,
            sourceFile: file == null
                ? (name: fileName, hash: parsed.hash, bytes: bytes!)
                : null,
            sourceDisk: file == null
                ? null
                : (name: fileName, hash: hash, file: file),
            transaction: txn,
          );
        });
        return (materialId: materialId, pageCount: parsed.pages.length);
      } finally {
        _importing.remove(key);
      }
    } finally {
      if (temp != null) await temp.delete(recursive: true);
    }
  }

  static Future<void> _deleteTempFile(File? file) async {
    if (file == null) return;
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  void _checkPdfImport(int epoch, PdfImportTask? task) {
    task?.throwIfCancelled();
    if (runtime.dataEpoch != epoch) {
      throw const UserFailure('数据版本已变更，请重新导入材料');
    }
  }

  /// 对一份 PDF 的某一页发起云端精细解析，成功后只替换该页并保留原页码。
  ///
  /// 轻量正文在请求前已可用；未登录、未授权联网、积分不足或上游失败时都不会
  /// 改动已有正文。成功回执先按账号、文件哈希与页范围落盘，本机写入成功才删，
  /// 避免写入中断后用户重试时再次扣分。
  Future<PdfRefineOutcome> refinePdfPage({
    required String materialId,
    required int pageNo,
    int? expectedEpoch,
    ({String? hash, MaterialPage page})? confirmed,
  }) async {
    if (!_busy.add(materialId)) throw const UserFailure('这份材料正在精细解析');
    try {
      return await _refine(
        materialId,
        pageNo,
        expectedEpoch,
        null,
        confirmed: confirmed,
      );
    } finally {
      _busy.remove(materialId);
    }
  }

  Future<PdfRefineOutcome> _refine(
    String materialId,
    int pageNo,
    int? expectedEpoch,
    PdfRangeJob? job, {
    ({String? hash, MaterialPage page})? confirmed,
  }) async {
    final accountService = account;
    if (accountService == null) {
      throw const UserFailure('精细解析需要登录、联网并消耗积分');
    }
    if (!accountService.networkAllowed) {
      throw const UserFailure('尚未允许联网，可以继续离线阅读轻量解析的正文');
    }
    // 在读取材料、页码与原件之前先记下代次、身份与授权：读取期间的切换要被后续
    // 复核发现；如果等读完再记，切换后的新身份就会被当成这次解析的基线。
    final epoch = expectedEpoch ?? runtime.dataEpoch;
    final identity = accountService.identityEpoch;
    void checkCurrent() {
      if (job?.cancelling == true) {
        throw const ServerProblem.cancelled('已取消，可继续未完成页');
      }
      if (runtime.dataEpoch != epoch ||
          accountService.identityEpoch != identity ||
          accountService.disposed ||
          !accountService.networkAllowed) {
        throw const UserFailure('数据、账号或联网授权已变更，请重新发起精细解析');
      }
    }

    checkCurrent();
    final material = await materials.byId(materialId);
    if (material == null) throw const UserFailure('这份材料已经不在');
    if (material.sourceKind != MaterialSourceKind.pdf) {
      throw const UserFailure('只有 PDF 材料支持精细解析');
    }
    final page =
        job?._original.remove(pageNo) ??
        await materials.page(materialId, pageNo);
    if (page == null) throw const UserFailure('这一页已经不在');
    final hash = material.sourceFileHash;
    // 确认窗口打开期间，其他设备可能更正了正文或替换了原件。
    if (confirmed != null &&
        (confirmed.hash != hash ||
            confirmed.page.id != page.id ||
            confirmed.page.content != page.content)) {
      throw const UserFailure('原件或本页正文已变更，请核对后重新发起精细解析');
    }
    if (hash == null) {
      throw const UserFailure('原始 PDF 文件不在本机，无法精细解析');
    }
    if (job != null && job._hash != hash) {
      throw const UserFailure('原件已变更');
    }
    final source = job?._source ?? await materials.fileForHash(hash);
    if (job?._source == null) {
      if (!await source.exists()) {
        throw const UserFailure('原始 PDF 文件不在本机，无法精细解析');
      }
      if (await AssetStore.hashFile(source) != hash) {
        throw const UserFailure('原始 PDF 文件校验失败，请重新导入这份材料');
      }
      job?._source = source;
    }
    checkCurrent();
    final userId = (await accountService.snapshot()).session?.userId;
    if (userId == null) {
      throw const UserFailure('精细解析需要登录、联网并消耗积分');
    }
    checkCurrent();
    final pending = job?._batch.remove(pageNo);
    ServerPdfParseResult? parsed = pending;
    double? reusedPoints;
    if (parsed == null) {
      final receipt = await _parseCache.readBatchCovering(userId, hash, pageNo);
      if (receipt != null) {
        if (receipt.pageFrom == receipt.pageTo) {
          parsed = receipt.result;
          reusedPoints = parsed.costPoints;
        } else if (job != null) {
          final nonEmpty = <int>{};
          var alreadyCharged = false;
          for (var n = receipt.pageFrom; n <= receipt.pageTo; n++) {
            if (job._done.contains(n)) {
              alreadyCharged = true;
              continue;
            }
            final result = ServerPdfParseResult(
              pages: receipt.result.pages.where((p) => p.pageNo == n).toList(),
              costPoints: 0,
            );
            job._batch[n] = result;
            if (result.pages.any((p) => p.content.trim().isNotEmpty)) {
              nonEmpty.add(n);
            }
          }
          job._registerReceipt(
            receipt.pageFrom,
            receipt.pageTo,
            nonEmpty,
            costPoints: alreadyCharged ? 0 : receipt.result.costPoints,
          );
          job._reusedFromDisk.addAll(nonEmpty);
          job._reusedFromDisk.remove(pageNo);
          parsed = job._batch.remove(pageNo);
          reusedPoints = 0;
        } else {
          parsed = ServerPdfParseResult(
            pages: receipt.result.pages
                .where((p) => p.pageNo == pageNo)
                .toList(),
            costPoints: 0,
          );
          reusedPoints = 0;
        }
      }
    }
    if (parsed == null) {
      var last = pageNo;
      if (job != null) {
        final end = job._end(pageNo);
        while (last < end && !job.cancelling) {
          final next = last + 1;
          if (job._done.contains(next) ||
              job._batch.containsKey(next) ||
              await _parseCache.readBatchCovering(userId, hash, next) != null) {
            break;
          }
          final original = await materials.page(materialId, next);
          if (original == null) break;
          job._original[next] = original;
          last = next;
        }
      }
      if (job?._uploaded != true) {
        checkCurrent();
        await accountService.ensureBlobUploaded(
          hash,
          source,
          onProgress: job?._setUploadProgress,
          cancelToken: job?._cancelToken,
          beforeSend: checkCurrent,
        );
        job?._setUploadProgress(0, 0);
        checkCurrent();
        job?._uploaded = true;
      }
      final task = job?._usageTask ?? UsageTask('pdf');
      final confirm = confirmSpend;
      var ceiling = job?._maxPoints;
      // 先核对原件与可复用页。整段只报价一次，后续拆批保留原授权。
      if (confirm != null && ceiling == null) {
        final end = job?.to ?? last;
        final estimate = await accountService.call((client, token) {
          checkCurrent();
          return client.estimatePdf(
            token,
            sha256: hash,
            pageFrom: pageNo,
            pageTo: end,
            taskHeaders: task.headers('estimate'),
            cancelToken: job?._cancelToken,
          );
        });
        checkCurrent();
        if (!estimate.maxPoints.isFinite ||
            estimate.maxPoints > 1000000 ||
            estimate.maxPoints < 0 ||
            estimate.missing < 0 ||
            estimate.reused < 0 ||
            estimate.missing + estimate.reused != end - pageNo + 1) {
          throw const UserFailure('未能核对解析页数和积分，请稍后再试');
        }
        ceiling = estimate.maxPoints.ceil();
        if (estimate.missing > 0 &&
            !await confirm(
              SpendRequest(
                purpose: 'pdf',
                estimate: estimate.maxPoints,
                newPages: estimate.missing,
                reusedPages: estimate.reused,
                pageFrom: pageNo,
                pageTo: end,
                needPaid: false,
              ),
            )) {
          throw const ServerProblem.cancelled();
        }
        checkCurrent();
        job?._maxPoints = ceiling;
      }
      var step = task.nextStep();
      parsed = await accountService.call<ServerPdfParseResult>((
        client,
        token,
      ) async {
        // 服务端因结果超过 64 MiB 或缺页超过 32 段返回 413 时，自动二分缩小批次重试。
        while (true) {
          checkCurrent();
          try {
            return await client.parsePdf(
              token,
              sha256: hash,
              pageFrom: pageNo,
              pageTo: last,
              taskHeaders: task.headers(step, ceiling: ceiling),
              cancelToken: job?._cancelToken,
            );
          } on ServerProblem catch (error) {
            checkCurrent();
            if (error.code == 'quota_exceeded' &&
                error.extra['reason'] == 'consent' &&
                !task.paidAllowed &&
                ceiling != null &&
                ceiling > 0 &&
                await task.authorize(ceiling, confirm)) {
              continue;
            }
            if (error.code == 'task_conflict') {
              try {
                await accountService.taskReceipt(task.id);
              } catch (_) {
                // 回执尚不可读时同样不能重新解析。
              }
            }
            if (error.status == 413 &&
                error.code == 'payload_too_large' &&
                last > pageNo) {
              last = (pageNo + last) ~/ 2;
              step = task.nextStep();
              continue;
            }
            rethrow;
          }
        }
      });
      if (job != null && last > pageNo) {
        // 服务端按整批结算，费用延迟到本批首个成功落库页计入任务；
        // 单份整批回执只在所有非空页落库后删除一次。
        final nonEmpty = <int>{};
        final receiptPages = <ServerPdfParsePage>[];
        for (var n = pageNo; n <= last; n++) {
          final pageItems = parsed.pages.where((p) => p.pageNo == n).toList();
          final result = ServerPdfParseResult(pages: pageItems, costPoints: 0);
          job._batch[n] = result;
          if (pageItems.any((p) => p.content.trim().isNotEmpty)) {
            nonEmpty.add(n);
            receiptPages.addAll(pageItems);
          }
        }
        if (nonEmpty.isNotEmpty) {
          await _parseCache.write(
            userId,
            hash,
            pageNo,
            last,
            ServerPdfParseResult(
              pages: receiptPages,
              costPoints: parsed.costPoints,
            ),
          );
          job._registerReceipt(
            pageNo,
            last,
            nonEmpty,
            costPoints: parsed.costPoints,
          );
        }
        await job._save();
        parsed = job._batch.remove(pageNo)!;
      } else if (parsed.pages.any(
        (p) => p.pageNo == pageNo && p.content.trim().isNotEmpty,
      )) {
        await _parseCache.write(userId, hash, pageNo, pageNo, parsed);
      }
    }
    checkCurrent();
    final refined = parsed.pages
        .where((item) => item.pageNo == pageNo)
        .firstOrNull;
    final refinedText = refined?.content.trim() ?? '';
    if (refinedText.isEmpty) {
      if (job != null) {
        await job._consumeReceipt(userId, hash, pageNo, _parseCache);
        throw const _EmptyPage();
      }
      await _parseCache.remove(userId, hash, pageNo, pageNo);
    }
    var imageHash = refined?.imageHash?.trim() ?? '';
    File? imageFile;
    if (imageHash.isNotEmpty && assets != null) {
      File? target;
      try {
        final imageDir = await Directory(
          path.join(runtime.filesDir, pdfPageImagesDirName),
        ).create(recursive: true);
        target = File(
          path.join(imageDir.path, '${imageHash}_${newUuidV7()}.tmp'),
        );
        await accountService.call((client, token) {
          checkCurrent();
          return client.blobDownloadFile(
            token,
            imageHash,
            target!,
            cancelToken: job?._cancelToken,
          );
        });
        imageFile = target;
      } on UserFailure {
        await _deleteTempFile(target);
        rethrow;
      } catch (_) {
        await _deleteTempFile(target);
        // 正文是精细解析的主要交付；页图下载失败不丢弃已获得并计费的正文。
        imageFile = null;
      }
    }
    if (imageFile == null) imageHash = '';
    ({MaterialPage page, String? receiptId}) result;
    try {
      checkCurrent();
      if (imageFile != null && assets != null) {
        await assets!.putFile(
          materials.executor,
          imageHash,
          imageFile,
          verified: true,
          move: true,
        );
      }
      result = await transactions.run((txn) async {
        checkCurrent();
        final current = await materials.pageById(page.id, transaction: txn);
        if (current == null) throw const UserFailure('这一页已经不在');
        if (current.content != page.content) {
          throw const UserFailure('这一页在精细解析期间已修改，结果没有覆盖');
        }
        final nextContent = refinedText.isEmpty ? current.content : refinedText;
        final nextLabel = current.label.trim().isEmpty
            ? (refined?.label.trim() ?? '')
            : current.label;
        final nextImageHash = imageFile == null ? current.imageHash : imageHash;
        final changed =
            nextContent != current.content ||
            nextLabel != current.label ||
            nextImageHash != current.imageHash;
        if (!changed) {
          return (page: current, receiptId: null as String?);
        }
        final undo = UndoChanges(txn);
        await undo.capture(
          'material_page',
          page.id,
          only: {'content', 'label', 'image_hashes_json'},
        );
        checkCurrent();
        await materials.replacePageContent(
          pageId: page.id,
          content: nextContent,
          label: nextLabel,
          imageHash: nextImageHash,
          updateImage: nextImageHash != current.imageHash,
          transaction: txn,
        );
        final receiptId = await receipts?.create(
          actionKind: 'correct_material_page',
          summary: '精细解析第 $pageNo 页',
          undoPayloadJson: await undo.encode(),
          transaction: txn,
        );
        final updated = await materials.pageById(page.id, transaction: txn);
        checkCurrent();
        return (page: updated ?? current, receiptId: receiptId);
      });
    } finally {
      await _deleteTempFile(imageFile);
    }
    final wasReused =
        reusedPoints != null || (job?._reusedFromDisk.remove(pageNo) ?? false);
    final pendingBatchCost = job?._takePendingBatchCost(pageNo);
    final chargedPoints =
        pendingBatchCost ?? (wasReused ? 0.0 : parsed.costPoints);
    await job?._success(pageNo, chargedPoints, wasReused: wasReused);
    if (job != null) {
      await job._consumeReceipt(userId, hash, pageNo, _parseCache);
    } else {
      await _parseCache.remove(userId, hash, pageNo, pageNo);
    }
    return (
      page: result.page,
      chargedPoints: chargedPoints,
      reusedPoints: reusedPoints,
      receiptId: result.receiptId,
    );
  }

  Future<String> _storeImage(WriteTransaction txn, String path) async {
    final file = File(path);
    if (await file.length() == 0) throw const UserFailure('图片为空，请重新选择');
    final hash = await AssetStore.hashFile(file);
    await (assets ?? AssetStore(filesDir: runtime.filesDir)).putFile(
      txn.executor,
      hash,
      file,
    );
    return hash;
  }

  /// 每张图片单独成页。识别失败时仍可只保留原图，移除图片后也可只留更正过的正文。
  Future<String> importImagePages({
    required List<({String? path, String content})> pages,
    required int expectedEpoch,
    required String title,
    required bool note,
    String? sourceRef,
    String? goalId,
  }) {
    return transactions.run((txn) async {
      void checkSpace() {
        if (dataEpoch != expectedEpoch) {
          throw const UserFailure('数据版本已变更，请重新导入材料');
        }
      }

      checkSpace();
      final drafts = <MaterialPageDraft>[];
      for (final page in pages) {
        if (page.path == null && page.content.trim().isEmpty) continue;
        drafts.add((
          pageNo: drafts.length + 1,
          content: page.content.trim(),
          label: null,
          imageHash: page.path == null
              ? null
              : await _storeImage(txn, page.path!),
          semanticBlocks: null,
        ));
      }
      checkSpace();
      if (drafts.isEmpty) throw const UserFailure('请添加图片或填写正文');
      final hasImage = drafts.any((p) => p.imageHash != null);
      return materials.createWithPages(
        title: title,
        kind: note
            ? MaterialSourceKind.manual
            : hasImage
            ? MaterialSourceKind.image
            : MaterialSourceKind.text,
        sourceRef: sourceRef,
        goalId: goalId,
        totalPages: drafts.length,
        pages: drafts,
        transaction: txn,
      );
    });
  }

  Future<String> addPage({
    required String materialId,
    required int pageNo,
    required String content,
    String? label,
    String? imagePath,
    int? expectedEpoch,
  }) {
    return transactions.run((txn) async {
      if (expectedEpoch != null && dataEpoch != expectedEpoch) {
        throw const UserFailure('数据版本已变更，请重新添加这一页');
      }
      return materials.addPage(
        materialId: materialId,
        pageNo: pageNo,
        content: content,
        label: label,
        imageHash: imagePath == null ? null : await _storeImage(txn, imagePath),
        transaction: txn,
      );
    });
  }

  Future<WriteResult> setGoal(String materialId, String? goalId) =>
      transactions.run((txn) async {
        await materials.setGoal(materialId, goalId, transaction: txn);
        return txn.result();
      });

  /// 整体替换材料的标签列表（清单 B5），常用与非常用标签一起写。
  Future<WriteResult> setTags(String materialId, List<Tag> tags) {
    return transactions.run((txn) async {
      final material = await materials.byId(materialId);
      if (material == null) throw const UserFailure('这份材料已经不在');
      final undo = UndoChanges(txn);
      await undo.capture('material', materialId, only: {'updated_at'});
      await materials.setTagList(materialId, tags, transaction: txn);
      final receiptId = await receipts?.create(
        actionKind: 'set_material_tags',
        summary: tags.isEmpty
            ? '清空材料标签'
            : '更新材料标签（${tags.take(2).map((tag) => tag.title).join('、')}'
                  '${tags.length > 2 ? ' 等 ${tags.length} 个' : ''}）',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return receiptId == null
          ? txn.result()
          : WriteResult.applied(receiptId: receiptId);
    });
  }

  /// 给材料补一个标签。
  Future<WriteResult> addTag(String materialId, Tag tag) {
    return transactions.run((txn) async {
      final undo = UndoChanges(txn);
      await undo.capture('material', materialId, only: {'updated_at'});
      await materials.addTag(materialId, tag, transaction: txn);
      final receiptId = await receipts?.create(
        actionKind: 'add_material_tag',
        summary: '给材料加标签：${tag.title}',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return receiptId == null
          ? txn.result()
          : WriteResult.applied(receiptId: receiptId);
    });
  }

  /// 从材料上移除一个标签；标签本身不删除。
  Future<WriteResult> removeTag(String materialId, String tagId) {
    return transactions.run((txn) async {
      final undo = UndoChanges(txn);
      await undo.capture('material', materialId, only: {'updated_at'});
      await materials.removeTag(materialId, tagId, transaction: txn);
      final receiptId = await receipts?.create(
        actionKind: 'remove_material_tag',
        summary: '移除材料标签',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return receiptId == null
          ? txn.result()
          : WriteResult.applied(receiptId: receiptId);
    });
  }

  /// 记下这份材料最近读到的页码；只推进阅读位置，不写学习时长或回执。
  Future<void> markRead(String materialId, int pageNo) {
    if (pageNo < 1) return Future.value();
    return transactions.run(
      (txn) => materials.setLastReadPage(materialId, pageNo, transaction: txn),
    );
  }

  Future<WriteResult> correctPage({
    required MaterialPage page,
    required String corrected,
  }) {
    final text = corrected.trim();
    if (text.isEmpty) throw const UserFailure('这一页还没有内容');
    return transactions.run((txn) async {
      final current = await materials.pageById(page.id, transaction: txn);
      if (current == null) throw const UserFailure('这一页已不存在');
      if (current.content == text) {
        return const WriteResult.skipped('这一页的内容没有变化');
      }
      if (current.content != page.content) throw MaterialEditConflict(current);
      final undo = UndoChanges(txn);
      await undo.capture('material_page', page.id, only: {'content', 'label'});
      await materials.correctPage(
        pageId: page.id,
        content: text,
        label: current.label,
        transaction: txn,
      );
      await receipts?.create(
        actionKind: 'correct_material_page',
        summary: '更正材料第 ${current.pageNo} 页',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return txn.result();
    });
  }
}
