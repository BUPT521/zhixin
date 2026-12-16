import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'atomic_file.dart';
import 'attachment_store.dart';
import 'db/drift/app_database.dart' show registerDatabaseCloseHook;
import 'db/drift/tables.dart'
    show AttachmentReferenceKind, attachmentReferenceColumns;
import 'db/raw_executor.dart';
import 'db/sql.dart';

import '../domain/rules/attachments.dart';
import '../domain/rules/content_identity.dart';
import '../domain/rules/time_format.dart';
import '../domain/rules/time_policy.dart';

/// 附件对象：SQLite 的 `asset_object` 只保留元数据与长度，字节内容按内容哈希
/// 存入 `<filesDir>/assets/<前两位哈希>/<完整哈希>`（ADR-0103）。
class AssetStore {
  AssetStore({
    this.filesDir,
    String? assetsDir,
    this.gracePeriod = defaultOrphanGracePeriod,
    Clock? clock,
  }) : _explicitAssetsDir = assetsDir,
       clock = clock ?? systemClock;

  static const Duration defaultOrphanGracePeriod = Duration(hours: 24);

  final String? filesDir;
  final String? _explicitAssetsDir;
  final Duration gracePeriod;
  final Clock clock;

  static int _tempCounter = 0;
  static final Expando<String> _connectionAssetsDirs = Expando<String>();

  static bool isHash(String value) =>
      RegExp(r'^[0-9a-f]{64}$').hasMatch(value.trim());

  static String hashBytes(List<int> bytes) => contentHash(bytes);

  static File fileInRoot(String assetsRoot, String hash) =>
      File(p.join(assetsRoot, assetRelativePath(hash)));

  /// 原子写入一份内容寻址文件：临时文件 flush 后 rename 到 `<2位>/<hash>`。
  static Future<void> writeFileAtomic(
    String assetsRoot,
    String hash,
    Uint8List bytes,
  ) async {
    final target = fileInRoot(assetsRoot, hash);
    if (await target.exists() && await target.length() == bytes.length) {
      try {
        if (hashBytes(await target.readAsBytes()) == hash) return;
      } on FileSystemException {
        // 读不到时重新落盘覆盖。
      }
    }
    await target.parent.create(recursive: true);
    final tmp = File('${target.path}.tmp.$pid.${_tempCounter++}');
    try {
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(target.path);
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      if (await target.exists() && await target.length() == bytes.length) {
        try {
          if (hashBytes(await target.readAsBytes()) == hash) return;
        } on FileSystemException {
          // 目标文件不可读时按失败路径向上抛出原异常。
        }
      }
      rethrow;
    }
  }

  /// 解析当前执行器对应的 `assets/` 根目录。
  Future<Directory> directoryFor(RawExecutor executor) async {
    if (_explicitAssetsDir != null) return Directory(_explicitAssetsDir);
    if (filesDir != null) return Directory(p.join(filesDir!, assetsDirName));

    final key = executor.driftConnection ?? executor;
    final cached = _connectionAssetsDirs[key];
    if (cached != null) return Directory(cached);

    String? dbFilePath;
    try {
      final rows = await executor.rawQuery('PRAGMA database_list');
      for (final row in rows) {
        if (row['name'] == 'main') {
          final file = row['file'] as String?;
          if (file != null && file.isNotEmpty && file != ':memory:') {
            dbFilePath = file;
          }
          break;
        }
      }
    } catch (_) {}

    final existing = _connectionAssetsDirs[key];
    if (existing != null) return Directory(existing);

    if (dbFilePath != null) {
      final resolved = p.join(p.dirname(dbFilePath), assetsDirName);
      _connectionAssetsDirs[key] = resolved;
      return Directory(resolved);
    }

    final memoryDir = Directory.systemTemp.createTempSync('zhixin_mem_assets_');
    _connectionAssetsDirs[key] = memoryDir.path;
    registerDatabaseCloseHook(key, () {
      try {
        if (memoryDir.existsSync()) memoryDir.deleteSync(recursive: true);
      } catch (_) {}
    });
    return memoryDir;
  }

  Future<File> fileFor(RawExecutor executor, String hash) async {
    final root = await directoryFor(executor);
    return fileInRoot(root.path, hash);
  }

  /// 写入一份附件：先落盘，再在数据库里登记 `asset_object`。
  Future<bool> putBytes(
    RawExecutor executor,
    String hash,
    Uint8List bytes, {
    String mimeType = 'application/octet-stream',
  }) async {
    final root = await directoryFor(executor);
    await writeFileAtomic(root.path, hash, bytes);
    final existing = await executor.rawQuery(
      'SELECT hash FROM asset_object WHERE hash = ? LIMIT 1',
      [hash],
    );
    if (existing.isNotEmpty) return false;
    await executor.execute(
      'INSERT INTO asset_object (hash, byte_length, mime_type, created_at) '
      'VALUES (?, ?, ?, ?)',
      [hash, bytes.length, mimeType, formatDateTime(clock())],
    );
    return true;
  }

  Future<Uint8List?> readBytes(RawExecutor executor, String hash) async {
    final object = await executor.rawQuery(
      'SELECT byte_length FROM asset_object WHERE hash = ? LIMIT 1',
      [hash],
    );
    if (object.isEmpty) return null;
    final length = object.first['byte_length']! as int;
    final file = await fileFor(executor, hash);
    if (!await file.exists()) return null;
    final bytes = await file.readAsBytes();
    if (bytes.length != length) {
      throw StateError('附件 $hash 的文件长度与记录不一致');
    }
    return bytes;
  }

  Future<bool> verify(RawExecutor executor, String hash) async {
    try {
      final bytes = await readBytes(executor, hash);
      if (bytes == null) return false;
      return hashBytes(bytes) == hash;
    } catch (_) {
      return false;
    }
  }

  Future<Set<String>> objectHashes(RawExecutor executor) async {
    final rows = await executor.rawQuery('SELECT hash FROM asset_object');
    return {for (final row in rows) row['hash']! as String};
  }

  Future<int> collectGarbage(
    RawExecutor executor, {
    required Set<String> keep,
  }) async {
    final hashes = await objectHashes(executor);
    final removed = hashes.difference(keep).length;
    if (removed > 0) {
      if (keep.isEmpty) {
        await executor.execute('DELETE FROM asset_object');
      } else if (keep.length > _keepParameterLimit) {
        for (final hash in hashes) {
          if (keep.contains(hash)) continue;
          await executor.execute('DELETE FROM asset_object WHERE hash = ?', [
            hash,
          ]);
        }
      } else {
        final placeholders = List.filled(keep.length, '?').join(', ');
        await executor.execute(
          'DELETE FROM asset_object WHERE hash NOT IN ($placeholders)',
          keep.toList(growable: false),
        );
      }
    }
    await collectOrphanFiles(executor, keep: keep);
    return removed;
  }

  Future<int> collectOrphanFiles(
    RawExecutor executor, {
    Set<String>? keep,
  }) async {
    final root = await directoryFor(executor);
    if (!await root.exists()) return 0;
    final retained = keep ?? await objectHashes(executor);
    final cutoff = clock().subtract(gracePeriod);
    var deleted = 0;

    Future<void> sweepDir(Directory dir) async {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is Directory) {
          await sweepDir(entity);
          try {
            if (await entity.list(followLinks: false).isEmpty) {
              await entity.delete();
            }
          } on FileSystemException {
            // 空目录并发移除失败时跳过，留待下次清理。
          }
          continue;
        }
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (retained.contains(name)) continue;
        try {
          final modified = (await entity.stat()).modified;
          if (modified.isAfter(cutoff)) continue;
          await entity.delete();
          deleted++;
        } on FileSystemException {
          // 已被并发删掉或正在占用时跳过，留待下次清理。
        }
      }
    }

    await sweepDir(root);
    return deleted;
  }

  static const int _keepParameterLimit = 20000;

  /// Sync v2 载荷被引用到的附件哈希；只扫描 [attachmentReferenceColumns] 四列。
  static Set<String> hashesInPayload(
    String table,
    Map<String, Object?> payload,
  ) {
    final result = <String>{};
    for (final declared in attachmentReferenceColumns.entries) {
      final (declaredTable, column) = _splitColumn(declared.key);
      if (declaredTable != table) continue;
      final raw = payload[column];
      if (raw is String) _collectHashFromText(result, raw, declared.value);
    }
    return result;
  }

  /// Sync v2 远端行引用的附件已被回收时的降级重写，避免断网或缺失附件阻塞其余数据落地。
  static Map<String, Object?>? withoutMissingAssetsInPayload(
    String table,
    Map<String, Object?> payload,
    Set<String> missing,
  ) {
    if (missing.isEmpty) return null;
    Map<String, Object?>? result;
    for (final declared in attachmentReferenceColumns.entries) {
      final (declaredTable, column) = _splitColumn(declared.key);
      if (declaredTable != table) continue;
      final raw = payload[column];
      if (raw is! String || raw.trim().isEmpty) continue;
      switch (declared.value) {
        case AttachmentReferenceKind.hash:
          if (!missing.contains(raw.trim())) continue;
          (result ??= Map<String, Object?>.of(payload))[column] = null;
        case AttachmentReferenceKind.hashArray:
          final kept = _hashesWithoutMissing(raw, missing);
          if (kept == null) continue;
          (result ??= Map<String, Object?>.of(payload))[column] = jsonEncode(
            kept,
          );
      }
    }
    return result;
  }

  static (String, String) _splitColumn(String declared) {
    final separator = declared.lastIndexOf('.');
    if (separator <= 0) return (declared, '');
    return (
      declared.substring(0, separator),
      declared.substring(separator + 1),
    );
  }

  static List<String>? _hashesWithoutMissing(String text, Set<String> missing) {
    if (!text.startsWith('[')) return null;
    try {
      final decoded = jsonDecode(text);
      if (decoded is! List) return null;
      final kept = <String>[];
      var dropped = false;
      for (final item in decoded) {
        if (item is String && missing.contains(item.trim())) {
          dropped = true;
          continue;
        }
        if (item is String) kept.add(item);
      }
      return dropped ? kept : null;
    } catch (_) {
      return null;
    }
  }

  /// 当前仍未软删的业务表行所引用的全部有效附件哈希集合。
  static Future<Set<String>> currentHashes(
    RawExecutor executor, {
    bool includeDeleted = false,
  }) async {
    final result = <String>{};
    for (final declared in attachmentReferenceColumns.entries) {
      final (table, column) = _splitColumn(declared.key);
      final where = includeDeleted
          ? "$column IS NOT NULL AND $column != ''"
          : "$column IS NOT NULL AND $column != '' AND deleted_at IS NULL";
      final rows = await selectRows(
        executor,
        table,
        columns: [column],
        where: where,
      );
      for (final row in rows) {
        final raw = row[column];
        if (raw is String) _collectHashFromText(result, raw, declared.value);
      }
    }
    return result;
  }

  /// 保活范围内的附件哈希：四个引用列中未删除、回收站保留期内，或者仍在
  /// `sync_outbox` 里等待确认的行所引用的对象（01 第 8.2 节）。
  static Future<Set<String>> retainedHashes(
    RawExecutor executor, {
    required DateTime now,
  }) async {
    final result = <String>{};
    for (final declared in attachmentReferenceColumns.entries) {
      final (table, column) = _splitColumn(declared.key);
      final (:sql, :args) = retainedAttachmentRowCondition(table, now);
      final rows = await selectRows(
        executor,
        table,
        columns: [column],
        where: "$column IS NOT NULL AND $column != '' AND $sql",
        whereArgs: args,
      );
      for (final row in rows) {
        final raw = row[column];
        if (raw is String) _collectHashFromText(result, raw, declared.value);
      }
    }
    return result;
  }

  static void _collectHashFromText(
    Set<String> result,
    String text,
    AttachmentReferenceKind kind,
  ) {
    switch (kind) {
      case AttachmentReferenceKind.hash:
        final trimmed = text.trim();
        if (isHash(trimmed)) result.add(trimmed);
      case AttachmentReferenceKind.hashArray:
        if (!text.startsWith('[')) return;
        try {
          final decoded = jsonDecode(text);
          if (decoded is! List) return;
          for (final item in decoded.whereType<String>()) {
            final trimmed = item.trim();
            if (isHash(trimmed)) result.add(trimmed);
          }
        } catch (_) {}
    }
  }
}

/// 界面读取图片用的临时文件缓存；内容始终可以从数据库与 `assets/` 重建。
class AttachmentCache {
  AttachmentCache({required this.filesDir, this.clock = systemClock});

  final String Function() filesDir;
  final Clock clock;
  static const String pendingFileName = 'attachment_cache.pending';
  final Map<String, int> _reserved = {};

  static String _pathKey(String path) => p.normalize(p.absolute(path));

  /// 缓存文件是否正在写入或已写入但尚未提交为业务引用。
  bool protects(String path) => (_reserved[_pathKey(path)] ?? 0) > 0;

  void _reserve(String key) {
    _reserved[key] = (_reserved[key] ?? 0) + 1;
  }

  void _release(Iterable<String> keys) {
    for (final key in keys) {
      final count = _reserved[key];
      if (count == null) continue;
      if (count <= 1) {
        _reserved.remove(key);
      } else {
        _reserved[key] = count - 1;
      }
    }
  }

  String directory() => p.join(filesDir(), questionImagesDirName);
  String pathFor(String hash) => p.join(directory(), hash);

  Future<IngestedAttachments> ingest(List<String> paths) async {
    if (paths.isEmpty) return const IngestedAttachments([], []);
    final refs = <String>{};
    final pending = <String, Uint8List>{};
    final reserved = <String>[];
    for (final path in paths) {
      try {
        final source = AssetStore.isHash(path) || !p.isAbsolute(path)
            ? pathFor(path)
            : path;
        final bytes = await File(source).readAsBytes();
        final hash = AssetStore.hashBytes(bytes);
        if (!pending.containsKey(hash)) {
          final key = _pathKey(pathFor(hash));
          _reserve(key);
          reserved.add(key);
          await write(hash, bytes);
          pending[hash] = bytes;
        }
        refs.add(hash);
      } catch (_) {
        refs.add(path);
      }
    }
    return IngestedAttachments(refs.toList(growable: false), [
      for (final entry in pending.entries)
        (hash: entry.key, bytes: entry.value),
    ], onSettled: () => _release(reserved));
  }

  File get _pendingFile => File(p.join(filesDir(), pendingFileName));
  bool get pendingRebuild => _pendingFile.existsSync();

  Future<bool> get needsRebuild async {
    if (pendingRebuild) return true;
    final directory = Directory(this.directory());
    if (!await directory.exists()) return true;
    return (await directory.list(followLinks: false).isEmpty);
  }

  Future<void> markPendingRebuild() async {
    await Directory(filesDir()).create(recursive: true);
    await _pendingFile.writeAsString('1', flush: true);
  }

  Future<void> clearPendingRebuild() async {
    try {
      if (await _pendingFile.exists()) await _pendingFile.delete();
    } catch (_) {}
  }

  Future<File> write(String hash, Uint8List bytes) async {
    final file = File(pathFor(hash));
    if (await file.exists() && await file.length() == bytes.length) {
      return file;
    }
    await Directory(directory()).create(recursive: true);
    await AtomicFile(file.path).writeBytes(bytes);
    return file;
  }

  Future<void> rebuild(RawExecutor executor, AssetStore assets) async {
    final hashes = <String>{};
    for (final ref in await retainedImageReferences(executor, now: clock())) {
      if (AssetStore.isHash(ref)) hashes.add(ref);
    }

    for (final hash in hashes) {
      final file = File(pathFor(hash));
      if (await file.exists()) continue;
      final bytes = await assets.readBytes(executor, hash);
      if (bytes == null) throw StateError('图片附件缺失：$hash');
      if (AssetStore.hashBytes(bytes) != hash) {
        throw StateError('图片附件校验失败：$hash');
      }
      await write(hash, bytes);
    }
  }
}

class IngestedAttachments {
  const IngestedAttachments(this.refs, this.pending, {this.onSettled});

  final List<String> refs;
  final List<({String hash, Uint8List bytes})> pending;
  final void Function()? onSettled;

  /// 数据库事务提交或失败之后调用，解除本次写入的缓存文件保护。
  void markSettled() => onSettled?.call();
}
