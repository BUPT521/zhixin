import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../../domain/rules/attachments.dart';
import '../../domain/rules/schema_version.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/rules/uuid_v5.dart';
import '../asset_store.dart';
import 'app_database.dart' show zhixinDbSideFiles;
import 'drift/app_database.dart';
import 'drift/drift_raw.dart';
import 'drift/tables.dart' show syncedTableNames;
import 'raw_executor.dart';
import 'sql.dart';
import 'sqlite_settings.dart';

/// 从这一版起的本地库提供无损数据转换升级至 schema 41。
const int zhixinMinUpgradableSchemaVersion = 33;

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

class ClientSchemaUpgradeFailed implements Exception {
  const ClientSchemaUpgradeFailed(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() => cause == null ? message : '$message（$cause）';
}

/// 打开本地库前检查并从 v33–v40 无损转换升级至 schema 41（01 §7.4）。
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

const String _upgradeTempSuffix = '.upgrade.tmp';
const String _upgradeSnapshotSuffix = '.upgrade.snapshot';

/// 升级过程留下的临时文件与快照；旧库本体及其附属文件不在此列。
const List<String> _upgradeArtifactSuffixes = [
  _upgradeTempSuffix,
  '$_upgradeTempSuffix-wal',
  '$_upgradeTempSuffix-shm',
  '$_upgradeTempSuffix-journal',
  _upgradeSnapshotSuffix,
  '$_upgradeSnapshotSuffix-wal',
  '$_upgradeSnapshotSuffix-shm',
  '$_upgradeSnapshotSuffix-journal',
];

Future<void> _upgradeDatabase({
  required String path,
  required String assetsDir,
  required DateTime now,
}) async {
  final dbFile = File(path);
  if (!await dbFile.exists() || await dbFile.length() == 0) return;
  final (fromVersion, hasUserTables) = await _inspectLegacyDatabase(path);

  if (fromVersion == zhixinSchemaVersion) {
    await _deleteUpgradeArtifacts(path);
    return;
  }
  if (fromVersion == 0 && !hasUserTables) {
    await _deleteUpgradeArtifacts(path);
    return;
  }
  if (fromVersion > zhixinSchemaVersion) {
    throw ClientSchemaDowngradeUnsupported(
      databaseVersion: fromVersion,
      supportedVersion: zhixinSchemaVersion,
    );
  }
  if (fromVersion < zhixinMinUpgradableSchemaVersion || !hasUserTables) {
    // 低于最低可升级版本的非空旧库不能删表重建：保留原库与附件，交给
    // 启动失败页说明，由用户先用匹配版本导出或导入当前格式的备份。
    throw ClientSchemaUpgradeFailed(
      '本地数据库结构为 v$fromVersion，低于可自动升级的最低版本 '
      'v$zhixinMinUpgradableSchemaVersion；原数据库与附件已保留，没有自动重建。'
      '请先用匹配的旧版本导出数据，再安装当前版本并导入 .zhixin.zip 备份。',
    );
  }

  await _deleteUpgradeArtifacts(path);
  final snapshotPath = '$path$_upgradeSnapshotSuffix';
  final tempDbPath = '$path$_upgradeTempSuffix';
  try {
    // 先把旧库的 WAL 合入主文件并导出一份一致快照；之后删除旧库旁文件、
    // 替换主文件中断时，下一次启动仍能从主文件得到同样的最新记录。
    await _createLegacySnapshot(path, snapshotPath);
    final snapshot = await _readLegacySnapshot(
      snapshotPath,
      fromVersion,
      assetsDir,
    );
    final rawBundle = fromVersion >= 37
        ? _identityV37(snapshot)
        : _transformLegacyToV37(
            fromVersion: fromVersion,
            snapshot: snapshot,
            now: now,
          );
    final v40Data = fromVersion < 40 ? _projectToV40(rawBundle) : rawBundle;
    final v37Data = fromVersion < 41 ? _projectToV41(v40Data) : v40Data;
    final requiredHashes = _collectReferencedAssetsV37(v37Data.syncedRows);
    for (final hash in requiredHashes) {
      if (!snapshot.assetLengths.containsKey(hash)) {
        throw ClientSchemaUpgradeFailed('旧库引用的附件 $hash 缺失或校验失败，已保留原库');
      }
    }

    final tempFile = File(tempDbPath);
    final assets = AssetStore(assetsDir: assetsDir, clock: () => now);
    final app = AppDatabase(
      NativeDatabase(tempFile, setup: configureZhixinSqliteDatabase),
    );
    final tempRaw = DriftRawDatabase(app);
    try {
      await tempRaw.rawQuery('PRAGMA user_version');
      await tempRaw.transaction((txn) async {
        await _populateUpgradedDatabaseV37(
          txn,
          snapshot: snapshot,
          v37Data: v37Data,
          now: now,
        );
      });

      await _verifyUpgradedDatabaseV37(
        tempRaw,
        assets: assets,
        expectedRows: v37Data.syncedRows,
        requiredAssets: requiredHashes,
      );
      await tempRaw.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
      await tempRaw.rawQuery('PRAGMA journal_mode = DELETE');
    } finally {
      await tempRaw.close();
    }

    await _replaceWithUpgradedDatabase(path, tempDbPath);
    await _deleteUpgradeArtifacts(path);
    await _deleteLegacyRestorePoints(path);
  } catch (error) {
    await _deleteUpgradeArtifacts(path);
    if (error is ClientSchemaUpgradeFailed ||
        error is ClientSchemaDowngradeUnsupported) {
      rethrow;
    }
    throw ClientSchemaUpgradeFailed('本地数据库从 v$fromVersion 升级失败，已保留原库', error);
  }
}

Future<(int, bool)> _inspectLegacyDatabase(String path) async {
  final db = sqlite.sqlite3.open(path);
  try {
    db.execute('PRAGMA busy_timeout = $zhixinSqliteBusyTimeoutMillis');
    db.execute('PRAGMA query_only = ON');
    final version = _pragmaInt(db, 'PRAGMA user_version');
    final hasUserTables = db
        .select(
          "SELECT 1 FROM sqlite_master WHERE type = 'table' "
          "AND name NOT LIKE 'sqlite_%' LIMIT 1",
        )
        .isNotEmpty;
    return (version, hasUserTables);
  } finally {
    db.close();
  }
}

/// 在临时快照文件里保存旧库的一致副本；原库保持可读，校验与变换只读快照。
Future<void> _createLegacySnapshot(String path, String snapshotPath) async {
  final snapshot = File(snapshotPath);
  if (await snapshot.exists()) await snapshot.delete();
  final db = sqlite.sqlite3.open(path);
  try {
    db.execute('PRAGMA busy_timeout = $zhixinSqliteBusyTimeoutMillis');
    final checkpoint = db.select('PRAGMA wal_checkpoint(TRUNCATE)');
    final busy = checkpoint.isEmpty
        ? 0
        : (checkpoint.first.values.first as int? ?? 0);
    if (busy != 0) {
      throw const ClientSchemaUpgradeFailed(
        '旧数据库正被其他进程占用，未能建立升级快照；已保留原库，请关闭其他窗口后重试',
      );
    }
    db.execute('VACUUM INTO ?', [snapshotPath]);
  } finally {
    db.close();
  }
}

/// 只在临时库校验通过后替换主文件；旧库旁文件先删除，此时主文件已包含
/// 全部最新记录，删除或改名任意一步中断都能在下次启动继续升级。
Future<void> _replaceWithUpgradedDatabase(
  String path,
  String tempDbPath,
) async {
  for (final suffix in zhixinDbSideFiles) {
    final tempSide = File('$tempDbPath$suffix');
    if (await tempSide.exists()) await tempSide.delete();
  }
  for (final suffix in zhixinDbSideFiles) {
    final oldSide = File('$path$suffix');
    if (await oldSide.exists()) await oldSide.delete();
  }
  await File(tempDbPath).rename(path);
}

class _LegacySnapshot {
  const _LegacySnapshot({
    required this.legacyTables,
    required this.assessments,
    required this.metaRows,
    required this.assetLengths,
    required this.localMemoryUses,
  });

  final Map<String, Map<String, Map<String, Object?>>> legacyTables;
  final List<Map<String, Object?>> assessments;
  final List<Map<String, Object?>> metaRows;
  final Map<String, int> assetLengths;
  final List<Map<String, Object?>> localMemoryUses;
}

const List<String> _legacyBusinessTables = [
  'learning_goal',
  'material',
  'material_page',
  'conversation',
  'study_plan',
  'plan_item',
  'study_session',
  'attempt',
  'message',
  'memory',
  'memory_usage',
];

Future<_LegacySnapshot> _readLegacySnapshot(
  String path,
  int fromVersion,
  String assetsDir,
) async {
  final oldSqlite = sqlite.sqlite3.open(path);
  try {
    oldSqlite.execute('PRAGMA busy_timeout = $zhixinSqliteBusyTimeoutMillis');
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

    final assessmentRows = tables.contains('assessment')
        ? await selectRows(oldRaw, 'assessment')
        : const <Map<String, Object?>>[];

    // v37 至 v40 的旧本机辅助表 memory_usage 在升至 v41 时已丢弃，不再作为必读源表。
    final sourceTables = fromVersion >= 37
        ? syncedTableNames
        : _legacyBusinessTables;
    final legacyTables = <String, Map<String, Map<String, Object?>>>{};
    for (final table in sourceTables) {
      if (!tables.contains(table)) {
        throw ClientSchemaUpgradeFailed('旧数据库缺少业务表 $table');
      }
      final rows = await selectRows(oldRaw, table);
      legacyTables[table] = {for (final row in rows) '${row['id']}': row};
    }

    final metaRows = tables.contains('app_meta')
        ? await selectRows(oldRaw, 'app_meta')
        : const <Map<String, Object?>>[];

    final localMemoryUses = tables.contains('local_memory_use')
        ? await selectRows(oldRaw, 'local_memory_use')
        : const <Map<String, Object?>>[];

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
      legacyTables: legacyTables,
      assessments: assessmentRows,
      metaRows: metaRows,
      assetLengths: assetLengths,
      localMemoryUses: localMemoryUses,
    );
  } finally {
    oldSqlite.close();
  }
}

class _V37UpgradeBundle {
  const _V37UpgradeBundle({
    required this.syncedRows,
    required this.memoryUsages,
  });

  final Map<String, List<Map<String, Object?>>> syncedRows;
  final List<Map<String, Object?>> memoryUsages;
}

_V37UpgradeBundle _transformLegacyToV37({
  required int fromVersion,
  required _LegacySnapshot snapshot,
  required DateTime now,
}) {
  var tables = snapshot.legacyTables;
  if (fromVersion < 36) {
    tables = _upgradeLegacyToV36Shape(tables, snapshot.assessments);
  }
  return _projectV36ToV37(
    tables,
    localMemoryUses: snapshot.localMemoryUses,
    now: now,
  );
}

/// v37 到 v39 没有表、列或取值转换：业务行与 memory_usage 原样复制。
_V37UpgradeBundle _identityV37(_LegacySnapshot snapshot) => _V37UpgradeBundle(
  syncedRows: {
    for (final table in syncedTableNames)
      table: [
        for (final row
            in snapshot.legacyTables[table]?.values ??
                const <Map<String, Object?>>[])
          Map<String, Object?>.from(row),
      ],
  },
  memoryUsages: [
    for (final row
        in snapshot.legacyTables['memory_usage']?.values ??
            const <Map<String, Object?>>[])
      Map<String, Object?>.from(row),
  ],
);

/// 升至 schema 40（ADR-0152）：
/// 1. `learning_goal` 去掉 `description` 与 `status`，只保留名称与可选截止日期；
/// 2. `knowledge_tag` 去掉 `goal_id`，按全局 `normalized_name` 重算 UUIDv5 并去重；
/// 3. `question_tag` 重映射至新标签主键，重算关联主键并按 `(question_id, tag_id)` 去重。
_V37UpgradeBundle _projectToV40(_V37UpgradeBundle bundle) {
  bool preferRow(Map<String, Object?> candidate, Map<String, Object?> current) {
    final candDeleted = candidate['deleted_at'] != null;
    final currDeleted = current['deleted_at'] != null;
    if (candDeleted != currDeleted) return !candDeleted;
    final candUpdated = (candidate['updated_at'] as String?) ?? '';
    final currUpdated = (current['updated_at'] as String?) ?? '';
    if (candUpdated != currUpdated) {
      return candUpdated.compareTo(currUpdated) > 0;
    }
    return ((candidate['id'] as String?) ?? '').compareTo(
          (current['id'] as String?) ?? '',
        ) >
        0;
  }

  final nextGoals = <Map<String, Object?>>[];
  for (final row in bundle.syncedRows['learning_goal'] ?? const []) {
    final copy = Map<String, Object?>.from(row)
      ..remove('description')
      ..remove('status');
    nextGoals.add(copy);
  }

  final oldToNewTagId = <String, String>{};
  final tagsByNewId = <String, Map<String, Object?>>{};
  for (final row in bundle.syncedRows['knowledge_tag'] ?? const []) {
    final oldId = row['id'] as String?;
    final rawName = (row['name'] as String?) ?? '';
    final rawNorm = (row['normalized_name'] as String?) ?? '';
    final normalized = rawNorm.trim().isNotEmpty
        ? rawNorm.trim()
        : normalizeKnowledgeTagName(rawName);
    if (oldId == null || normalized.isEmpty) continue;
    final newId = knowledgeTagId(normalizedName: normalized);
    oldToNewTagId[oldId] = newId;
    final candidate = <String, Object?>{
      'id': newId,
      'name': rawName.trim().isNotEmpty ? rawName.trim() : normalized,
      'normalized_name': normalized,
      'created_at': row['created_at'],
      'updated_at': row['updated_at'],
      'deleted_at': row['deleted_at'],
    };
    final existing = tagsByNewId[newId];
    if (existing == null || preferRow(candidate, existing)) {
      tagsByNewId[newId] = candidate;
    }
  }

  final linksByNewId = <String, Map<String, Object?>>{};
  for (final row in bundle.syncedRows['question_tag'] ?? const []) {
    final qid = row['question_id'] as String?;
    final oldTagId = row['tag_id'] as String?;
    if (qid == null || oldTagId == null) continue;
    final newTagId = oldToNewTagId[oldTagId];
    if (newTagId == null || !tagsByNewId.containsKey(newTagId)) continue;
    final newId = questionTagId(questionId: qid, tagId: newTagId);
    final candidate = <String, Object?>{
      'id': newId,
      'question_id': qid,
      'tag_id': newTagId,
      'created_at': row['created_at'],
      'updated_at': row['updated_at'],
      'deleted_at': row['deleted_at'],
    };
    final existing = linksByNewId[newId];
    if (existing == null || preferRow(candidate, existing)) {
      linksByNewId[newId] = candidate;
    }
  }

  final nextSynced = <String, List<Map<String, Object?>>>{
    for (final entry in bundle.syncedRows.entries) entry.key: entry.value,
    'learning_goal': nextGoals,
    'knowledge_tag': tagsByNewId.values.toList(growable: false),
    'question_tag': linksByNewId.values.toList(growable: false),
  };
  return _V37UpgradeBundle(
    syncedRows: nextSynced,
    memoryUsages: bundle.memoryUsages,
  );
}

/// 升至 schema 41（ADR-0153）：
/// 1. `plan_item` 去掉 `priority` 与 `estimated_minutes`，状态收为 `todo`/`done`；
/// 2. `memory` 去掉 `goal_id` 与 `material_id`（保留 `source_kind`/`source_id` 供复习隔离），丢弃 `memory_usage`；
/// 3. `study_log` 直接清理历史 `active` 自动心跳行，只保留 `focus` 与 `manual`；
/// 4. `attempt` 将 `draft_text` 合入 `answer_text` 并去掉 `user_basis`。
_V37UpgradeBundle _projectToV41(_V37UpgradeBundle bundle) {
  final nextAttempts = <Map<String, Object?>>[
    for (final row in bundle.syncedRows['attempt'] ?? const [])
      () {
        final next = Map<String, Object?>.from(row);
        final draft = (next.remove('draft_text') as String?) ?? '';
        next.remove('user_basis');
        final answer = (next['answer_text'] as String?) ?? '';
        if (next['submitted_at'] == null && answer.isEmpty) {
          next['answer_text'] = draft;
        }
        return next;
      }(),
  ];
  final nextPlanItems = <Map<String, Object?>>[
    for (final row in bundle.syncedRows['plan_item'] ?? const [])
      (Map<String, Object?>.from(row)
          ..remove('priority')
          ..remove('estimated_minutes'))
        ..['status'] = row['status'] == 'done' ? 'done' : 'todo',
  ];
  final nextStudyLogs = <Map<String, Object?>>[
    for (final row in bundle.syncedRows['study_log'] ?? const [])
      if (row['mode'] != 'active') Map<String, Object?>.from(row),
  ];
  final nextMemories = <Map<String, Object?>>[
    for (final row in bundle.syncedRows['memory'] ?? const [])
      Map<String, Object?>.from(row)
        ..remove('goal_id')
        ..remove('material_id'),
  ];
  final nextSynced = <String, List<Map<String, Object?>>>{
    for (final entry in bundle.syncedRows.entries) entry.key: entry.value,
    'attempt': nextAttempts,
    'plan_item': nextPlanItems,
    'study_log': nextStudyLogs,
    'memory': nextMemories,
  };
  return _V37UpgradeBundle(syncedRows: nextSynced, memoryUsages: const []);
}

Map<String, Map<String, Map<String, Object?>>> _upgradeLegacyToV36Shape(
  Map<String, Map<String, Map<String, Object?>>> source,
  List<Map<String, Object?>> assessments,
) {
  final conversations = source['conversation'] ?? const {};
  final attempts = source['attempt'] ?? const {};
  final oldMessages = source['message'] ?? const {};

  final messageConversation = <String, String>{};
  final userMessages = <String, List<String>>{};
  for (final entry in oldMessages.entries) {
    final cid = entry.value['conversation_id'];
    if (cid is! String) continue;
    messageConversation[entry.key] = cid;
    if (entry.value['role'] == 'user') {
      (userMessages[cid] ??= []).add(entry.key);
    }
  }
  for (final list in userMessages.values) {
    list.sort();
  }

  String? questionFor(String attemptId, String cid) {
    final fixed = conversations[cid]?['question_message_id'];
    if (fixed is String &&
        fixed.isNotEmpty &&
        messageConversation[fixed] == cid) {
      return fixed;
    }
    final candidates = userMessages[cid] ?? const [];
    String? earlier;
    for (final id in candidates) {
      if (id.compareTo(attemptId) < 0) earlier = id;
    }
    if (earlier != null) return earlier;
    return candidates.isEmpty ? null : candidates.last;
  }

  final modelByAttempt = <String, Map<String, Object?>>{};
  final userByAttempt = <String, Map<String, Object?>>{};
  for (final assessment in assessments) {
    final aid = assessment['attempt_id'];
    if (aid is! String) continue;
    final target = switch (assessment['kind']) {
      'model' => modelByAttempt,
      'user' => userByAttempt,
      _ => null,
    };
    if (target == null) continue;
    final cur = target[aid];
    if (cur == null || '${assessment['id']}'.compareTo('${cur['id']}') > 0) {
      target[aid] = assessment;
    }
  }

  final newMessages = <String, Map<String, Object?>>{
    for (final entry in oldMessages.entries)
      entry.key: {...entry.value, 'attempt_id': null},
  };
  final newAttempts = <String, Map<String, Object?>>{};
  var helpSeq = 0;

  for (final entry in attempts.entries) {
    final aid = entry.key;
    final old = entry.value;
    final cid = old['conversation_id'] as String? ?? '';
    final model = modelByAttempt[aid];
    final user = userByAttempt[aid];
    final fallbackTime = old['updated_at'] ?? old['created_at'] ?? '';
    final helps = _decodeHelpEntries(old['help_json']);

    newAttempts[aid] = {
      for (final f in old.entries)
        if (f.key != 'help_json') f.key: f.value,
      'question_message_id': questionFor(aid, cid),
      'source_message_id': null,
      'model_result': model?['result'],
      'model_basis': model?['basis'],
      'model_at': model?['updated_at'] ?? model?['created_at'],
      'user_basis': user?['result'],
    };

    for (final help in helps) {
      final content = help['content'];
      if (content is! String || content.trim().isEmpty) continue;
      final id = _v36HelpMessageId(aid, helpSeq++);
      final at = help['at'];
      newMessages[id] = {
        'id': id,
        'conversation_id': cid,
        'role': 'assistant',
        'content': content,
        'attempt_id': aid,
        'image_hashes_json': null,
        'structured_json': _v36HelpPayload(help),
        'created_at': at is String && at.isNotEmpty ? at : fallbackTime,
      };
    }
  }

  return {...source, 'attempt': newAttempts, 'message': newMessages};
}

_V37UpgradeBundle _projectV36ToV37(
  Map<String, Map<String, Map<String, Object?>>> v36, {
  required List<Map<String, Object?>> localMemoryUses,
  required DateTime now,
}) {
  final nowIso = formatDateTime(now);
  final out = <String, List<Map<String, Object?>>>{
    for (final name in syncedTableNames) name: [],
  };

  // 1. learning_goal
  final validGoalIds = <String>{};
  for (final r in (v36['learning_goal'] ?? const {}).values) {
    final id = r['id'] as String;
    validGoalIds.add(id);
    out['learning_goal']!.add({
      'id': id,
      'title': r['title'] ?? '',
      'description': r['scope_text'] ?? '',
      'status': _allowIn(r['status'], const {
        'active',
        'paused',
        'done',
      }, fallback: 'active'),
      'target_date': r['due_date'],
      'created_at': _utcIso(r['created_at'], nowIso),
      'updated_at': _utcIso(r['updated_at'], nowIso),
      'deleted_at': null,
    });
  }

  // 2. material & material_page
  final pagesByMaterial = <String, List<Map<String, Object?>>>{};
  for (final pRow in (v36['material_page'] ?? const {}).values) {
    final mid = pRow['material_id'] as String?;
    if (mid == null) continue;
    (pagesByMaterial[mid] ??= []).add(pRow);
  }
  final validMaterialIds = <String>{};
  for (final r in (v36['material'] ?? const {}).values) {
    final id = r['id'] as String;
    validMaterialIds.add(id);
    final gid = r['goal_id'] as String?;
    final fileName = r['source_file_name'] as String?;
    final pages = pagesByMaterial[id] ?? const [];
    out['material']!.add({
      'id': id,
      'goal_id': gid != null && validGoalIds.contains(gid) ? gid : null,
      'title': r['title'] ?? '',
      'source_kind': _mapMaterialSourceKind(r['kind'] as String?, fileName),
      'source_file_name': fileName,
      'source_file_hash': r['source_file_hash'],
      'last_read_page': 1,
      'total_pages': pages.length,
      'outline_json': null,
      'parse_status': 'ready',
      'created_at': _utcIso(r['created_at'], nowIso),
      'updated_at': _utcIso(r['updated_at'], nowIso),
      'deleted_at': null,
    });
  }
  for (final r in (v36['material_page'] ?? const {}).values) {
    final mid = r['material_id'] as String?;
    if (mid == null || !validMaterialIds.contains(mid)) continue;
    out['material_page']!.add({
      'id': r['id'],
      'material_id': mid,
      'page_no': r['page_no'],
      'label': r['label'] ?? '',
      'content': r['content'] ?? '',
      'image_hash': null,
      'created_at': _utcIso(r['created_at'], nowIso),
      'updated_at': _utcIso(r['updated_at'], nowIso),
      'deleted_at': null,
    });
  }

  // 3. conversation
  final convMap = v36['conversation'] ?? const {};
  final validConvIds = <String>{};
  for (final r in convMap.values) {
    final id = r['id'] as String;
    validConvIds.add(id);
    final gid = r['goal_id'] as String?;
    final mid = r['material_id'] as String?;
    final ended = r['ended_at'];
    out['conversation']!.add({
      'id': id,
      'goal_id': gid != null && validGoalIds.contains(gid) ? gid : null,
      'material_id': mid != null && validMaterialIds.contains(mid) ? mid : null,
      'title': r['title'] ?? '',
      'ended_at': ended == null ? null : _utcIso(ended, nowIso),
      'created_at': _utcIso(r['created_at'], nowIso),
      'updated_at': _utcIso(r['updated_at'], nowIso),
      'deleted_at': null,
    });
  }

  // 4. question & attempt
  final oldMsgMap = v36['message'] ?? const {};
  final attemptsByConvQuestion = <String, List<Map<String, Object?>>>{};
  for (final a in (v36['attempt'] ?? const {}).values) {
    final cid = a['conversation_id'] as String?;
    if (cid == null || !validConvIds.contains(cid)) continue;
    final qMsgId = (a['question_message_id'] as String?) ?? '';
    final groupKey = '$cid|$qMsgId';
    (attemptsByConvQuestion[groupKey] ??= []).add(a);
  }

  final attemptQuestionId = <String, String>{};
  final validQuestionIds = <String>{};
  final validAttemptIds = <String>{};

  for (final entry in attemptsByConvQuestion.entries) {
    final groupAttempts = [...entry.value]
      ..sort((a, b) => '${a['id']}'.compareTo('${b['id']}'));
    final first = groupAttempts.first;
    final cid = first['conversation_id'] as String;
    final conv = convMap[cid]!;
    final qMsgId = (first['question_message_id'] as String?) ?? '';
    final qMsg = qMsgId.isNotEmpty ? oldMsgMap[qMsgId] : null;
    final qId = uuidV5('v37_question:$cid:$qMsgId');
    validQuestionIds.add(qId);

    var latestSolution = '';
    var reviewCount = 0;
    String? lastAttempted;
    bool? latestCorrect;
    for (final a in groupAttempts) {
      attemptQuestionId[a['id'] as String] = qId;
      final sol = (a['solution'] as String?)?.trim() ?? '';
      if (sol.isNotEmpty) latestSolution = sol;
      final sub = a['submitted_at'];
      if (sub != null) {
        reviewCount++;
        lastAttempted = _utcIso(sub, nowIso);
        if (a['is_correct'] is int) {
          latestCorrect = (a['is_correct'] as int) == 1;
        }
      }
    }

    final mastery = latestCorrect == null
        ? 'unmastered'
        : latestCorrect
        ? 'basic'
        : 'unmastered';
    final intervalDays = latestCorrect == false
        ? 1
        : (latestCorrect == true ? 3 : 0);
    final nextReview = latestCorrect == null
        ? null
        : formatDateTime(now.toUtc().add(Duration(days: intervalDays)));

    final gid = conv['goal_id'] as String?;
    final mid = conv['material_id'] as String?;
    final rawPageNo = conv['page_no'] as int?;
    out['question']!.add({
      'id': qId,
      'goal_id': gid != null && validGoalIds.contains(gid) ? gid : null,
      'conversation_id': cid,
      'origin_message_id': qMsgId.isEmpty ? null : qMsgId,
      'material_id': mid != null && validMaterialIds.contains(mid) ? mid : null,
      'page_no': rawPageNo != null && rawPageNo >= 1 ? rawPageNo : null,
      'stem':
          (qMsg?['content'] as String?) ??
          (conv['source_ref'] as String? ?? ''),
      'image_hashes_json': _normalizedHashesJson(qMsg?['image_hashes_json']),
      'reference_solution': latestSolution,
      'mastery': mastery,
      'hint_level': 0,
      'interval_days': intervalDays,
      'review_count': reviewCount,
      'next_review_at': nextReview,
      'last_attempted_at': lastAttempted,
      'created_at': _utcIso(qMsg?['created_at'] ?? conv['created_at'], nowIso),
      'updated_at': _utcIso(conv['updated_at'], nowIso),
      'deleted_at': null,
    });
  }

  for (final a in (v36['attempt'] ?? const {}).values) {
    final id = a['id'] as String;
    final qId = attemptQuestionId[id];
    if (qId == null) continue;
    validAttemptIds.add(id);
  }
  for (final a in (v36['attempt'] ?? const {}).values) {
    final id = a['id'] as String;
    final qId = attemptQuestionId[id];
    if (qId == null) continue;
    final submitted = a['submitted_at'];
    final userAnswer = (a['user_answer'] as String?) ?? '';
    final redo = a['redo_of_attempt_id'] as String?;
    out['attempt']!.add({
      'id': id,
      'question_id': qId,
      'source_message_id': a['source_message_id'],
      'answer_text': submitted != null ? userAnswer : '',
      'draft_text': submitted == null ? userAnswer : '',
      'solution_note': (a['solution'] as String?) ?? '',
      'is_correct': a['is_correct'],
      'max_hint_level': 0,
      'feedback': (a['feedback'] as String?) ?? '',
      'model_result': _mapLegacyModelResult(a['model_result'] as String?),
      'model_basis': a['model_basis'],
      'user_basis': a['user_basis'],
      'redo_of_attempt_id': redo != null && validAttemptIds.contains(redo)
          ? redo
          : null,
      'submitted_at': submitted == null ? null : _utcIso(submitted, nowIso),
      'created_at': _utcIso(a['created_at'], nowIso),
      'updated_at': _utcIso(a['updated_at'], nowIso),
      'deleted_at': null,
    });
  }

  // 5. message
  for (final m in oldMsgMap.values) {
    final cid = m['conversation_id'] as String?;
    if (cid == null || !validConvIds.contains(cid)) continue;
    final aid = m['attempt_id'] as String?;
    final qId = aid != null ? attemptQuestionId[aid] : null;
    final role = m['role'] == 'user' ? 'user' : 'assistant';
    final helpKind = _extractHelpKind(m['structured_json']);
    final created = _utcIso(m['created_at'], nowIso);
    out['message']!.add({
      'id': m['id'],
      'conversation_id': cid,
      'question_id': qId != null && validQuestionIds.contains(qId) ? qId : null,
      'attempt_id': aid != null && validAttemptIds.contains(aid) ? aid : null,
      'role': role,
      'help_kind': helpKind,
      'content': (m['content'] as String?) ?? '',
      'image_hashes_json': _normalizedHashesJson(m['image_hashes_json']),
      'structured_json': m['structured_json'],
      'created_at': created,
      'updated_at': _utcIso(m['updated_at'] ?? m['created_at'], created),
      'deleted_at': null,
    });
  }

  // 6. plan_item (resolving study_plan.material_id if present)
  final studyPlans = v36['study_plan'] ?? const {};
  for (final r in (v36['plan_item'] ?? const {}).values) {
    final gid = r['goal_id'] as String?;
    final cid = r['conversation_id'] as String?;
    final spId = r['study_plan_id'] as String?;
    final mid = spId != null
        ? (studyPlans[spId]?['material_id'] as String?)
        : null;
    final pageFrom = r['page_from'] as int?;
    final est = r['est_minutes'] as int?;
    final due = r['due_at'];
    final completed = r['completed_at'];
    out['plan_item']!.add({
      'id': r['id'],
      'goal_id': gid != null && validGoalIds.contains(gid) ? gid : null,
      'conversation_id': cid != null && validConvIds.contains(cid) ? cid : null,
      'question_id': null,
      'material_id': mid != null && validMaterialIds.contains(mid) ? mid : null,
      'page_no': pageFrom != null && pageFrom >= 1 ? pageFrom : null,
      'title': r['title'] ?? '',
      'note': r['note'] ?? '',
      'status': _allowIn(r['status'], const {
        'todo',
        'doing',
        'done',
        'deferred',
      }, fallback: 'todo'),
      'priority': r['priority'] ?? 0,
      'estimated_minutes': est != null && est >= 5 && est <= 240 ? est : null,
      'due_at': due == null ? null : _utcIso(due, nowIso),
      'completed_at': completed == null ? null : _utcIso(completed, nowIso),
      'created_at': _utcIso(r['created_at'], nowIso),
      'updated_at': _utcIso(r['updated_at'], nowIso),
      'deleted_at': null,
    });
  }

  // 7. study_session -> study_log (only closed sessions with duration > 0s)
  for (final s in (v36['study_session'] ?? const {}).values) {
    final sAtRaw = s['started_at'] as String?;
    final eAtRaw = s['ended_at'] as String?;
    if (sAtRaw == null || eAtRaw == null) continue;
    final sAt = DateTime.tryParse(sAtRaw)?.toUtc();
    final eAt = DateTime.tryParse(eAtRaw)?.toUtc();
    if (sAt == null || eAt == null) continue;
    final secs = eAt.difference(sAt).inSeconds;
    if (secs <= 0) continue;
    final gid = s['goal_id'] as String?;
    final cid = s['conversation_id'] as String?;
    out['study_log']!.add({
      'id': s['id'],
      'goal_id': gid != null && validGoalIds.contains(gid) ? gid : null,
      'material_id': null,
      'conversation_id': cid != null && validConvIds.contains(cid) ? cid : null,
      'question_id': null,
      'mode': 'focus',
      'started_at': formatDateTime(sAt),
      'ended_at': formatDateTime(eAt),
      'duration_seconds': secs,
      'note': (s['summary'] as String?) ?? '',
      'created_at': _utcIso(s['created_at'], nowIso),
      'updated_at': _utcIso(s['updated_at'], nowIso),
      'deleted_at': null,
    });
  }

  // 8. memory & memory_usage (merge across devices + local_memory_use into single row per memory)
  final validMemoryIds = <String>{};
  for (final r in (v36['memory'] ?? const {}).values) {
    final id = r['id'] as String;
    validMemoryIds.add(id);
    final scope = r['scope'] as String?;
    String? gid;
    String? mid;
    if (scope != null && scope.startsWith('goal:')) {
      final candidate = scope.substring(5);
      if (validGoalIds.contains(candidate)) gid = candidate;
    } else if (scope != null && scope.startsWith('material:')) {
      final candidate = scope.substring(9);
      if (validMaterialIds.contains(candidate)) mid = candidate;
    }
    final until = r['valid_until'];
    final kind = r['kind'] as String?;
    final pinned =
        scope == null &&
            until == null &&
            (kind == 'semantic' || kind == 'procedural')
        ? 1
        : 0;
    final updated = _utcIso(r['updated_at'], nowIso);
    final isDeleted = r['status'] == 'deleted';
    out['memory']!.add({
      'id': id,
      'goal_id': gid,
      'material_id': mid,
      'content': r['content'] ?? '',
      'is_pinned': pinned,
      'valid_until': until == null ? null : _utcIso(until, nowIso),
      'source_kind': switch (r['source_kind']) {
        'user' => 'user',
        'message' => 'conversation',
        'attempt' => 'attempt',
        'session' => 'manual',
        _ => 'user',
      },
      'source_id': r['source_id'],
      'created_at': _utcIso(r['created_at'], nowIso),
      'updated_at': updated,
      'deleted_at': isDeleted ? updated : null,
    });
  }

  final usageAgg = <String, ({int recall, int search, String? lastUsed})>{};
  for (final u in (v36['memory_usage'] ?? const {}).values) {
    final memId = u['memory_id'] as String?;
    if (memId == null || !validMemoryIds.contains(memId)) continue;
    final cur = usageAgg[memId] ?? (recall: 0, search: 0, lastUsed: null);
    final rCount = (u['recall_count'] as int? ?? 0) + cur.recall;
    final sCount = (u['search_count'] as int? ?? 0) + cur.search;
    final latest = _maxIso(
      cur.lastUsed,
      _maxIso(
        _optUtcIso(u['last_recalled_at']),
        _optUtcIso(u['last_searched_at']),
      ),
    );
    usageAgg[memId] = (recall: rCount, search: sCount, lastUsed: latest);
  }
  for (final l in localMemoryUses) {
    final memId = l['memory_id'] as String?;
    if (memId == null || !validMemoryIds.contains(memId)) continue;
    final cur = usageAgg[memId] ?? (recall: 0, search: 0, lastUsed: null);
    final isSearch = l['kind'] == 'search';
    final used = _optUtcIso(l['used_at']);
    usageAgg[memId] = (
      recall: cur.recall + (isSearch ? 0 : 1),
      search: cur.search + (isSearch ? 1 : 0),
      lastUsed: _maxIso(cur.lastUsed, used),
    );
  }
  final usages = [
    for (final e in usageAgg.entries)
      {
        'memory_id': e.key,
        'recall_count': e.value.recall,
        'search_count': e.value.search,
        'last_used_at': e.value.lastUsed,
      },
  ];

  return _V37UpgradeBundle(syncedRows: out, memoryUsages: usages);
}

Future<void> _populateUpgradedDatabaseV37(
  RawExecutor txn, {
  required _LegacySnapshot snapshot,
  required _V37UpgradeBundle v37Data,
  required DateTime now,
}) async {
  final stamp = formatDateTime(now);
  for (final row in snapshot.metaRows) {
    final key = row['key']! as String;
    if (key == syncProtocolVersionMetaKey ||
        key == 'schema_version' ||
        key == 'revision_auto_retention_from' ||
        key == 'auto_retention_from' ||
        key == 'memory_usage_started_at' ||
        key.startsWith('plugin.enabled.') ||
        key == 'sync_last_seq' ||
        key == 'sync_generation') {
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
      'mime_type': 'application/octet-stream',
      'created_at': stamp,
    }, replace: true);
  }

  for (final table in syncedTableNames) {
    final rows = v37Data.syncedRows[table] ?? const [];
    for (final row in rows) {
      await insertRow(txn, table, row);
      await insertRow(txn, 'sync_outbox', {
        'table_name': table,
        'row_id': row['id'],
        'queued_at': stamp,
      }, replace: true);
    }
  }
}

Future<void> _verifyUpgradedDatabaseV37(
  RawDatabase db, {
  required AssetStore assets,
  required Map<String, List<Map<String, Object?>>> expectedRows,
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
  for (final table in syncedTableNames) {
    final expected = expectedRows[table] ?? const [];
    final actual = await selectRows(db, table, columns: ['id']);
    if (actual.length != expected.length) {
      throw ClientSchemaUpgradeFailed(
        '升级后 $table 行数不一致（预期 ${expected.length}，实际 ${actual.length}）',
      );
    }
  }
  for (final hash in requiredAssets) {
    if (!await assets.verify(db, hash)) {
      throw ClientSchemaUpgradeFailed('升级后附件 $hash 缺失或校验失败');
    }
  }
}

Set<String> _collectReferencedAssetsV37(
  Map<String, List<Map<String, Object?>>> rowsByTable,
) {
  final fakePayloadRefs = <String>{};
  for (final entry in rowsByTable.entries) {
    for (final row in entry.value) {
      fakePayloadRefs.addAll(AssetStore.hashesInPayload(entry.key, row));
    }
  }
  return fakePayloadRefs;
}

String _utcIso(Object? raw, String fallback) {
  if (raw is String && raw.trim().isNotEmpty) {
    final parsed = DateTime.tryParse(raw.trim());
    if (parsed != null) return formatDateTime(parsed);
  }
  return fallback;
}

String? _optUtcIso(Object? raw) {
  if (raw is String && raw.trim().isNotEmpty) {
    final parsed = DateTime.tryParse(raw.trim());
    if (parsed != null) return formatDateTime(parsed);
  }
  return null;
}

String? _maxIso(String? a, String? b) {
  if (a == null) return b;
  if (b == null) return a;
  return a.compareTo(b) >= 0 ? a : b;
}

String _allowIn(
  Object? value,
  Set<String> allowed, {
  required String fallback,
}) {
  if (value is String && allowed.contains(value)) return value;
  return fallback;
}

String _mapMaterialSourceKind(String? legacyKind, String? fileName) {
  final lower = (fileName ?? '').toLowerCase();
  if (lower.endsWith('.pdf')) return 'pdf';
  if (lower.endsWith('.docx')) return 'docx';
  if (lower.endsWith('.md') || lower.endsWith('.markdown')) return 'markdown';
  if (legacyKind == 'text') return 'text';
  if (legacyKind == 'slides' || legacyKind == 'book') return 'manual';
  return 'text';
}

String? _mapLegacyModelResult(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  const valid = {'correct', 'partial', 'wrong', 'uncertain'};
  if (valid.contains(raw)) return raw;
  return 'uncertain';
}

String? _extractHelpKind(Object? structuredJson) {
  if (structuredJson is! String || structuredJson.trim().isEmpty) return null;
  try {
    final decoded = jsonDecode(structuredJson);
    if (decoded is Map) {
      final hk = decoded['help_kind'];
      if (hk is String &&
          const {'hint', 'explain', 'check', 'grade'}.contains(hk)) {
        return hk;
      }
    }
  } catch (_) {}
  return null;
}

String _normalizedHashesJson(Object? raw) {
  if (raw is! String || raw.trim().isEmpty) return '[]';
  try {
    final decoded = jsonDecode(raw);
    if (decoded is List) return jsonEncode(decoded);
  } catch (_) {}
  return '[]';
}

List<Map<String, Object?>> _decodeHelpEntries(Object? raw) {
  if (raw is! String || raw.trim().isEmpty) return const [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    return [
      for (final item in decoded)
        if (item is Map) item.cast<String, Object?>(),
    ];
  } on FormatException {
    return const [];
  }
}

String? _v36HelpPayload(Map<String, Object?> help) {
  final payload = <String, Object?>{};
  final kind = help['kind'];
  if (kind is String && kind.isNotEmpty && kind != 'discuss') {
    payload['help_kind'] = kind;
  }
  if (help['from_model'] is bool) payload['model'] = help['from_model'];
  final failure = help['model_failure'];
  final quota = help['model_quota_reason'];
  if (failure is String || quota is String) {
    payload['model_failed'] = true;
    if (failure is String) payload['model_failure'] = failure;
    if (quota is String) payload['model_quota_reason'] = quota;
  }
  final memories = help['memories'];
  if (memories is List && memories.isNotEmpty) {
    payload['memory_items'] = memories;
  }
  final notices = help['notices'];
  if (notices is List && notices.isNotEmpty) payload['notices'] = notices;
  final pages = help['used_pages'];
  if (pages is List && pages.isNotEmpty) payload['used_pages'] = pages;
  return payload.isEmpty ? null : jsonEncode(payload);
}

String _v36HelpMessageId(String attemptId, int index) {
  final digest = sha256.convert(utf8.encode('zhixin-help:$attemptId:$index'));
  final bytes = Uint8List.fromList(digest.bytes.sublist(0, 16));
  bytes[6] = (bytes[6] & 0x0f) | 0x70;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final buffer = StringBuffer();
  for (var i = 0; i < bytes.length; i++) {
    if (i == 4 || i == 6 || i == 8 || i == 10) buffer.write('-');
    buffer.write(bytes[i].toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

int _pragmaInt(sqlite.Database db, String sql) {
  final rows = db.select(sql);
  if (rows.isEmpty) return 0;
  final value = rows.first.values.first;
  return value is int ? value : 0;
}

Future<void> _deleteLegacyRestorePoints(String dbPath) async {
  try {
    final dir = Directory(p.join(p.dirname(dbPath), 'restore_points'));
    if (await dir.exists()) await dir.delete(recursive: true);
  } catch (_) {}
}

Future<void> _deleteUpgradeArtifacts(String path) async {
  for (final suffix in _upgradeArtifactSuffixes) {
    final f = File('$path$suffix');
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}
