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
import '../../domain/rules/uuid_v7.dart';
import '../../domain/rules/builtin_personas.dart';
import '../../domain/models/chat_message_payload.dart';
import 'schema_increment.dart';
import '../../domain/models/zhixin_link.dart';
import '../asset_store.dart';
import '../attachment_store.dart' show AttachmentColumns;
import 'app_database.dart' show zhixinDbSideFiles;
import 'drift/app_database.dart';
import 'drift/drift_raw.dart';
import 'drift/tables.dart' show syncedTableNames;
import 'raw_executor.dart';
import 'sql.dart';
import 'sqlite_settings.dart';

/// 从这一版起的本地库提供无损数据转换升级至 schema 43。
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

/// 打开本地库前检查并从 v33–v42 无损转换升级至 schema 43（01 §7.4）。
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
  if (fromVersion >= 43) {
    upgradeFrozenSchema(path, targetVersion: zhixinSchemaVersion, now: now);
    return;
  }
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
    final v41Data = fromVersion < 41 ? _projectToV41(v40Data) : v40Data;
    final v42Data = fromVersion < 42 ? _projectToV42(v41Data) : v41Data;
    final v43Data = _projectToV43(v42Data, snapshot.metaRows, now);
    final requiredHashes = _collectProjectedAssets(v43Data.syncedRows);
    for (final hash in requiredHashes) {
      if (fromVersion == 42) {
        final file = AssetStore.fileInRoot(assetsDir, hash);
        if (await file.exists() &&
            AssetStore.hashBytes(await file.readAsBytes()) == hash) {
          continue;
        }
      }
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
          v37Data: v43Data,
          now: now,
        );
      });

      await _verifyUpgradedDatabaseV37(
        tempRaw,
        assets: assets,
        expectedRows: v43Data.syncedRows,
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
  });

  final Map<String, Map<String, Map<String, Object?>>> legacyTables;
  final List<Map<String, Object?>> assessments;
  final List<Map<String, Object?>> metaRows;
  final Map<String, int> assetLengths;
}

/// schema 41 的 12 张同步业务表；v37–v41 旧库按这份清单读表。
///
/// schema 42 的 [syncedTableNames] 只含 9 张表，但升级 v37–v41 旧库时仍要读到
/// 已删除的标签表来合成 `question.tags`，所以旧表清单单独保留。
const List<String> _legacySyncedTableNames = [
  'learning_goal',
  'material',
  'material_page',
  'knowledge_tag',
  'conversation',
  'question',
  'question_tag',
  'attempt',
  'message',
  'plan_item',
  'study_log',
  'memory',
];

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

    final sourceTables = fromVersion == 42
        ? const [
            'learning_goal',
            'material',
            'material_page',
            'question',
            'attempt',
            'conversation',
            'message',
            'plan_item',
            'memory',
          ]
        : fromVersion >= 37
        ? _legacySyncedTableNames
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
      metaRows: [...metaRows],
      assetLengths: assetLengths,
    );
  } finally {
    oldSqlite.close();
  }
}

class _V37UpgradeBundle {
  const _V37UpgradeBundle({required this.syncedRows});

  final Map<String, List<Map<String, Object?>>> syncedRows;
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
  return _projectV36ToV37(tables, now: now);
}

/// v37 到 v39 没有表、列或取值转换：业务行原样复制。
_V37UpgradeBundle _identityV37(_LegacySnapshot snapshot) => _V37UpgradeBundle(
  syncedRows: {
    for (final table in _legacySyncedTableNames)
      table: [
        for (final row
            in snapshot.legacyTables[table]?.values ??
                const <Map<String, Object?>>[])
          Map<String, Object?>.from(row),
      ],
  },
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
  return _V37UpgradeBundle(syncedRows: nextSynced);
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
  return _V37UpgradeBundle(syncedRows: nextSynced);
}

/// 升至 schema 42（ADR-0154、ADR-0155）：
/// 1. 删除 `knowledge_tag` 与 `question_tag`，标签名称合成 `question.tags`；
/// 2. `question` 的 `conversation_id` 与 `origin_message_id` 收敛为 `origin_link`；
/// 3. `conversation` 用 `attempt_id` 显式表达求助线程并删除 `ended_at`；
/// 4. `attempt` 的 `max_hint_level` 收敛为 `used_hint`，删除 `redo_of_attempt_id`；
/// 5. `message` 删除 `question_id` 与 `attempt_id`，`check` 不再作为 `help_kind`；
/// 6. `plan_item` 只留关联题目、标题、状态与 `start_at`（取自原 `due_at`）；
/// 7. `memory` 的 `source_kind` 与 `source_id` 合成 `ZhixinLink`；
/// 8. `study_log` 整表丢弃，`asset_object` 不再进入新库。
_V37UpgradeBundle _projectToV42(_V37UpgradeBundle bundle) {
  final rows = bundle.syncedRows;
  Map<String, Map<String, Object?>> byId(String table) => {
    for (final row in rows[table] ?? const <Map<String, Object?>>[])
      '${row['id']}': row,
  };

  final messages = byId('message');
  final attempts = byId('attempt');
  final conversations = byId('conversation');
  final questions = byId('question');
  final tags = byId('knowledge_tag');

  // 1. question.tags：只取未删除的关联，按关联创建顺序收集名称，去重后稳定排序。
  final linksByQuestion = <String, List<Map<String, Object?>>>{};
  for (final row in rows['question_tag'] ?? const <Map<String, Object?>>[]) {
    if (row['deleted_at'] != null) continue;
    final questionId = row['question_id'] as String?;
    final tagId = row['tag_id'] as String?;
    if (questionId == null || tagId == null) continue;
    final tag = tags[tagId];
    if (tag == null || tag['deleted_at'] != null) continue;
    (linksByQuestion[questionId] ??= []).add(row);
  }
  final tagsByQuestion = <String, String>{};
  for (final entry in linksByQuestion.entries) {
    final ordered = [...entry.value]
      ..sort((a, b) {
        final byTime = '${a['created_at'] ?? ''}'.compareTo(
          '${b['created_at'] ?? ''}',
        );
        return byTime != 0 ? byTime : '${a['id']}'.compareTo('${b['id']}');
      });
    final names = <String>[];
    final seen = <String>{};
    for (final link in ordered) {
      final tag = tags['${link['tag_id']}'];
      final name = _normalizedTagName('${tag?['name'] ?? ''}');
      if (name.isEmpty) continue;
      if (seen.add(name.toLowerCase())) names.add(name);
    }
    tagsByQuestion[entry.key] = jsonEncode(names);
  }

  // 2. 求助线程：没有用户消息、且消息带 attempt_id 的讨论属于该次作答。
  final messagesByConversation = <String, List<Map<String, Object?>>>{};
  for (final message in messages.values) {
    if (message['deleted_at'] != null) continue;
    final conversationId = message['conversation_id'] as String?;
    if (conversationId == null) continue;
    (messagesByConversation[conversationId] ??= []).add(message);
  }
  final candidateAttempts = <String, String>{};
  for (final entry in messagesByConversation.entries) {
    if (entry.value.any((message) => message['role'] == 'user')) continue;
    final candidates = [
      for (final message in entry.value)
        if (message['attempt_id'] is String &&
            attempts.containsKey(message['attempt_id']))
          message,
    ];
    if (candidates.isEmpty) continue;
    candidates.sort((a, b) {
      final byTime = '${a['created_at'] ?? ''}'.compareTo(
        '${b['created_at'] ?? ''}',
      );
      return byTime != 0 ? byTime : '${a['id']}'.compareTo('${b['id']}');
    });
    candidateAttempts[entry.key] = candidates.last['attempt_id'] as String;
  }
  // 同一个 attempt 被多条讨论命中时只保留创建最早的一条，满足唯一索引。
  final attemptThreadConversation = <String, String>{};
  final linkedAttempts = <String>{};
  final orderedConversations = candidateAttempts.keys.toList()
    ..sort((a, b) {
      final byTime = '${conversations[a]?['created_at'] ?? ''}'.compareTo(
        '${conversations[b]?['created_at'] ?? ''}',
      );
      return byTime != 0 ? byTime : a.compareTo(b);
    });
  for (final conversationId in orderedConversations) {
    final attemptId = candidateAttempts[conversationId]!;
    if (!linkedAttempts.add(attemptId)) continue;
    attemptThreadConversation[conversationId] = attemptId;
  }

  // 3. question 行：来源讨论链接与标签数组。
  final nextQuestions = <Map<String, Object?>>[];
  for (final row in rows['question'] ?? const <Map<String, Object?>>[]) {
    final id = row['id'];
    final conversationId = row['conversation_id'] as String?;
    final originMessageId = row['origin_message_id'] as String?;
    String? originLink;
    if (conversationId != null &&
        conversations.containsKey(conversationId) &&
        attemptThreadConversation[conversationId] == null) {
      final messageId =
          originMessageId != null &&
              messages[originMessageId]?['conversation_id'] == conversationId
          ? originMessageId
          : null;
      originLink = ZhixinLink.of(
        ZhixinLinkKind.conversation,
        conversationId,
        messageId: messageId,
      ).uri;
    }
    nextQuestions.add({
      'id': id,
      'goal_id': row['goal_id'],
      'material_id': row['material_id'],
      'page_no': row['page_no'],
      'origin_link': originLink,
      'stem': row['stem'] ?? '',
      'image_hashes_json': row['image_hashes_json'] ?? '[]',
      'reference_solution': row['reference_solution'] ?? '',
      'tags': tagsByQuestion['$id'] ?? '[]',
      'mastery': row['mastery'] ?? 'unmastered',
      'interval_days': row['interval_days'] ?? 0,
      'review_count': row['review_count'] ?? 0,
      'next_review_at': row['next_review_at'],
      'created_at': row['created_at'],
      'updated_at': row['updated_at'],
      'deleted_at': row['deleted_at'],
    });
  }

  // 4. attempt 行：提示层级收敛为布尔 used_hint。
  final nextAttempts = <Map<String, Object?>>[];
  for (final row in rows['attempt'] ?? const <Map<String, Object?>>[]) {
    final maxHintLevel = row['max_hint_level'];
    nextAttempts.add({
      'id': row['id'],
      'question_id': row['question_id'],
      'source_message_id': row['source_message_id'],
      'answer_text': row['answer_text'] ?? '',
      'solution_note': row['solution_note'] ?? '',
      'is_correct': row['is_correct'],
      'used_hint': maxHintLevel is int && maxHintLevel > 0 ? 1 : 0,
      'feedback': row['feedback'] ?? '',
      'model_result': row['model_result'],
      'model_basis': row['model_basis'],
      'submitted_at': row['submitted_at'],
      'created_at': row['created_at'],
      'updated_at': row['updated_at'],
      'deleted_at': row['deleted_at'],
    });
  }

  // 5. conversation 行：显式求助线程并删除结束时间。
  final nextConversations = <Map<String, Object?>>[];
  for (final row in rows['conversation'] ?? const <Map<String, Object?>>[]) {
    final id = '${row['id']}';
    nextConversations.add({
      'id': row['id'],
      'goal_id': row['goal_id'],
      'material_id': row['material_id'],
      'attempt_id': attemptThreadConversation[id],
      'title': row['title'] ?? '',
      'created_at': row['created_at'],
      'updated_at': row['updated_at'],
      'deleted_at': row['deleted_at'],
    });
  }

  // 6. message 行：删除题目与作答外键，check 不再作为帮助种类。
  //
  // 这里不把旧的 question_id 与 attempt_id 写进 structured_json，是已知取舍：
  // 历史消息的聚焦信息因此不回填，升级后题目页只按 conversation.attempt_id
  // 识别求助线程，旧自由讨论里提及本题的消息留在原讨论中，由 origin_link 回到
  // 来源讨论查看。补写会改掉历史载荷形状，并让消息与题目之间重新出现无主引用，
  // 所以按不回填处理。
  final nextMessages = <Map<String, Object?>>[];
  for (final row in rows['message'] ?? const <Map<String, Object?>>[]) {
    final helpKind = row['help_kind'];
    nextMessages.add({
      'id': row['id'],
      'conversation_id': row['conversation_id'],
      'role': row['role'],
      'help_kind': const {'hint', 'explain', 'grade'}.contains(helpKind)
          ? helpKind
          : null,
      'content': row['content'] ?? '',
      'image_hashes_json': row['image_hashes_json'] ?? '[]',
      'structured_json': row['structured_json'],
      'created_at': row['created_at'],
      'updated_at': row['updated_at'],
      'deleted_at': row['deleted_at'],
    });
  }

  // 7. plan_item 行：只留关联题目、标题、两态状态与开始时间。
  final nextPlanItems = <Map<String, Object?>>[];
  for (final row in rows['plan_item'] ?? const <Map<String, Object?>>[]) {
    final questionId = row['question_id'] as String?;
    nextPlanItems.add({
      'id': row['id'],
      'question_id': questionId != null && questions.containsKey(questionId)
          ? questionId
          : null,
      'title': row['title'] ?? '',
      'status': row['status'] == 'done' ? 'done' : 'todo',
      'start_at': _optUtcIso(row['due_at']),
      'created_at': row['created_at'],
      'updated_at': row['updated_at'],
      'deleted_at': row['deleted_at'],
    });
  }

  // 8. memory 行：来源改写为站内链接，修掉“存消息 ID、按会话 ID 查”的错位。
  final nextMemories = <Map<String, Object?>>[];
  for (final row in rows['memory'] ?? const <Map<String, Object?>>[]) {
    nextMemories.add({
      'id': row['id'],
      'content': row['content'] ?? '',
      'is_pinned': row['is_pinned'] ?? 0,
      'valid_until': row['valid_until'],
      'link': _memoryLink(
        row,
        messages: messages,
        conversations: conversations,
        questions: questions,
        attempts: attempts,
      ),
      'created_at': row['created_at'],
      'updated_at': row['updated_at'],
      'deleted_at': row['deleted_at'],
    });
  }

  return _V37UpgradeBundle(
    syncedRows: {
      'learning_goal': [
        for (final row
            in rows['learning_goal'] ?? const <Map<String, Object?>>[])
          Map<String, Object?>.from(row),
      ],
      'material': [
        for (final row in rows['material'] ?? const <Map<String, Object?>>[])
          Map<String, Object?>.from(row),
      ],
      'material_page': [
        for (final row
            in rows['material_page'] ?? const <Map<String, Object?>>[])
          Map<String, Object?>.from(row)..remove('semantic_blocks_json'),
      ],
      'question': nextQuestions,
      'attempt': nextAttempts,
      'conversation': nextConversations,
      'message': nextMessages,
      'plan_item': nextPlanItems,
      'memory': nextMemories,
    },
  );
}

/// 标签名称写入规范化：去首尾空白、把连续空白折成一个空格。
String _normalizedTagName(String raw) =>
    raw.trim().replaceAll(RegExp(r'\s+'), ' ');

/// 记忆出处合成：优先按消息 ID 解析出会话与消息，其次按会话、题目、作答。
String? _memoryLink(
  Map<String, Object?> row, {
  required Map<String, Map<String, Object?>> messages,
  required Map<String, Map<String, Object?>> conversations,
  required Map<String, Map<String, Object?>> questions,
  required Map<String, Map<String, Object?>> attempts,
}) {
  final sourceId = row['source_id'] as String?;
  if (sourceId == null || sourceId.isEmpty) return null;
  switch (row['source_kind']) {
    case 'conversation':
      final message = messages[sourceId];
      final conversationId = message?['conversation_id'] as String?;
      if (conversationId != null && conversations.containsKey(conversationId)) {
        return ZhixinLink.of(
          ZhixinLinkKind.conversation,
          conversationId,
          messageId: sourceId,
        ).uri;
      }
      if (conversations.containsKey(sourceId)) {
        return ZhixinLink.of(ZhixinLinkKind.conversation, sourceId).uri;
      }
      return null;
    case 'question':
      return questions.containsKey(sourceId)
          ? ZhixinLink.of(ZhixinLinkKind.question, sourceId).uri
          : null;
    case 'attempt':
      return attempts.containsKey(sourceId)
          ? ZhixinLink.of(ZhixinLinkKind.attempt, sourceId).uri
          : null;
    default:
      return null;
  }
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
  required DateTime now,
}) {
  final nowIso = formatDateTime(now);
  final out = <String, List<Map<String, Object?>>>{
    for (final name in _legacySyncedTableNames) name: [],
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

  return _V37UpgradeBundle(syncedRows: out);
}

typedef _Row = Map<String, Object?>;

_V37UpgradeBundle _projectToV43(
  _V37UpgradeBundle bundle,
  List<_Row> meta,
  DateTime now,
) {
  final old = bundle.syncedRows;
  final rows = {
    for (final table in syncedTableNames)
      table: <_Row>[
        for (final row in old[table] ?? const <_Row>[]) {...row},
      ],
  };
  final pageIds = <String, String>{}, pages = <String, String>{};
  for (final page in rows['material_page']!) {
    final pair = "${page['material_id']}|${page['page_no']}";
    final id = materialPageId(
      page['material_id']! as String,
      page['page_no']! as int,
    );
    pageIds[page['id']! as String] = id;
    pages[pair] = id;
    page['id'] = id;
    final image = page.remove('image_hash');
    page['image_hashes_json'] = jsonEncode([
      if (image is String && image.isNotEmpty) image,
    ]);
  }
  final linkIds = <String>{};
  void link(
    _Row row,
    String kind,
    String source,
    String target,
    Object? id, {
    String? sourceId,
  }) {
    if (id is! String || id.isEmpty) return;
    final from = sourceId ?? row['id']! as String;
    final key = uuidV5('link|$kind|$source|$from|$target|$id');
    if (!linkIds.add(key)) return;
    rows['link']!.add({
      'id': key,
      'kind': kind,
      'source_table': source,
      'source_id': from,
      'target_table': target,
      'target_id': id,
      'created_at': row['created_at'],
      'updated_at': row['updated_at'],
    });
  }

  final tags = <String, String>{}, ids = <String>{};
  for (final goal in old['learning_goal'] ?? const <_Row>[]) {
    final tag = {...goal, 'is_pinned': 1};
    tag['name'] = tag.remove('title');
    rows['tag']!.add(tag);
    final id = tag['id']! as String;
    ids.add(id);
    if (tag['deleted_at'] == null) {
      tags.putIfAbsent(
        normalizeKnowledgeTagName(tag['name']! as String),
        () => id,
      );
    }
  }
  int invalid = 0;
  Object? decode(Object? text) {
    if (text is! String || text.isEmpty) return null;
    try {
      return jsonDecode(text);
    } on FormatException {
      invalid++;
      return null;
    }
  }

  for (final table in ['material', 'conversation', 'question']) {
    for (final row in rows[table]!) {
      link(row, 'tag', table, 'tag', row.remove('goal_id'));
      if (table == 'material') {
        if (row['source_kind'] == 'manual') row['source_kind'] = 'note';
        row.remove('total_pages');
        row.remove('parse_status');
        continue;
      }
      final material = row.remove('material_id');
      final no = row.remove('page_no');
      final page = pages['$material|$no'];
      link(
        row,
        'about',
        table,
        page == null ? 'material' : 'material_page',
        page ?? material,
      );
      if (table != 'question') continue;
      row.remove('review_count');
      final names = decode(row.remove('tags'));
      if (names is List) {
        for (final name in names.whereType<String>()) {
          final normal = normalizeKnowledgeTagName(name);
          if (normal.isEmpty) continue;
          final id = tags.putIfAbsent(normal, () {
            var id = uuidV5('tag|$normal');
            if (ids.contains(id)) id = newUuidV7();
            ids.add(id);
            rows['tag']!.add({
              'id': id,
              'name': name.trim(),
              'is_pinned': 0,
              'created_at': row['created_at'],
              'updated_at': row['updated_at'],
            });
            return id;
          });
          link(row, 'tag', table, 'tag', id);
        }
      }
    }
  }
  for (final table in ['question', 'memory']) {
    for (final row in rows[table]!) {
      final raw =
          row.remove(table == 'question' ? 'origin_link' : 'link') as String?;
      if (raw == null || raw.isEmpty) continue;
      final target =
          ZhixinLink.tryParse(
            raw.replaceFirst('zhixin://learning_goal/', 'zhixin://tag/'),
          ) ??
          ZhixinLink.tryParse(raw);
      if (target == null) {
        invalid++;
        continue;
      }
      final kind = target.kind.value;
      link(
        row,
        'origin',
        table,
        target.messageId != null
            ? 'message'
            : kind == 'learning_goal'
            ? 'tag'
            : kind,
        target.messageId ??
            (kind == 'material_page' ? pageIds[target.id] : null) ??
            target.id,
      );
    }
  }
  for (final item in rows['plan_item']!) {
    link(item, 'about', 'plan_item', 'question', item.remove('question_id'));
  }
  for (final row in rows['attempt']!) {
    row.remove('source_message_id');
    row['approach'] = row.remove('solution_note') ?? '';
    row['image_hashes_json'] = '[]';
    final result = row.remove('model_result'),
        basis = row.remove('model_basis');
    if ([result, basis].any((x) => x is String && x.isNotEmpty)) {
      row['grading_json'] = jsonEncode({'result': result, 'basis': basis});
    }
  }
  for (final row in rows['message']!) {
    final raw = row['structured_json'] as String?;
    final data = decode(raw);
    if (data is! Map) continue;
    if (data['note_material_id'] case final String note) {
      link(row, 'origin', 'material', 'message', row['id'], sourceId: note);
    }
    final payload = ChatMessagePayload.decode(raw)?.toJson();
    if (payload != null) {
      for (final key in [
        'question_id',
        'attempt_id',
        'note_material_id',
        'note_receipt_id',
        'next_steps',
      ]) {
        payload.remove(key);
      }
      row['structured_json'] = payload.isEmpty ? null : jsonEncode(payload);
    }
  }
  void cascade(String parent, String child, String column) {
    final deleted = {
      for (final row in rows[parent]!)
        if (row['deleted_at'] != null) row['id']: row['deleted_at'],
    };
    for (final row in rows[child]!) {
      final when = deleted[row[column]];
      if (when != null && row['deleted_at'] == null) {
        row['deleted_at'] = when;
        row['updated_at'] = when;
      }
    }
  }

  cascade('question', 'attempt', 'question_id');
  cascade('attempt', 'conversation', 'attempt_id');
  cascade('conversation', 'message', 'conversation_id');
  cascade('material', 'material_page', 'material_id');
  for (final row in meta) {
    final value = row['value'];
    void setting(String key, Map data) {
      final stamp = row['updated_at'] ?? formatDateTime(now);
      rows['setting']!.add({
        'id': uuidV5('setting|$key'),
        'key': key,
        'value_json': jsonEncode(data),
        'created_at': stamp,
        'updated_at': stamp,
      });
    }

    if (row['key'] == 'persona.items') {
      final items = decode(value);
      if (items is List) {
        for (final item in items.whereType<Map>()) {
          final id = item['id'];
          if (id is String &&
              !isBuiltinPersonaId(id) &&
              RegExp(r'^[a-z0-9_-]{1,115}$').hasMatch(id)) {
            setting('persona.item.$id', item);
          }
        }
      }
    }
    if (row['key'] == 'persona.active' &&
        value is String &&
        value != defaultPersonaId) {
      setting('persona.active', {'id': value.isEmpty ? null : value});
    }
  }
  if (invalid > 0) {
    meta.add({
      'key': 'schema43_projection_invalid',
      'value': '$invalid',
      'updated_at': formatDateTime(now),
    });
  }
  return _V37UpgradeBundle(syncedRows: rows);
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
        key == 'persona.items' ||
        key == 'persona.active' ||
        key.contains('_delete:') ||
        key == 'revision_auto_retention_from' ||
        key == 'auto_retention_from' ||
        key == 'memory_usage_started_at' ||
        key == 'day_cutoff_hour' ||
        key == 'focus_timer_state_json' ||
        key.startsWith('plugin.enabled.') ||
        key == 'sync_last_seq' ||
        key == 'sync_generation' ||
        key == 'sync_last_synced_at' ||
        key == 'sync_baseline_push_started') {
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

  // schema 42 起附件以内容寻址目录为索引，不再写 `asset_object`。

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
  // schema 43 是 1.0.0 冻结前最后一次破坏性结构变更：旧云端可能残留已删表
  // 的行，升级后强制用户确认按当前世代重建云端（ADR-0154 的代价与边界）。
  await insertRow(txn, 'app_meta', {
    'key': 'sync_restore_pending',
    'value': '1',
    'updated_at': stamp,
  }, replace: true);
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
  final leftovers = await db.rawQuery(
    "SELECT name FROM sqlite_master WHERE type = 'table' "
    "AND name IN ('learning_goal','knowledge_tag', 'question_tag', 'study_log', 'asset_object')",
  );
  if (leftovers.isNotEmpty) {
    throw ClientSchemaUpgradeFailed(
      '升级后仍存在 schema 43 已删除的表：${leftovers.first['name']}',
    );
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

Set<String> _collectProjectedAssets(
  Map<String, List<Map<String, Object?>>> rowsByTable,
) {
  // 投影结果尚未建表，直接读目标行的顶层列名。
  return {
    for (final table in syncedTableNames)
      for (final row in rowsByTable[table] ?? const <Map<String, Object?>>[])
        ...AttachmentColumns.values(
          row.keys.where(AttachmentColumns.isReference),
          row,
        ).where(AssetStore.isHash),
  };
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
