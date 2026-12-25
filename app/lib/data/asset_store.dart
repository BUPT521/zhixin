import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'atomic_file.dart';
import 'attachment_store.dart';
import 'db/drift/app_database.dart' show registerDatabaseCloseHook;
import 'db/raw_executor.dart';

import '../domain/rules/attachments.dart';
import '../domain/rules/content_identity.dart';
import '../domain/rules/time_policy.dart';

/// 附件对象：字节内容按内容哈希存入 `<filesDir>/assets/<前两位哈希>/<完整哈希>`，
/// 目录本身就是附件索引（ADR-0103、ADR-0154 决定 3）。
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

  /// 写入一份附件；返回是否新写入了内容（已有同哈希同内容时跳过）。
  Future<bool> putBytes(
    RawExecutor executor,
    String hash,
    Uint8List bytes, {
    String mimeType = 'application/octet-stream',
  }) async {
    final root = await directoryFor(executor);
    final existing = fileInRoot(root.path, hash);
    if (await existing.exists()) {
      try {
        if (hashBytes(await existing.readAsBytes()) == hash) return false;
      } on FileSystemException {
        // 读不到时按缺失处理，重新落盘覆盖。
      }
    }
    await writeFileAtomic(root.path, hash, bytes);
    return true;
  }

  Future<Uint8List?> readBytes(RawExecutor executor, String hash) async {
    final file = await fileFor(executor, hash);
    if (!await file.exists()) return null;
    final bytes = await file.readAsBytes();
    if (hashBytes(bytes) != hash) {
      throw StateError('附件 $hash 的内容与哈希不一致');
    }
    return bytes;
  }

  static Future<String> hashFile(File file) async =>
      (await sha256.bind(file.openRead()).single).toString();

  Future<void> putFile(
    RawExecutor executor,
    String hash,
    File source, {
    bool verified = false,
    bool move = false,
  }) async {
    final target = await fileFor(executor, hash);
    if (await target.exists() && await hashFile(target) == hash) {
      if (move) {
        try {
          if (await source.exists()) await source.delete();
        } catch (_) {}
      }
      return;
    }
    await target.parent.create(recursive: true);
    if (move && verified) {
      try {
        // 同文件系统直接改名，避免大附件重复拷贝与二次哈希。
        await source.rename(target.path);
        return;
      } on FileSystemException {
        // 跨分区等情况回退为复制后改名。
      }
    }
    final tmp = File('${target.path}.tmp.$pid.${_tempCounter++}');
    try {
      await source.copy(tmp.path);
      if (!verified && await hashFile(tmp) != hash) {
        throw StateError('附件校验失败');
      }
      await tmp.rename(target.path);
    } finally {
      if (await tmp.exists()) await tmp.delete();
      if (move) {
        try {
          if (await source.exists()) await source.delete();
        } catch (_) {}
      }
    }
  }

  Future<bool> verify(RawExecutor executor, String hash) async {
    try {
      return await hashFile(await fileFor(executor, hash)) == hash;
    } catch (_) {
      return false;
    }
  }

  Future<Set<String>> objectHashes(RawExecutor executor) async {
    final root = await directoryFor(executor);
    final hashes = <String>{};
    if (!await root.exists()) return hashes;
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (isHash(name) &&
          p.equals(entity.path, fileInRoot(root.path, name).path)) {
        hashes.add(name);
      }
    }
    return hashes;
  }

  Future<int> collectGarbage(
    RawExecutor executor, {
    required Set<String> keep,
  }) => collectOrphanFiles(executor, keep: keep);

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
          // 断点与正在传输的文件由同步服务管理，不能在请求等待响应时移除空暂存目录。
          if (dir.path == root.path &&
              const {'.staging', '.resume'}.contains(p.basename(entity.path))) {
            continue;
          }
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

  static Future<Set<String>> currentHashes(
    RawExecutor executor, {
    bool includeDeleted = false,
    AttachmentColumns? columns,
  }) async {
    final schema = columns ?? await AttachmentColumns.discover(executor);
    final refs = await schema.scan(executor, includeDeleted: includeDeleted);
    return refs..retainWhere(isHash);
  }

  /// 未删除、回收站保留期内或仍在等待同步确认的行都保留原件。
  static Future<Set<String>> retainedHashes(
    RawExecutor executor, {
    required DateTime now,
  }) async {
    final schema = await AttachmentColumns.discover(executor);
    final refs = await schema.scan(executor, retainedAt: now);
    return refs..retainWhere(isHash);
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

  static Future<bool> _matches(File file, String hash, {int? length}) async {
    try {
      if (!await file.exists()) return false;
      if (length != null && await file.length() != length) return false;
      return await AssetStore.hashFile(file) == hash;
    } on FileSystemException {
      return false;
    }
  }

  Future<File> write(String hash, Uint8List bytes) async {
    final file = File(pathFor(hash));
    if (await _matches(file, hash, length: bytes.length)) return file;
    await AtomicFile(file.path).writeBytes(bytes);
    return file;
  }

  /// 直接从已落盘的原件流式写入缓存，避免把大图片整份读入内存。
  Future<File> writeFromFile(
    String hash,
    File source, {
    bool verified = false,
  }) async {
    final file = File(pathFor(hash));
    final expectedLength = await source.length();
    if (await _matches(file, hash, length: expectedLength)) return file;
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp.$pid.${AssetStore._tempCounter++}');
    try {
      await source.copy(tmp.path);
      if (!verified && await AssetStore.hashFile(tmp) != hash) {
        throw StateError('图片校验失败');
      }
      await tmp.rename(file.path);
      return file;
    } finally {
      if (await tmp.exists()) await tmp.delete();
    }
  }

  Future<void> rebuild(RawExecutor executor, AssetStore assets) async {
    final hashes = <String>{};
    for (final ref in await retainedImageReferences(executor, now: clock())) {
      if (AssetStore.isHash(ref)) hashes.add(ref);
    }

    for (final hash in hashes) {
      final file = File(pathFor(hash));
      // 同名文件也可能已经损坏。有效缓存无需重新读取原件。
      if (await _matches(file, hash)) continue;
      final bytes = await assets.readBytes(executor, hash);
      if (bytes == null) throw StateError('图片附件缺失：$hash');
      await AtomicFile(file.path).writeBytes(bytes);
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
