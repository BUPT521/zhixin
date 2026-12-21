import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import '../data/asset_store.dart';
import '../data/db/write_transactions.dart';
import '../data/repository/action_receipt_repository.dart';
import '../data/repository/material_repository.dart';
import '../domain/models/material.dart';
import '../domain/models/server_models.dart';
import '../domain/models/write_result.dart';
import '../domain/rules/read_visibility.dart';
import '../domain/rules/uuid_v7.dart';
import 'account_service.dart';
import 'docx_import.dart';
import 'pdf_import.dart';
import 'pdf_parse_cache.dart';
import 'pptx_import.dart';
import 'screen_tables.dart';
import 'service_runtime.dart';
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

/// 材料页的读写：本地导入、按页精细解析缓存、添加一页与更正页内文字。
class MaterialService {
  MaterialService({
    required this.materials,
    required this.transactions,
    required this.runtime,
    this.receipts,
    this.account,
    this.assets,
  });

  final MaterialRepository materials;
  final WriteTransactions transactions;
  final ServiceRuntime runtime;
  final ActionReceiptRepository? receipts;
  final AccountService? account;
  final AssetStore? assets;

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
      final deletionId = newUuidV7();
      final applied = await materials.delete(
        materialId,
        deletionId: deletionId,
        transaction: txn,
      );
      if (applied == null) return const WriteResult.skipped('这份材料已经不在');
      await receipts?.create(
        actionKind: 'delete_material',
        summary: '删除材料：${current.title}',
        undoPayloadJson: jsonEncode({
          'op': 'soft_delete',
          'table': 'material',
          'row_id': materialId,
          'deletion_id': deletionId,
        }),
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

  /// 新建一条笔记：写一份 `source_kind=manual` 材料与正文所在的第 1 页。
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
    required Uint8List bytes,
    String? title,
    String? goalId,
    int? expectedEpoch,
    PdfImportTask? task,
    void Function(int loaded, int total)? onProgress,
  }) async {
    final epoch = expectedEpoch ?? runtime.dataEpoch;
    _checkImportEpoch(epoch);
    final key = (epoch, sha256.convert(bytes).toString());
    if (!_importing.add(key)) throw const UserFailure('此 PDF 正在导入');
    try {
      final parsed = await PdfImport.read(
        fileName,
        bytes,
        task: task,
        onProgress: onProgress,
      );
      _checkImportEpoch(epoch);
      final defaultTitle = title?.trim().isNotEmpty == true
          ? title!.trim()
          : fileName.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');
      final materialId = await transactions.run((txn) async {
        _checkImportEpoch(epoch);
        return materials.createWithPages(
          title: defaultTitle,
          kind: MaterialSourceKind.pdf,
          sourceRef: fileName,
          goalId: goalId,
          outlineJson: parsed.outlineJson,
          totalPages: parsed.pages.length,
          parseStatus: MaterialParseStatus.ready,
          pages: parsed.pages,
          sourceFile: (name: fileName, hash: parsed.hash, bytes: bytes),
          transaction: txn,
        );
      });
      return (materialId: materialId, pageCount: parsed.pages.length);
    } finally {
      _importing.remove(key);
    }
  }

  void _checkImportEpoch(int epoch) {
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
  }) async {
    if (!_busy.add(materialId)) throw const UserFailure('这份材料正在精细解析');
    try {
      return await _refine(materialId, pageNo, expectedEpoch, null);
    } finally {
      _busy.remove(materialId);
    }
  }

  Future<PdfRefineOutcome> _refine(
    String materialId,
    int pageNo,
    int? expectedEpoch,
    PdfRangeJob? job,
  ) async {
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
    final page = await materials.page(materialId, pageNo);
    if (page == null) throw const UserFailure('这一页已经不在');
    final bytes = job?._bytes ?? await materials.sourceFileBytes(materialId);
    if (bytes == null) {
      throw const UserFailure('原始 PDF 文件不在本机，无法精细解析');
    }
    final hash = job?._bytes == null
        ? sha256.convert(bytes).toString()
        : job!._hash;
    if (job != null) {
      job._check();
      if (job._hash != hash) throw const UserFailure("原件已变更");
      job._bytes = bytes;
    }
    if (material.sourceFileHash != null && material.sourceFileHash != hash) {
      throw const UserFailure('原始 PDF 文件校验失败，请重新导入这份材料');
    }
    checkCurrent();
    final userId = (await accountService.snapshot()).session?.userId;
    if (userId == null) {
      throw const UserFailure('精细解析需要登录、联网并消耗积分');
    }
    checkCurrent();
    var parsed = await _parseCache.read(userId, hash, pageNo, pageNo);
    // 命中本机回执说明这一页此前已经结算过，这次只把结果写进材料，不再请求解析。
    final reusedPoints = parsed?.costPoints;
    if (parsed == null) {
      parsed = await accountService.call<ServerPdfParseResult>((
        client,
        token,
      ) async {
        checkCurrent();
        if (job?.cancelling == true) throw const UserFailure('已取消，可继续未完成页');
        final existing = job?._uploaded == true
            ? {hash}
            : await client.blobsExist(token, [hash]);
        if (!existing.contains(hash)) {
          checkCurrent();
          await client.blobUpload(token, hash, bytes);
        }
        checkCurrent();
        if (job?.cancelling == true) throw const UserFailure('已取消，可继续未完成页');
        job?._uploaded = true;
        return client.parsePdf(
          token,
          sha256: hash,
          pageFrom: pageNo,
          pageTo: pageNo,
        );
      });
      if (parsed.pages.any(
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
      await _parseCache.remove(userId, hash, pageNo, pageNo);
      if (job != null) throw const _EmptyPage();
    }
    var imageHash = refined?.imageHash?.trim() ?? '';
    Uint8List? imageBytes;
    if (imageHash.isNotEmpty) {
      try {
        final downloaded = await accountService.call((client, token) {
          checkCurrent();
          return client.blobDownload(token, imageHash);
        });
        if (sha256.convert(downloaded).toString() == imageHash) {
          imageBytes = downloaded;
        }
      } on UserFailure {
        rethrow;
      } catch (_) {
        // 正文是精细解析的主要交付；页图下载失败不丢弃已获得并计费的正文。
        imageBytes = null;
      }
    }
    if (imageBytes == null) imageHash = '';
    // 没有附件仓库时不把页图哈希写进材料页，避免留下无法读取的页图引用。
    if (assets == null) {
      imageBytes = null;
      imageHash = '';
    }
    checkCurrent();
    final result = await transactions.run((txn) async {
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
      final nextImageHash = imageBytes == null ? current.imageHash : imageHash;
      final changed =
          nextContent != current.content ||
          nextLabel != current.label ||
          nextImageHash != current.imageHash;
      if (!changed) {
        return (page: current, receiptId: null as String?);
      }
      if (imageBytes != null && assets != null) {
        await assets!.putBytes(txn.executor, imageHash, imageBytes);
      }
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
        undoPayloadJson: jsonEncode({
          'op': 'restore_values',
          'table': 'material_page',
          'row_id': page.id,
          'values': {
            'content': current.content,
            'label': current.label,
            'image_hash': current.imageHash,
          },
        }),
        transaction: txn,
      );
      final updated = await materials.pageById(page.id, transaction: txn);
      return (page: updated ?? current, receiptId: receiptId);
    });
    final chargedPoints = reusedPoints == null ? parsed.costPoints : 0.0;
    await job?._success(pageNo, chargedPoints, wasReused: reusedPoints != null);
    await _parseCache.remove(userId, hash, pageNo, pageNo);
    return (
      page: result.page,
      chargedPoints: chargedPoints,
      reusedPoints: reusedPoints,
      receiptId: result.receiptId,
    );
  }

  Future<String> addPage({
    required String materialId,
    required int pageNo,
    required String content,
    String? label,
  }) {
    return transactions.run(
      (txn) => materials.addPage(
        materialId: materialId,
        pageNo: pageNo,
        content: content,
        label: label,
        transaction: txn,
      ),
    );
  }

  Future<WriteResult> setGoal(String materialId, String? goalId) =>
      transactions.run((txn) async {
        await materials.setGoal(materialId, goalId, transaction: txn);
        return txn.result();
      });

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
      if (current.content == text && current.label == page.label) {
        return const WriteResult.skipped('这一页的内容没有变化');
      }
      await materials.correctPage(
        pageId: page.id,
        content: text,
        label: page.label,
        transaction: txn,
      );
      await receipts?.create(
        actionKind: 'correct_material_page',
        summary: '更正材料第 ${current.pageNo} 页',
        undoPayloadJson: jsonEncode({
          'op': 'restore_values',
          'table': 'material_page',
          'row_id': current.id,
          'values': {'content': current.content, 'label': current.label},
        }),
        transaction: txn,
      );
      return txn.result();
    });
  }
}
