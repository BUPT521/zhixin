import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../../domain/models/revision_models.dart';
import '../../domain/rules/attachments.dart';
import '../../domain/rules/schema_version.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../revisions/asset_store.dart';
import '../revisions/revision_engine.dart';
import 'app_database.dart' show zhixinDbSideFiles;
import 'drift/app_database.dart';
import 'drift/drift_raw.dart';
import 'raw_executor.dart';
import 'sql.dart';

/// 从这一版起的本地库提供结构与数据转换升级；更早的开发库显式退回重建。
const int zhixinMinUpgradableSchemaVersion = 33;

/// 旧库版本号高于当前客户端支持的 schema，拒绝降级打开。
class ClientSchemaDowngradeUnsupported implements Exception {
  const ClientSchemaDowngradeUnsupported({
    required this.databaseVersion,
    required this.supportedVersion,
  });

  final int databaseVersion;
  final int supportedVersion;

  @override
  String toString() =>
      '数据库是 schema v$databaseVersion，当前应用只支持到 v$supportedVersion，无法降级打开。';
}

/// 支持升级的旧库在转换或校验阶段失败；原数据库文件未被替换。
class ClientSchemaUpgradeFailed implements Exception {
  const ClientSchemaUpgradeFailed(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() => cause == null ? message : '$message（$cause）';
}

/// 打开本地库前检查并升级可转换的旧版本库（ADR-0102）。
///
/// 在后台短任务 isolate 中检查 `user_version`：已经是当前版本或全新空库时立刻
/// 返回；早于 v33 的旧开发库不做无损迁移，退回 Drift 的显式兜底重建；v33 与
/// v34 抽取业务表、设置、`asset_chunk` 附件与同步位点，经纯函数变换写入全新
/// 的增量回收临时库，完整校验通过后再原子替换原文件。任何步骤失败都不会删改
/// 原库。
Future<void> upgradeClientDatabaseIfNeeded({
  required String path,
  String? assetsDir,
  Clock clock = systemClock,
  bool inCurrentIsolate = false,
}) async {
  final file = File(path);
  if (!await file.exists() || await file.length() == 0) return;
  final now = clock();
  final resolvedAssetsDir = assetsDir ?? p.join(p.dirname(path), assetsDirName);
  if (inCurrentIsolate) {
    await _upgradeDatabase(path: path, assetsDir: resolvedAssetsDir, now: now);
    return;
  }
  await Isolate.run(
    () => _upgradeDatabase(path: path, assetsDir: resolvedAssetsDir, now: now),
  );
}

Future<void> _upgradeDatabase({
  required String path,
  required String assetsDir,
  required DateTime now,
}) async {
  final dbFile = File(path);
  if (!await dbFile.exists() || await dbFile.length() == 0) return;
  final inspectDb = sqlite.sqlite3.open(path);
  final int fromVersion;
  final bool hasUserTables;
  try {
    inspectDb.execute('PRAGMA query_only = ON');
    fromVersion = _pragmaInt(inspectDb, 'PRAGMA user_version');
    hasUserTables = inspectDb
        .select(
          "SELECT 1 FROM sqlite_master WHERE type = 'table' "
          "AND name NOT LIKE 'sqlite_%' LIMIT 1",
        )
        .isNotEmpty;
  } finally {
    inspectDb.close();
  }

  if (fromVersion == zhixinSchemaVersion) {
    await _deleteSideTempFiles(path);
    return;
  }
  if (fromVersion == 0 && !hasUserTables) return;
  if (fromVersion > zhixinSchemaVersion) {
    throw ClientSchemaDowngradeUnsupported(
      databaseVersion: fromVersion,
      supportedVersion: zhixinSchemaVersion,
    );
  }
  if (fromVersion < zhixinMinUpgradableSchemaVersion) {
    // v33 之前的历史开发表结构（例如旧的 profile/question/study_step）缺乏可
    // 无损转换路径，留给 Drift `onUpgrade -> _rebuild` 显式重建。
    return;
  }

  await _deleteSideTempFiles(path);
  final snapshot = await _readLegacySnapshot(path, fromVersion, assetsDir);
  final transformed = _transformProjection(
    fromVersion: fromVersion,
    targetVersion: zhixinSchemaVersion,
    source: snapshot.projection,
  );
  final requiredHashes = AssetStore.hashesInProjection(transformed);
  for (final hash in requiredHashes) {
    if (!snapshot.assetLengths.containsKey(hash)) {
      throw ClientSchemaUpgradeFailed('旧库引用的附件 $hash 缺失或校验失败，已保留原库');
    }
  }

  final tempDbPath = '$path.upgrade.tmp';
  final tempFile = File(tempDbPath);
  for (final suffix in const ['', ...zhixinDbSideFiles]) {
    final f = File('$tempDbPath$suffix');
    if (await f.exists()) await f.delete();
  }

  try {
    final app = AppDatabase(
      NativeDatabase(tempFile, setup: configureZhixinSqliteDatabase),
    );
    final tempRaw = DriftRawDatabase(app);
    try {
      await tempRaw.rawQuery('PRAGMA user_version');
      final engine = RevisionEngine(
        clock: () => now,
        assets: AssetStore(assetsDir: assetsDir, clock: () => now),
      );
      await installRevisionSchema(tempRaw, engine);
      await tempRaw.transaction((txn) async {
        await _populateUpgradedDatabase(
          txn,
          engine: engine,
          snapshot: snapshot,
          transformed: transformed,
          fromVersion: fromVersion,
          now: now,
        );
      });

      await _verifyUpgradedDatabase(
        tempRaw,
        engine: engine,
        expectedProjection: transformed,
        requiredAssets: requiredHashes,
      );
      await tempRaw.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
      await tempRaw.rawQuery('PRAGMA journal_mode = DELETE');
    } finally {
      await tempRaw.close();
    }

    for (final suffix in zhixinDbSideFiles) {
      final oldSide = File('$path$suffix');
      if (await oldSide.exists()) await oldSide.delete();
      final tmpSide = File('$tempDbPath$suffix');
      if (await tmpSide.exists()) await tmpSide.delete();
    }
    await tempFile.rename(path);
    // 升级之后旧结构的提交历史、命名版本与恢复点都不再保留（ADR-0102 决定第 3
    // 条）。恢复点是旧 schema 的版本库备份，新版本只接受当前 schema，留在盘上只会
    // 让数据版本页列出无法恢复的条目并占用空间，因此在换库成功之后一并清掉。
    await _deleteLegacyRestorePoints(path);
  } catch (error) {
    for (final suffix in const ['', ...zhixinDbSideFiles]) {
      final f = File('$tempDbPath$suffix');
      if (await f.exists()) {
        try {
          await f.delete();
        } catch (_) {
          // 清理临时库失败不影响保留原库与向上报错。
        }
      }
    }
    if (error is ClientSchemaUpgradeFailed ||
        error is ClientSchemaDowngradeUnsupported) {
      rethrow;
    }
    throw ClientSchemaUpgradeFailed('本地数据库从 v$fromVersion 升级失败，已保留原库', error);
  }
}

class _LegacySnapshot {
  const _LegacySnapshot({
    required this.projection,
    required this.metaRows,
    required this.assetLengths,
    required this.localMemoryUses,
    required this.cursors,
    required this.oldHead,
    required this.oldGeneration,
    required this.unpushedCommits,
  });

  final Projection projection;
  final List<Map<String, Object?>> metaRows;

  /// 旧库 `asset_object` 里的附件：哈希到字节数。字节在读取时就写进了 `assets/`
  /// 目录，不在这里整份驻留，几十万行、几百 MB 图片的库升级时内存只按单个附件
  /// 计算。
  final Map<String, int> assetLengths;
  final List<Map<String, Object?>> localMemoryUses;
  final Map<String, Map<String, Object?>> cursors;
  final int oldHead;
  final int oldGeneration;
  final int unpushedCommits;
}

Future<_LegacySnapshot> _readLegacySnapshot(
  String path,
  int fromVersion,
  String assetsDir,
) async {
  final oldSqlite = sqlite.sqlite3.open(path);
  try {
    oldSqlite.execute('PRAGMA query_only = ON');
    final oldRaw = SqliteRawDatabase(oldSqlite);

    final integrity = await oldRaw.rawQuery('PRAGMA integrity_check');
    final checkResult = integrity.isEmpty ? null : integrity.first.values.first;
    if (checkResult != 'ok') {
      throw ClientSchemaUpgradeFailed('旧数据库完整性检查未通过：$checkResult');
    }

    final tableRows = await oldRaw.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
    );
    final tables = {for (final r in tableRows) r['name']! as String};

    final projection = <String, Map<String, TypedRow>>{};
    for (final table in versionedTableNames) {
      if (!tables.contains(table)) {
        throw ClientSchemaUpgradeFailed('旧数据库缺少业务表 $table');
      }
      final pk = versionedPrimaryKeys[table]!;
      final rows = await selectRows(oldRaw, table);
      final tableMap = <String, TypedRow>{};
      for (final row in rows) {
        tableMap['${row[pk]}'] = typedRow(row);
      }
      projection[table] = tableMap;
    }

    final metaRows = tables.contains('app_meta')
        ? await selectRows(oldRaw, 'app_meta')
        : const <Map<String, Object?>>[];

    final localMemoryUses = tables.contains('local_memory_use')
        ? await selectRows(oldRaw, 'local_memory_use')
        : const <Map<String, Object?>>[];

    final cursors = <String, Map<String, Object?>>{};
    if (tables.contains('revision_cursor')) {
      for (final row in await selectRows(oldRaw, 'revision_cursor')) {
        cursors[row['name']! as String] = row;
      }
    }

    var oldHead = 0;
    var oldGeneration = 0;
    if (tables.contains('revision_state')) {
      final state = await selectRows(oldRaw, 'revision_state', limit: 1);
      if (state.isNotEmpty) {
        oldHead = state.first['head_commit_id'] as int? ?? 0;
      }
    }
    if (tables.contains('revision_commit')) {
      final headRow = await selectRows(
        oldRaw,
        'revision_commit',
        columns: ['generation'],
        where: 'id = ?',
        whereArgs: [oldHead],
        limit: 1,
      );
      if (headRow.isNotEmpty) {
        oldGeneration = headRow.first['generation'] as int? ?? 0;
      }
    }

    var unpushedCommits = 0;
    final pushed = cursors[RevisionCursor.syncPushed];
    if (pushed != null && tables.contains('revision_commit')) {
      final pos = pushed['position'] as int? ?? 0;
      final cnt = await oldRaw.rawQuery(
        'SELECT COUNT(*) AS count FROM revision_commit WHERE id > ?',
        [pos],
      );
      unpushedCommits = cnt.isEmpty ? 0 : (cnt.first['count'] as int? ?? 0);
    }

    // 附件逐个组装、逐个写进内容寻址目录，快照里只留哈希与字节数：旧版把整份
    // `asset_chunk` 读进一个 Map，图片多的时候升级会把进程内存顶满（ADR-0102
    // 的代价一节要求这种规模的库也能在后台完成升级）。
    final assetLengths = <String, int>{};
    if (tables.contains('asset_object')) {
      final objectRows = await selectRows(oldRaw, 'asset_object');
      final hasChunks = tables.contains('asset_chunk');
      for (final row in objectRows) {
        final hash = row['hash']! as String;
        final length = row['byte_length']! as int;
        Uint8List? data;
        if (hasChunks) {
          final chunks = await oldRaw.rawQuery(
            'SELECT data FROM asset_chunk WHERE hash = ? ORDER BY seq',
            [hash],
          );
          if (chunks.isNotEmpty || length == 0) {
            final builder = BytesBuilder(copy: false);
            for (final chunk in chunks) {
              final raw = chunk['data'];
              if (raw is Uint8List) {
                builder.add(raw);
              } else if (raw is List<int>) {
                builder.add(raw);
              }
            }
            final assembled = builder.takeBytes();
            if (assembled.length == length &&
                AssetStore.hashBytes(assembled) == hash) {
              data = assembled;
            }
          }
        }
        if (data == null) {
          final existing = AssetStore.fileInRoot(assetsDir, hash);
          if (await existing.exists()) {
            final disk = await existing.readAsBytes();
            if (disk.length == length && AssetStore.hashBytes(disk) == hash) {
              data = disk;
            }
          }
        }
        if (data != null) {
          await AssetStore.writeFileAtomic(assetsDir, hash, data);
          assetLengths[hash] = data.length;
        }
      }
    }

    return _LegacySnapshot(
      projection: projection,
      metaRows: metaRows,
      assetLengths: assetLengths,
      localMemoryUses: localMemoryUses,
      cursors: cursors,
      oldHead: oldHead,
      oldGeneration: oldGeneration,
      unpushedCommits: unpushedCommits,
    );
  } finally {
    oldSqlite.close();
  }
}

/// 纯数据投影升级链：按版本号逐级显式转换 12 张业务表。
Projection _transformProjection({
  required int fromVersion,
  required int targetVersion,
  required Projection source,
}) {
  var current = source;
  for (var next = fromVersion + 1; next <= targetVersion; next++) {
    current = switch (next) {
      // 33 -> 34 只调整服务端嵌入缓存，客户端业务表不变。
      // 34 -> 35 只把附件正文从 asset_chunk 移出 SQLite，客户端业务表不变。
      34 || 35 => current,
      _ => throw ClientSchemaUpgradeFailed('缺少从 v${next - 1} 到 v$next 的数据转换规则'),
    };
  }
  return current;
}

Future<void> _populateUpgradedDatabase(
  RawExecutor txn, {
  required RevisionEngine engine,
  required _LegacySnapshot snapshot,
  required Projection transformed,
  required int fromVersion,
  required DateTime now,
}) async {
  final stamp = formatDateTime(now);
  String? oldProtocolMeta;
  for (final row in snapshot.metaRows) {
    final key = row['key']! as String;
    if (key == syncProtocolVersionMetaKey) {
      oldProtocolMeta = row['value'] as String?;
      continue;
    }
    if (key == 'schema_version' || key == revisionAutoRetentionFromKey) {
      continue;
    }
    await insertRow(txn, 'app_meta', row, replace: true);
  }
  await insertRow(txn, 'app_meta', {
    'key': 'schema_version',
    'value': '$zhixinSchemaVersion',
    'updated_at': stamp,
  }, replace: true);
  await insertRow(txn, 'app_meta', {
    'key': syncProtocolVersionMetaKey,
    'value': '$zhixinSyncProtocolVersion',
    'updated_at': stamp,
  }, replace: true);

  for (final entry in snapshot.assetLengths.entries) {
    await insertRow(txn, 'asset_object', {
      'hash': entry.key,
      'byte_length': entry.value,
      'created_at': stamp,
    }, replace: true);
  }

  final hasBusinessData = transformed.values.any((rows) => rows.isNotEmpty);
  final targetHead = hasBusinessData || snapshot.oldHead > 0 ? 1 : 0;
  await engine.writeUpgradeBaseline(
    txn,
    transformed,
    commitId: targetHead,
    generation: snapshot.oldGeneration + 1,
    action: '从 v$fromVersion 升级到 v$zhixinSchemaVersion',
  );

  for (final row in snapshot.localMemoryUses) {
    await insertRow(txn, 'local_memory_use', {
      for (final entry in row.entries)
        if (entry.key != 'id') entry.key: entry.value,
    });
  }

  // 命名版本与墓碑不随升级迁移（ADR-0102 决定第 3 条）：旧提交、检查点与命名
  // 版本在这一步都已经换成新基线，名字指向的 uid 在本机不存在，复制进来只会让
  // 数据版本页把它们显示成只剩标签，或者在下次同步时把旧的删除标记推到云端。
  // 云端仍保留的名字在下一轮同步时照常拉回。

  final oldProtocol = int.tryParse(oldProtocolMeta ?? '') ?? fromVersion;
  final serverHeadCursor = snapshot.cursors[RevisionCursor.syncServerHead];
  if (serverHeadCursor != null) {
    if (snapshot.unpushedCommits == 0) {
      await insertRow(txn, 'revision_cursor', {
        'name': RevisionCursor.syncServerHead,
        'position': serverHeadCursor['position'],
        'blocking': 0,
        'updated_at': stamp,
      }, replace: true);
      if (oldProtocol == zhixinSyncProtocolVersion || targetHead > 0) {
        await insertRow(txn, 'revision_cursor', {
          'name': RevisionCursor.syncPushed,
          'position': targetHead,
          'blocking': 1,
          'updated_at': stamp,
        }, replace: true);
      }
      final refMerge = snapshot.cursors[RevisionCursor.syncRefMerge];
      if (refMerge != null && oldProtocol == zhixinSyncProtocolVersion) {
        await insertRow(txn, 'revision_cursor', refMerge, replace: true);
      }
    }
  }
}

Future<void> _verifyUpgradedDatabase(
  RawDatabase db, {
  required RevisionEngine engine,
  required Projection expectedProjection,
  required Set<String> requiredAssets,
}) async {
  final autoVacuum = await db.rawQuery('PRAGMA auto_vacuum');
  final avMode = autoVacuum.isEmpty
      ? 0
      : (autoVacuum.first.values.first as int? ?? 0);
  if (avMode != 2) {
    throw ClientSchemaUpgradeFailed('升级后的库未开启增量回收（auto_vacuum=$avMode）');
  }
  final userVersion = await db.rawQuery('PRAGMA user_version');
  final version = userVersion.isEmpty
      ? 0
      : (userVersion.first.values.first as int? ?? 0);
  if (version != zhixinSchemaVersion) {
    throw ClientSchemaUpgradeFailed('升级后的库版本号为 v$version');
  }
  final integrity = await db.rawQuery('PRAGMA integrity_check');
  final integrityOk = integrity.isEmpty ? null : integrity.first.values.first;
  if (integrityOk != 'ok') {
    throw ClientSchemaUpgradeFailed('升级后物理完整性检查未通过：$integrityOk');
  }
  final fk = await db.rawQuery('PRAGMA foreign_key_check');
  if (fk.isNotEmpty) {
    throw ClientSchemaUpgradeFailed('升级后外键约束检查未通过：${fk.first['table']}');
  }
  for (final table in versionedTableNames) {
    final expectedRows = expectedProjection[table] ?? const {};
    final pk = versionedPrimaryKeys[table]!;
    final actualRows = await selectRows(db, table, columns: [pk]);
    if (actualRows.length != expectedRows.length) {
      throw ClientSchemaUpgradeFailed(
        '升级后 $table 行数不一致（预期 ${expectedRows.length}，实际 ${actualRows.length}）',
      );
    }
    final actualKeys = {for (final r in actualRows) '${r[pk]}'};
    if (actualKeys.length != expectedRows.length ||
        !actualKeys.containsAll(expectedRows.keys)) {
      throw ClientSchemaUpgradeFailed('升级后 $table 主键集合与旧库不一致');
    }
  }
  final revReport = await engine.verifyIntegrity(db);
  if (!revReport.isClean) {
    throw ClientSchemaUpgradeFailed(
      '升级后版本基线一致性检查未通过：${revReport.problems.join('；')}',
    );
  }
  for (final hash in requiredAssets) {
    if (!await engine.assets.verify(db, hash)) {
      throw ClientSchemaUpgradeFailed('升级后附件 $hash 缺失或校验失败');
    }
  }
}

int _pragmaInt(sqlite.Database db, String sql) {
  final rows = db.select(sql);
  if (rows.isEmpty) return 0;
  final value = rows.first.values.first;
  return value is int ? value : 0;
}

/// 升级成功之后清掉旧 schema 留下的恢复点。
///
/// 恢复点与库文件在同一个空间目录下（`restore_points/`），每份都是旧结构下的
/// 版本库备份；新版本只接受当前 schema，这些包在恢复入口一定会被拒绝，留在盘上
/// 只会让数据版本页列出无法恢复的条目。删不掉不影响升级结果，下一次打开时旧包
/// 仍然会被恢复入口拒绝。
Future<void> _deleteLegacyRestorePoints(String dbPath) async {
  try {
    final dir = Directory(p.join(p.dirname(dbPath), 'restore_points'));
    if (await dir.exists()) await dir.delete(recursive: true);
  } catch (_) {
    // 忽略清理失败：升级结果与当前数据不受影响。
  }
}

Future<void> _deleteSideTempFiles(String path) async {
  for (final suffix in const [
    '.upgrade.tmp',
    '.upgrade.tmp-wal',
    '.upgrade.tmp-shm',
    '.upgrade.tmp-journal',
  ]) {
    final f = File('$path$suffix');
    if (await f.exists()) {
      try {
        await f.delete();
      } catch (_) {
        // 清理失败不影响继续检查或报错。
      }
    }
  }
}
