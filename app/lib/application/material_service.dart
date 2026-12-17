import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../data/asset_store.dart';
import '../data/db/write_transactions.dart';
import '../data/repository/action_receipt_repository.dart';
import '../data/repository/material_repository.dart';
import '../domain/models/material.dart';
import '../domain/models/server_models.dart';
import '../domain/models/write_result.dart';
import '../domain/rules/uuid_v7.dart';
import 'account_service.dart';
import 'docx_import.dart';
import 'pdf_parse_cache.dart';
import 'screen_tables.dart';
import 'service_runtime.dart';
import 'user_failure.dart';

/// 单份 PDF 文件大小上限（32 MiB，与附件上限一致）。
const int maxPdfBytes = 32 * 1024 * 1024;

/// 材料页的读写：本地导入、云端 PDF 解析缓存、添加一页与更正页内文字。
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

  // 仅在当前账号、数据代次内复用尚未完成导入的解析回执和通过哈希校验的页图。
  final _pendingPdfs =
      <
        (int, int, String),
        ({ServerPdfParseResult parsed, Map<String, Uint8List> images})
      >{};
  final _importing = <(int, int, String)>{};

  late final PdfParseCache _parseCache = PdfParseCache(
    filesDir: () => runtime.filesDir,
  );

  int get dataEpoch => runtime.dataEpoch;

  Future<List<Material>> list({String? goalId}) =>
      materials.list(goalId: goalId);

  Stream<List<Material>> watchList({String? goalId}) => runtime.watch(
    tables: ScreenTables.materialList,
    read: () => list(goalId: goalId),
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

  /// 上传并通过知新服务云端解析 PDF，将分页正文、目录与页图缓存至本地库（ADR-0125）。
  Future<({String materialId, double costPoints, int pageCount})> importPdf({
    required String fileName,
    required Uint8List bytes,
    String? title,
    String? goalId,
    int? expectedEpoch,
    int? estimatedPages,
  }) async {
    final accountService = account;
    if (accountService == null) {
      throw const UserFailure('当前未接入云端服务，无法解析 PDF');
    }
    if (bytes.isEmpty) {
      throw const UserFailure('PDF 文件为空');
    }
    if (bytes.length > maxPdfBytes) {
      throw const UserFailure('PDF 文件超过 32 MB 限制');
    }
    final identity = accountService.identityEpoch;
    final epoch = expectedEpoch ?? runtime.dataEpoch;
    void checkCurrent() {
      if (runtime.dataEpoch != epoch ||
          accountService.identityEpoch != identity ||
          accountService.disposed ||
          !accountService.networkAllowed) {
        throw const UserFailure('数据、账号或联网授权已变更，请重新导入 PDF');
      }
    }

    checkCurrent();
    final hash = sha256.convert(bytes).toString();
    final key = (identity, epoch, hash);
    if (!_importing.add(key)) throw const UserFailure('此 PDF 正在导入');
    try {
      _pendingPdfs.removeWhere((k, _) => k.$1 != identity || k.$2 != epoch);
      final defaultTitle = title?.trim().isNotEmpty == true
          ? title!.trim()
          : fileName.replaceAll(RegExp(r'\.pdf$', caseSensitive: false), '');
      final userId = (await accountService.snapshot()).session?.userId;
      checkCurrent();
      // 计费解析的结果按账号与哈希落盘，页图下载失败或进程重启之后重试时
      // 不再重复调用解析接口，只补下缺的页图。
      var cached = _pendingPdfs[key]?.parsed;
      if (cached == null && userId != null) {
        cached = await _parseCache.read(userId, hash);
      }
      checkCurrent();
      final parsed =
          cached ??
          await accountService.call<ServerPdfParseResult>((
            client,
            token,
          ) async {
            checkCurrent();
            final existing = await client.blobsExist(token, [hash]);
            if (!existing.contains(hash)) {
              checkCurrent();
              await client.blobUpload(token, hash, bytes);
            }
            checkCurrent();
            return client.parsePdf(
              token,
              sha256: hash,
              title: defaultTitle,
              estimatedPages: estimatedPages,
            );
          });
      if (cached == null && userId != null) {
        await _parseCache.write(userId, hash, parsed);
      }

      checkCurrent();
      // 每份失败条目都可能驻留解析全文与页图字节，只保留最近两份等待重试。
      if (!_pendingPdfs.containsKey(key) && _pendingPdfs.length >= 2) {
        _pendingPdfs.remove(_pendingPdfs.keys.first);
      }
      final pending = _pendingPdfs[key] ??= (
        parsed: parsed,
        images: <String, Uint8List>{},
      );
      final pageImages = pending.images;
      final imageHashes = {
        for (final page in parsed.pages)
          if (page.imageHash != null && page.imageHash!.isNotEmpty)
            page.imageHash!,
      };
      for (final imgHash in imageHashes) {
        if (pageImages.containsKey(imgHash)) continue;
        final imgBytes = await accountService.call((client, token) {
          checkCurrent();
          return client.blobDownload(token, imgHash);
        });
        checkCurrent();
        if (sha256.convert(imgBytes).toString() != imgHash) {
          throw const UserFailure('解析页图校验失败，请重试导入');
        }
        pageImages[imgHash] = imgBytes;
      }

      final materialId = await transactions.run((txn) async {
        checkCurrent();
        final store = assets;
        if (store != null) {
          for (final entry in pageImages.entries) {
            await store.putBytes(txn.executor, entry.key, entry.value);
          }
        }
        final resolvedTitle = parsed.title.trim().isNotEmpty
            ? parsed.title.trim()
            : defaultTitle;
        final drafts = <MaterialPageDraft>[
          for (final page in parsed.pages)
            (
              pageNo: page.pageNo,
              content: page.content,
              label: page.label.isEmpty ? null : page.label,
              imageHash: page.imageHash,
            ),
        ];
        final id = await materials.createWithPages(
          title: resolvedTitle,
          kind: MaterialSourceKind.pdf,
          sourceRef: fileName,
          goalId: goalId,
          outlineJson: parsed.outlineJson,
          totalPages: parsed.pageCount > 0 ? parsed.pageCount : drafts.length,
          parseStatus: MaterialParseStatus.ready,
          pages: drafts,
          sourceFile: (name: fileName, hash: hash, bytes: bytes),
          transaction: txn,
        );
        checkCurrent();
        return id;
      });
      _pendingPdfs.remove(key);
      if (userId != null) await _parseCache.remove(userId, hash);
      return (
        materialId: materialId,
        costPoints: parsed.costPoints,
        pageCount: parsed.pageCount > 0
            ? parsed.pageCount
            : parsed.pages.length,
      );
    } finally {
      _importing.remove(key);
      if (runtime.dataEpoch != epoch ||
          accountService.identityEpoch != identity ||
          accountService.disposed) {
        _pendingPdfs.remove(key);
      }
    }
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
          'table': 'material_page',
          'row_id': current.id,
          'content': current.content,
          'label': current.label,
        }),
        transaction: txn,
      );
      return txn.result();
    });
  }
}
