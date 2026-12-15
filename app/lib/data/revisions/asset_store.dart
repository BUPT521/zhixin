import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../atomic_file.dart';
import '../db/drift/app_database.dart' show registerDatabaseCloseHook;
import '../db/drift/tables.dart'
    show
        AttachmentReferenceKind,
        attachmentReferenceColumns,
        revisionColumnGroups;
import '../db/raw_executor.dart';
import '../db/sql.dart';

import '../../domain/rules/attachments.dart';
import '../../domain/rules/content_identity.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/models/revision_models.dart';

/// 附件对象：SQLite 的 `asset_object` 只保留元数据与长度，字节内容按内容哈希
/// 存入 `<filesDir>/assets/<前两位哈希>/<完整哈希>`（ADR-0103）。
///
/// 写入顺序为“先写临时文件 flush + 原子改名 -> 再写数据库 `asset_object`”。
/// 事务回滚时不会留下已提交的 `asset_object` 行；盘上没有引用的孤立文件超过
/// 宽限期后由垃圾回收清理，避免并发写入或恢复窗口内误删。
class AssetStore {
  AssetStore({
    this.filesDir,
    String? assetsDir,
    this.gracePeriod = defaultOrphanGracePeriod,
    Clock? clock,
  }) : _explicitAssetsDir = assetsDir,
       clock = clock ?? systemClock;

  /// 未被引用的孤立附件文件在盘上的默认保留宽限期（ADR-0103）。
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

  /// 给定根目录时某哈希对应的文件路径。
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
      } catch (_) {
        // 清理临时文件失败不影响向上报告原始错误。
      }
      if (await target.exists() && await target.length() == bytes.length) {
        try {
          if (hashBytes(await target.readAsBytes()) == hash) return;
        } on FileSystemException {
          // 继续抛出原始错误。
        }
      }
      rethrow;
    }
  }

  /// 解析当前执行器对应的 `assets/` 根目录。
  ///
  /// 显式传入 `assetsDir` 或 `filesDir` 时直接使用；否则从 SQLite 连接的
  /// `PRAGMA database_list` 取主库同级 `assets/`，内存库为每个连接分配独立
  /// 临时目录并在关库时清理。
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
    } catch (_) {
      // 非完整 SQLite 连接（例如精简测试替身）退回到按实例隔离的临时目录。
    }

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
      } catch (_) {
        // 关闭后的临时目录清理失败不影响进程。
      }
    });
    return memoryDir;
  }

  Future<File> fileFor(RawExecutor executor, String hash) async {
    final root = await directoryFor(executor);
    return fileInRoot(root.path, hash);
  }

  /// 写入一份附件：先落盘，再在数据库里登记 `asset_object`。
  ///
  /// 库里已有记录时返回 false，但仍确保盘上文件存在且完整。
  Future<bool> putBytes(
    RawExecutor executor,
    String hash,
    Uint8List bytes,
  ) async {
    final root = await directoryFor(executor);
    await writeFileAtomic(root.path, hash, bytes);
    final existing = await executor.rawQuery(
      'SELECT hash FROM asset_object WHERE hash = ? LIMIT 1',
      [hash],
    );
    if (existing.isNotEmpty) return false;
    await executor.execute(
      'INSERT INTO asset_object (hash, byte_length, created_at) '
      'VALUES (?, ?, ?)',
      [hash, bytes.length, formatDateTime(clock())],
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

  /// 只保留 [keep] 里的附件对象，删除多余的 `asset_object` 行并清理盘上超过
  /// 宽限期的孤立附件文件；返回从 `asset_object` 删除的记录数。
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

  /// 清理盘上不被 [keep]（及当前 `asset_object`）引用、且修改时间早于宽限期的文件。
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
            // 并发写入或系统占用时保留目录，下轮清理再试。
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
          // 个别文件暂时无法删除时留到下次清理。
        }
      }
    }

    await sweepDir(root);
    return deleted;
  }

  /// 一条 DELETE 最多带多少个哈希；留出余量，不同平台的 SQLite 变量上限不同。
  static const int _keepParameterLimit = 20000;

  /// 投影里被业务行引用的附件哈希。
  ///
  /// 只读 [attachmentReferenceColumns] 声明过的列（审查 S17）：声明之外的文本
  /// 即使正好是 64 位十六进制，也当作用户内容，不算附件引用。`hash` 列只在整
  /// 个值是哈希时收；`hashArray` 列解码 JSON 数组后收其中形如哈希的字符串。
  static Set<String> hashesInProjection(Projection projection) {
    final result = <String>{};
    for (final declared in attachmentReferenceColumns.entries) {
      final (table, column) = _splitColumn(declared.key);
      final rows = projection[table];
      if (rows == null) continue;
      for (final row in rows.values) {
        _collectHash(result, row[column], declared.value);
      }
    }
    return result;
  }

  /// 版本明细里引用到的附件哈希。
  ///
  /// 与 [hashesInProjection] 同一口径：只读声明过的列。
  static Set<String> hashesInChanges(Iterable<RevisionChange> changes) {
    final result = <String>{};
    for (final change in changes) {
      for (final declared in attachmentReferenceColumns.entries) {
        final (table, column) = _splitColumn(declared.key);
        if (change.table != table) continue;
        for (final row in [change.before, change.after]) {
          if (row == null) continue;
          _collectHash(result, row[column], declared.value);
        }
      }
    }
    return result;
  }

  /// 把“表名.列名”拆成两段；声明格式不对时按不含点的列名处理。
  static (String, String) _splitColumn(String declared) {
    final separator = declared.lastIndexOf('.');
    if (separator <= 0) return (declared, '');
    return (
      declared.substring(0, separator),
      declared.substring(separator + 1),
    );
  }

  /// 远端变化引用的附件在服务端已经不存在时的降级：去掉这些引用，其余照常应用。
  ///
  /// 服务端日志从第 1 条起保留时不再按引用清单回收业务附件（Z11），但压缩点之后
  /// 的提交仍可能引用过后来被回收的附件，拉取到这类提交时整批失败会让同步再也
  /// 走不下去。这里按列声明改值：`hash` 列连同它所在的列组一起置空（材料行的
  /// 文件名与文件哈希由同一个 CHECK 约束成对出现，只清一列整条提交都落不下去），
  /// `hashArray` 列去掉缺的项，一项不剩时置空。写进本机的行因此与云端提交不同，
  /// 这一轮不比较整库摘要，调用方另记一条诊断。
  ///
  /// 返回改过的变化列表与被改过的变化条数；[missing] 为空时原样返回。
  static ({List<RevisionChange> changes, int degraded}) withoutMissingAssets(
    List<RevisionChange> changes,
    Set<String> missing,
  ) {
    if (missing.isEmpty) return (changes: changes, degraded: 0);
    var degraded = 0;
    final out = <RevisionChange>[];
    for (final change in changes) {
      final after = change.after;
      final rewritten = after == null
          ? null
          : _withoutMissingAssets(change.table, after, missing);
      if (rewritten == null) {
        out.add(change);
        continue;
      }
      degraded++;
      out.add(
        RevisionChange(
          commitId: change.commitId,
          seq: change.seq,
          table: change.table,
          rowKey: change.rowKey,
          op: change.op,
          before: change.before,
          after: rewritten,
        ),
      );
    }
    return (changes: out, degraded: degraded);
  }

  /// 改掉一行里引用了缺失附件的列；没有要改的列时返回空。
  static Map<String, RevisionValue>? _withoutMissingAssets(
    String table,
    Map<String, RevisionValue> row,
    Set<String> missing,
  ) {
    Map<String, RevisionValue>? result;
    for (final declared in attachmentReferenceColumns.entries) {
      final (declaredTable, column) = _splitColumn(declared.key);
      if (declaredTable != table) continue;
      final value = row[column];
      if (value == null || value.type != RevisionValueType.text) continue;
      final text = value.value! as String;
      switch (declared.value) {
        case AttachmentReferenceKind.hash:
          if (!missing.contains(text.trim())) continue;
          // 列组整组置空，跨列 CHECK 因此不会被半行更新破坏。
          final group = revisionColumnGroups.where(
            (columns) => columns.contains(declared.key),
          );
          final columns = group.isEmpty ? [declared.key] : group.first;
          for (final key in columns) {
            final (groupTable, groupColumn) = _splitColumn(key);
            if (groupTable != table) continue;
            (result ??= Map.of(row))[groupColumn] = RevisionValue.of(null);
          }
        case AttachmentReferenceKind.hashArray:
          final kept = _hashesWithoutMissing(text, missing);
          if (kept == null) continue;
          (result ??= Map.of(row))[column] = kept.isEmpty
              ? RevisionValue.of(null)
              : RevisionValue.of(jsonEncode(kept));
      }
    }
    return result;
  }

  /// 从 JSON 数组里去掉缺失的哈希；一项都不缺时返回空。
  static List<String>? _hashesWithoutMissing(String text, Set<String> missing) {
    if (!text.startsWith('[')) return null;
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      return null;
    }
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
  }

  /// 当前业务表仍被引用的附件哈希（只读取 [attachmentReferenceColumns] 声明的非空列，避免读取整库投影）。
  static Future<Set<String>> currentHashes(RawExecutor executor) async {
    final result = <String>{};
    for (final declared in attachmentReferenceColumns.entries) {
      final (table, column) = _splitColumn(declared.key);
      final rows = await selectRows(
        executor,
        table,
        columns: [column],
        where: "$column IS NOT NULL AND $column != ''",
      );
      for (final row in rows) {
        final raw = row[column];
        if (raw is String) _collectHashFromText(result, raw, declared.value);
      }
    }
    return result;
  }

  /// 按列的种类收一个值里的附件哈希；不是文本或形状不对时跳过。
  static void _collectHash(
    Set<String> result,
    RevisionValue? value,
    AttachmentReferenceKind kind,
  ) {
    if (value == null || value.type != RevisionValueType.text) return;
    _collectHashFromText(result, value.value as String, kind);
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
        } catch (_) {
          // 损坏的 JSON 数组不提供引用，导入校验会按缺项处理。
        }
    }
  }
}

/// 界面读取图片用的临时文件缓存；内容始终可以从数据库与 `assets/` 重建。
class AttachmentCache {
  AttachmentCache({required this.filesDir});

  final String Function() filesDir;

  /// 全量补建的标记文件：还原、导入之前写入，补建成功后删除。
  ///
  /// 应用在补建之前退出时标记还在，下次启动在首帧之后补一次；平时启动只看
  /// 这个标记，不再全表扫描消息。
  static const String pendingFileName = 'attachment_cache.pending';

  String directory() => p.join(filesDir(), questionImagesDirName);

  String pathFor(String hash) => p.join(directory(), hash);

  /// 事务外读图片、算哈希并补界面缓存；事务内只写附件对象与业务行。
  Future<IngestedAttachments> ingest(List<String> paths) async {
    if (paths.isEmpty) return const IngestedAttachments([], []);
    final refs = <String>{};
    final pending = <String, Uint8List>{};
    for (final path in paths) {
      try {
        // 界面传进来的是图片目录里的文件名，按文件名在缓存目录里取；
        // 哈希引用本来就在缓存目录，绝对路径按原路径读取。
        final source = AssetStore.isHash(path) || !p.isAbsolute(path)
            ? pathFor(path)
            : path;
        final bytes = await File(source).readAsBytes();
        final hash = AssetStore.hashBytes(bytes);
        if (!pending.containsKey(hash)) {
          await write(hash, bytes);
          pending[hash] = bytes;
        }
        refs.add(hash);
      } catch (_) {
        // 读不到的文件仍保留原引用，界面会提示本机没有这张原图。
        refs.add(path);
      }
    }
    return IngestedAttachments(refs.toList(growable: false), [
      for (final entry in pending.entries)
        (hash: entry.key, bytes: entry.value),
    ]);
  }

  File get _pendingFile => File(p.join(filesDir(), pendingFileName));

  bool get pendingRebuild => _pendingFile.existsSync();

  /// 没有缓存目录、目录为空也当作需要补建：系统清理过临时文件时不至于一直缺图。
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
    } catch (_) {
      // 删不掉时下次启动会再补建一次，不影响使用。
    }
  }

  /// 写入附件缓存：先写完整临时文件再改名，读到的要么是旧文件，要么是新文件。
  ///
  /// 临时后缀取 `AtomicFile.temporarySuffix`，与外观偏好、诊断开关这些本机小文件
  /// 同一种，不再按微秒另造一种；写入失败时删掉半份文件，下一次补建重新生成。
  Future<File> write(String hash, Uint8List bytes) async {
    final file = File(pathFor(hash));
    if (await file.exists() && await file.length() == bytes.length) {
      return file;
    }
    await Directory(directory()).create(recursive: true);
    await AtomicFile(file.path).writeBytes(bytes);
    return file;
  }

  /// 把当前数据引用到的图片补回临时目录；缺失的对象会抛错。
  Future<void> rebuild(RawExecutor executor, AssetStore assets) async {
    final rows = await selectRows(
      executor,
      'message',
      columns: ['image_hashes_json'],
      where: "image_hashes_json IS NOT NULL AND image_hashes_json != ''",
    );
    final hashes = <String>{};
    for (final row in rows) {
      final raw = row['image_hashes_json'] as String?;
      if (raw == null || raw.isEmpty) continue;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! List) continue;
        for (final item in decoded.whereType<String>()) {
          if (AssetStore.isHash(item)) hashes.add(item);
        }
      } catch (_) {
        // 旧的非哈希引用不在这里处理。
      }
    }
    for (final hash in hashes) {
      final file = File(pathFor(hash));
      if (await file.exists()) continue;
      final bytes = await assets.readBytes(executor, hash);
      if (bytes == null) {
        throw StateError('图片附件缺失：$hash');
      }
      if (AssetStore.hashBytes(bytes) != hash) {
        throw StateError('图片附件校验失败：$hash');
      }
      await write(hash, bytes);
    }
  }
}

class IngestedAttachments {
  const IngestedAttachments(this.refs, this.pending);

  final List<String> refs;
  final List<({String hash, Uint8List bytes})> pending;
}
