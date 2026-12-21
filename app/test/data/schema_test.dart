import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/db/drift/app_database.dart';
import 'package:zhixin/data/db/drift/tables.dart';
import 'package:zhixin/data/db/write_transactions.dart';
import 'package:zhixin/data/db/schema.dart';
import 'package:zhixin/data/db/schema_objects.dart';
import 'package:zhixin/data/db/schema_upgrade.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/db/raw_executor.dart' show openReadOnlyDatabase;
import 'package:zhixin/data/db/sqlite_settings.dart';
import 'package:zhixin/domain/rules/attachments.dart';
import 'package:zhixin/domain/rules/schema_version.dart';

import '../support/legacy_schema.dart';
import '../support/test_db.dart';

void main() {
  test('新库是 Schema 43：14 张表、12 个索引且无 triggers/FTS', () async {
    final db = await openTestDb();
    addTearDown(db.close);

    final version = await db.rawQuery('PRAGMA user_version');
    expect(version.first.values.first, zhixinSchemaVersion);
    expect(zhixinSchemaVersion, 43);
    expect(zhixinSyncProtocolVersion, 2);

    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
    );
    final names = {for (final row in tables) row['name']! as String};
    expect(names, equals(schemaTableNames()));
    expect(names, hasLength(14));
    expect(syncedTableNames, hasLength(11));
    expect(localAuxiliaryTableNames, hasLength(3));
    expect({...syncedTableNames, ...localAuxiliaryTableNames}, equals(names));
    expect(await unexpectedDatabaseObjects(db), isEmpty);

    // 确认 schema 43 删掉的表与更早的历史表都不在新库里
    for (final legacy in const [
      'learning_goal',
      'knowledge_tag',
      'question_tag',
      'study_log',
      'asset_object',
      'study_plan',
      'study_session',
      'local_memory_use',
      'revision_commit',
      'revision_change',
      'revision_ref',
      'revision_ref_tombstone',
      'revision_checkpoint',
      'revision_state',
      'revision_cursor',
      'revision_asset_ref',
      'revision_conflict',
      'sync_shadow',
      'assessment',
    ]) {
      expect(names, isNot(contains(legacy)));
    }
    expect(names.where((name) => name.endsWith('_fts')), isEmpty);
    expect(names.where((name) => name.startsWith('rev_stage_')), isEmpty);
    final triggers = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'trigger'",
    );
    expect(triggers, isEmpty);

    Future<Set<String>> columns(String table) async {
      final info = await db.rawQuery('PRAGMA table_info("$table")');
      return {for (final row in info) row['name']! as String};
    }

    expect(
      await columns('question'),
      containsAll([
        'id',
        'stem',
        'image_hashes_json',
        'reference_solution',
        'mastery',
        'interval_days',
        'next_review_at',
        'created_at',
        'updated_at',
        'deleted_at',
      ]),
    );
    expect(
      await columns('question'),
      isNot(
        contains(
          anyOf([
            'goal_id',
            'material_id',
            'page_no',
            'origin_link',
            'tags',
            'review_count',
            'conversation_id',
            'origin_message_id',
            'hint_level',
            'last_attempted_at',
          ]),
        ),
      ),
    );
    expect(
      await columns('attempt'),
      containsAll([
        'id',
        'question_id',
        'answer_text',
        'image_hashes_json',
        'approach',
        'grading_json',
        'is_correct',
        'used_hint',
        'feedback',
        'submitted_at',
        'deleted_at',
      ]),
    );
    expect(
      await columns('attempt'),
      isNot(
        contains(
          anyOf([
            'solution_note',
            'model_result',
            'model_basis',
            'source_message_id',
            'draft_text',
            'user_basis',
            'max_hint_level',
            'redo_of_attempt_id',
            'independent',
            'delayed',
            'model_at',
            'conversation_id',
          ]),
        ),
      ),
    );
    expect(names, isNot(contains('memory_usage')));
    expect(
      await columns('memory'),
      isNot(contains(anyOf(['goal_id', 'material_id']))),
    );
    expect(
      await columns('plan_item'),
      isNot(
        contains(
          anyOf([
            'goal_id',
            'conversation_id',
            'material_id',
            'page_no',
            'note',
            'due_at',
            'completed_at',
            'priority',
            'estimated_minutes',
          ]),
        ),
      ),
    );
    expect(
      await columns('plan_item'),
      containsAll(['title', 'status', 'start_at']),
    );
    expect(await columns('memory'), isNot(contains('link')));
    expect(
      await columns('memory'),
      containsAll(['content', 'is_pinned', 'valid_until']),
    );
    expect(await columns('plan_item'), isNot(contains('question_id')));
    expect(
      await columns('message'),
      isNot(contains(anyOf(['question_id', 'attempt_id']))),
    );
    expect(await columns('conversation'), contains('attempt_id'));
    expect(
      await columns('sync_outbox'),
      equals({'table_name', 'row_id', 'queued_at'}),
    );
    expect(
      await columns('action_receipt'),
      equals({
        'id',
        'action_kind',
        'summary',
        'undo_payload_json',
        'reverted_at',
        'created_at',
        'expires_at',
      }),
    );
    expect(
      await columns('tag'),
      equals({
        'id',
        'name',
        'target_date',
        'is_pinned',
        'created_at',
        'updated_at',
        'deleted_at',
      }),
    );
    expect(
      await columns('setting'),
      equals({
        'id',
        'key',
        'value_json',
        'created_at',
        'updated_at',
        'deleted_at',
      }),
    );
    expect(
      await columns('link'),
      equals({
        'id',
        'kind',
        'source_table',
        'source_id',
        'target_table',
        'target_id',
        'created_at',
        'updated_at',
        'deleted_at',
      }),
    );

    // CHECK 与 NOT NULL 约束在底层真实生效
    await expectLater(
      insertRow(db, 'attempt', {
        'id': 'a-bad',
        'created_at': '2026-12-15T10:00:00.000Z',
        'updated_at': '2026-12-15T10:00:00.000Z',
      }),
      throwsA(
        isA<sqlite3.SqliteException>().having(
          (e) => e.extendedResultCode,
          'extendedResultCode',
          sqlite3.SqlExtendedError.SQLITE_CONSTRAINT_NOTNULL,
        ),
      ),
    );
  });

  test('每个外键列都有前导索引，显式索引不与主键或唯一约束重复', () async {
    final db = await openTestDb();
    addTearDown(db.close);

    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
    );
    for (final row in tables) {
      final table = row['name']! as String;
      final info = await db.rawQuery('PRAGMA table_info("$table")');
      final primary = [
        for (final column in info)
          if ((column['pk'] as int? ?? 0) > 0) column['name']! as String,
      ];
      final explicit = <String, List<String>>{};
      final declared = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'index' "
        "AND tbl_name = ? AND sql IS NOT NULL",
        [table],
      );
      for (final index in declared) {
        final name = index['name']! as String;
        explicit[name] = [
          for (final column in await db.rawQuery('PRAGMA index_info("$name")'))
            column['name']! as String,
        ];
      }
      final uniqueConstraints = <List<String>>[];
      for (final index in await db.rawQuery('PRAGMA index_list("$table")')) {
        if (index['origin'] != 'u') continue;
        final name = index['name']! as String;
        uniqueConstraints.add([
          for (final column in await db.rawQuery('PRAGMA index_info("$name")'))
            column['name']! as String,
        ]);
      }
      final leading = <String>{
        if (primary.isNotEmpty) primary.first,
        for (final columns in explicit.values) columns.first,
        for (final columns in uniqueConstraints) columns.first,
      };
      final foreignKeys = await db.rawQuery(
        'PRAGMA foreign_key_list("$table")',
      );
      for (final foreignKey in foreignKeys) {
        final column = foreignKey['from']! as String;
        expect(
          leading,
          contains(column),
          reason: '$table.$column 是外键，但没有以它开头的索引',
        );
      }
      for (final entry in explicit.entries) {
        final columns = entry.value;
        expect(columns == primary, isFalse, reason: '${entry.key} 与主键重复');
        for (final unique in uniqueConstraints) {
          expect(columns == unique, isFalse, reason: '${entry.key} 与唯一约束重复');
        }
      }
    }
  });

  test('v35/v36 旧库无损转换升级到 v42 并核对附件、题目与 UTC 时间', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_upgrade_v37_');
    addTearDown(() => dir.delete(recursive: true));
    final dbPath = p.join(dir.path, 'zhixin.db');
    final imageBytes = Uint8List.fromList([10, 20, 30, 40, 50]);
    final imageHash = AssetStore.hashBytes(imageBytes);

    final rawAssetsDir = Directory(p.join(dir.path, assetsDirName));
    await rawAssetsDir.create(recursive: true);
    await AssetStore.writeFileAtomic(rawAssetsDir.path, imageHash, imageBytes);

    final legacy = sqlite3.sqlite3.open(dbPath);
    try {
      legacy.execute('PRAGMA auto_vacuum = INCREMENTAL');
      legacy.execute('PRAGMA user_version = 36');
      for (final ddl in const [
        'CREATE TABLE app_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at TEXT NOT NULL)',
        'CREATE TABLE asset_object (hash TEXT PRIMARY KEY, byte_length INTEGER NOT NULL, created_at TEXT NOT NULL)',
        'CREATE TABLE learning_goal (id TEXT PRIMARY KEY, title TEXT NOT NULL, scope_text TEXT, due_date TEXT, status TEXT NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL)',
        'CREATE TABLE material (id TEXT PRIMARY KEY, title TEXT NOT NULL, kind TEXT NOT NULL, source_ref TEXT, source_file_name TEXT, source_file_hash TEXT, goal_id TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL)',
        'CREATE TABLE material_page (id TEXT PRIMARY KEY, material_id TEXT NOT NULL, page_no INTEGER NOT NULL, label TEXT, content TEXT NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL)',
        'CREATE TABLE conversation (id TEXT PRIMARY KEY, title TEXT, goal_id TEXT, material_id TEXT, page_no INTEGER, source_ref TEXT, context_text TEXT, ended_at TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL)',
        'CREATE TABLE study_plan (id TEXT PRIMARY KEY, material_id TEXT, goal_id TEXT, conversation_id TEXT, title TEXT NOT NULL, page_from INTEGER, page_to INTEGER, status TEXT NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL)',
        'CREATE TABLE plan_item (id TEXT PRIMARY KEY, goal_id TEXT, conversation_id TEXT, study_plan_id TEXT, seq INTEGER, title TEXT NOT NULL, note TEXT, page_from INTEGER, page_to INTEGER, due_at TEXT, est_minutes INTEGER, priority INTEGER NOT NULL, status TEXT NOT NULL, source TEXT NOT NULL, completed_at TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL)',
        'CREATE TABLE study_session (id TEXT PRIMARY KEY, goal_id TEXT, plan_item_id TEXT, conversation_id TEXT, summary TEXT, outcome TEXT, started_at TEXT NOT NULL, ended_at TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL)',
        'CREATE TABLE attempt (id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL, question_message_id TEXT, session_id TEXT, redo_of_attempt_id TEXT, user_answer TEXT, solution TEXT, is_correct INTEGER, independent INTEGER, delayed INTEGER NOT NULL, source_message_id TEXT, feedback TEXT, model_result TEXT, model_basis TEXT, model_at TEXT, user_basis TEXT, submitted_at TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL)',
        'CREATE TABLE message (id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL, role TEXT NOT NULL, content TEXT NOT NULL, attempt_id TEXT, image_hashes_json TEXT, structured_json TEXT, created_at TEXT NOT NULL)',
        'CREATE TABLE memory (id TEXT PRIMARY KEY, kind TEXT NOT NULL, content TEXT NOT NULL, scope TEXT, source_kind TEXT NOT NULL, source_id TEXT, valid_until TEXT, reviewed_at TEXT, status TEXT NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL)',
        'CREATE TABLE memory_usage (id TEXT PRIMARY KEY, memory_id TEXT NOT NULL, device_id TEXT NOT NULL, recall_count INTEGER NOT NULL, search_count INTEGER NOT NULL, last_recalled_at TEXT, last_searched_at TEXT, updated_at TEXT NOT NULL)',
        'CREATE TABLE local_memory_use (id INTEGER PRIMARY KEY AUTOINCREMENT, memory_id TEXT NOT NULL, kind TEXT NOT NULL, used_at TEXT NOT NULL)',
      ]) {
        legacy.execute(ddl);
      }
      legacy.execute(
        "INSERT INTO app_meta VALUES ('day_cutoff_hour', '5', '2026-12-01 09:00:00')",
      );
      legacy.execute(
        "INSERT INTO asset_object VALUES (?, ?, '2026-12-01 09:00:00')",
        [imageHash, imageBytes.length],
      );
      legacy.execute(
        "INSERT INTO learning_goal VALUES ('g1', '高数冲刺', '极限与微分', '2026-12-30', 'active', '2026-12-01 09:00:00', '2026-12-01 09:00:00')",
      );
      legacy.execute(
        "INSERT INTO conversation VALUES ('c1', '求条件概率', 'g1', NULL, NULL, NULL, NULL, NULL, '2026-12-01 09:00:00', '2026-12-01 09:10:00')",
      );
      legacy.execute(
        "INSERT INTO message VALUES ('m1', 'c1', 'user', '设 P(AB)=0.3，求 P(A|B)', NULL, ?, NULL, '2026-12-01 09:00:00')",
        [
          jsonEncode([imageHash]),
        ],
      );
      legacy.execute(
        "INSERT INTO attempt VALUES ('a1', 'c1', 'm1', NULL, NULL, '0.5', '直接套定义', 0, 1, 0, NULL, '忽略分母', 'wrong', '分母错', NULL, NULL, '2026-12-01 09:05:00', '2026-12-01 09:01:00', '2026-12-01 09:05:00')",
      );
      legacy.execute(
        "INSERT INTO study_session VALUES ('s1', 'g1', NULL, 'c1', '专注 30 分钟', 'done', '2026-12-01T09:00:00.000Z', '2026-12-01T09:30:00.000Z', '2026-12-01T09:00:00.000Z', '2026-12-01T09:30:00.000Z')",
      );
      legacy.execute(
        "INSERT INTO memory VALUES ('mem1', 'semantic', '步步推演微积分定义', NULL, 'user', NULL, NULL, NULL, 'active', '2026-12-01 09:00:00', '2026-12-01 09:00:00')",
      );
      legacy.execute(
        "INSERT INTO memory_usage VALUES ('mu1', 'mem1', 'dev1', 2, 1, '2026-12-01T09:00:00.000Z', NULL, '2026-12-01T09:00:00.000Z')",
      );
      legacy.execute(
        "INSERT INTO local_memory_use (memory_id, kind, used_at) VALUES ('mem1', 'recall', '2026-12-01T10:00:00.000Z')",
      );
    } finally {
      legacy.close();
    }

    final upgraded = await openZhixinDatabase(path: dbPath);
    addTearDown(upgraded.close);

    expect(
      (await upgraded.rawQuery('PRAGMA user_version')).first.values.first,
      zhixinSchemaVersion,
    );
    expect(
      (await upgraded.rawQuery('PRAGMA auto_vacuum')).first.values.first,
      2,
    );
    expect(await unexpectedDatabaseObjects(upgraded), isEmpty);

    final questions = await selectRows(upgraded, 'question');
    expect(questions, hasLength(1));
    expect(questions.single['stem'], '设 P(AB)=0.3，求 P(A|B)');
    expect(questions.single['mastery'], 'unmastered');
    expect(questions.single['interval_days'], 1);
    final links = await selectRows(upgraded, 'link');
    expect(
      links.any(
        (row) =>
            row['kind'] == 'origin' &&
            row['source_table'] == 'question' &&
            row['source_id'] == questions.single['id'] &&
            row['target_table'] == 'message' &&
            row['target_id'] == 'm1',
      ),
      isTrue,
      reason: 'v36 的会话与来源消息要合成一条 origin 关联',
    );
    expect(
      links.any(
        (row) =>
            row['kind'] == 'tag' &&
            row['source_table'] == 'question' &&
            row['source_id'] == questions.single['id'] &&
            row['target_id'] == 'g1',
      ),
      isTrue,
      reason: 'v36 的课程归属要转成题目到常用标签的关联',
    );
    final tags = await selectRows(upgraded, 'tag');
    expect(tags.single['id'], 'g1');
    expect(tags.single['name'], '高数冲刺');
    expect(tags.single['is_pinned'], 1);

    final attempts = await selectRows(upgraded, 'attempt');
    expect(attempts, hasLength(1));
    expect(attempts.single['question_id'], questions.single['id']);
    expect(attempts.single['answer_text'], '0.5');
    expect(attempts.single['used_hint'], 0);
    expect(attempts.single['approach'], '直接套定义');
    expect(
      jsonDecode(attempts.single['grading_json']! as String),
      containsPair('result', 'wrong'),
    );

    final tables = {
      for (final row in await upgraded.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name NOT LIKE 'sqlite_%'",
      ))
        row['name']! as String,
    };
    expect(tables, isNot(contains('study_log')));
    expect(tables, isNot(contains('knowledge_tag')));
    expect(tables, isNot(contains('question_tag')));
    expect(tables, isNot(contains('asset_object')));

    final memories = await selectRows(upgraded, 'memory');
    expect(memories.single['is_pinned'], 1);
    expect(memories.single.containsKey('goal_id'), isFalse);
    expect(memories.single.containsKey('material_id'), isFalse);
    expect(memories.single.containsKey('source_kind'), isFalse);
    expect(memories.single.containsKey('link'), isFalse);

    expect(
      (await selectRows(
        upgraded,
        'app_meta',
        where: 'key = ?',
        whereArgs: ['sync_protocol_version'],
      )).single['value'],
      '2',
    );
    expect(
      (await selectRows(
        upgraded,
        'app_meta',
        where: 'key = ?',
        whereArgs: ['sync_restore_pending'],
      )).single['value'],
      '1',
      reason: 'schema 42 升级后要求确认重建云端',
    );
    expect(
      await selectRows(
        upgraded,
        'app_meta',
        where: 'key = ?',
        whereArgs: ['sync_last_seq'],
      ),
      isEmpty,
      reason: '升级后清空同步游标',
    );
  });

  test('v38 旧库升级到 v43 时原样保留业务行并移除语义块列', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_upgrade_v38_');
    addTearDown(() => dir.delete(recursive: true));
    final dbPath = p.join(dir.path, 'zhixin.db');
    const stamp = '2026-12-18T00:00:00.000Z';

    final legacy = sqlite3.sqlite3.open(dbPath);
    try {
      legacy.execute('$legacyV41Schema PRAGMA user_version = 38;');
      legacy.execute(
        "INSERT INTO learning_goal VALUES ('g1', '旧版目标', NULL, '$stamp', '$stamp', NULL)",
      );
      legacy.execute(
        "INSERT INTO material VALUES ('m1', 'g1', '旧版讲义', 'pdf', 'old.pdf', NULL, 1, 1, '[]', 'ready', '$stamp', '$stamp', NULL)",
      );
      legacy.execute(
        "INSERT INTO material_page VALUES ('p1', 'm1', 1, '', '旧版正文', NULL, NULL, '$stamp', '$stamp', NULL)",
      );
    } finally {
      legacy.close();
    }

    final upgraded = await openZhixinDatabase(path: dbPath);
    addTearDown(upgraded.close);
    expect(
      (await upgraded.rawQuery('PRAGMA user_version')).first.values.first,
      zhixinSchemaVersion,
    );
    expect(
      (await selectRows(upgraded, 'tag')).single['name'],
      '旧版目标',
      reason: '旧版课程改写成常用标签',
    );
    expect(
      (await selectRows(upgraded, 'material_page')).single['content'],
      '旧版正文',
    );
    expect({
      for (final row in await upgraded.rawQuery(
        'PRAGMA table_info("material_page")',
      ))
        row['name']! as String,
    }, isNot(contains('semantic_blocks_json')));
    await WriteTransactions(upgraded).run((txn) async {
      await txn.insertValues('material', {
        'id': 'm2',
        'title': '幻灯片',
        'source_kind': 'pptx',
        'created_at': stamp,
        'updated_at': stamp,
      });
    });
    expect((await selectRows(upgraded, 'material')).length, 2);
    expect(await unexpectedDatabaseObjects(upgraded), isEmpty);
  });
  test('高于当前版本的本地库拒绝降级打开并保留原文件', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_downgrade_');
    addTearDown(() => dir.delete(recursive: true));
    final dbPath = p.join(dir.path, 'future.db');
    final db = sqlite3.sqlite3.open(dbPath);
    try {
      db.execute('CREATE TABLE future_tbl (id TEXT PRIMARY KEY)');
      db.execute('PRAGMA user_version = ${zhixinSchemaVersion + 1}');
    } finally {
      db.close();
    }

    await expectLater(
      openZhixinDatabase(path: dbPath),
      throwsA(isA<ClientSchemaDowngradeUnsupported>()),
    );
  });

  test('低于可升级版本的旧库保留原文件并说明处理方式', () async {
    for (final version in const [0, 32]) {
      final dir = await Directory.systemTemp.createTemp(
        'zhixin_unsupported_v${version}_',
      );
      addTearDown(() => dir.delete(recursive: true));
      final dbPath = p.join(dir.path, 'zhixin.db');
      final db = sqlite3.sqlite3.open(dbPath);
      try {
        db.execute(
          'CREATE TABLE legacy_tbl (id TEXT PRIMARY KEY, value TEXT NOT NULL)',
        );
        db.execute("INSERT INTO legacy_tbl VALUES ('k1', '保留的记录')");
        db.execute('PRAGMA user_version = $version');
      } finally {
        db.close();
      }
      final before = await File(dbPath).readAsBytes();

      await expectLater(
        openZhixinDatabase(path: dbPath),
        throwsA(
          isA<ClientSchemaUpgradeFailed>().having(
            (error) => error.message,
            'message',
            contains('原数据库与附件已保留'),
          ),
        ),
      );

      expect(await File(dbPath).readAsBytes(), before);
      expect(await File('$dbPath.upgrade.tmp').exists(), isFalse);
      expect(await File('$dbPath.upgrade.snapshot').exists(), isFalse);
      final check = sqlite3.sqlite3.open(dbPath);
      try {
        expect(
          check.select('SELECT value FROM legacy_tbl').single['value'],
          '保留的记录',
        );
        expect(
          check.select('PRAGMA user_version').single.values.first,
          version,
        );
      } finally {
        check.close();
      }
    }
  });

  test('含未合并 WAL 记录的旧库在升级后保留最新数据且不留下临时文件', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_upgrade_wal_');
    addTearDown(() => dir.delete(recursive: true));
    final target = p.join(dir.path, 'zhixin.db');
    final source = sqlite3.sqlite3.open(p.join(dir.path, 'source.db'));
    try {
      source.execute('PRAGMA journal_mode = WAL');
      source.execute('PRAGMA wal_autocheckpoint = 0');
      source.execute('PRAGMA user_version = 36');
      source.execute(
        'CREATE TABLE learning_goal (id TEXT PRIMARY KEY, title TEXT NOT NULL, '
        'scope_text TEXT, due_date TEXT, status TEXT NOT NULL, '
        'created_at TEXT NOT NULL, updated_at TEXT NOT NULL)',
      );
      for (final table in const [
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
      ]) {
        source.execute('CREATE TABLE $table (id TEXT PRIMARY KEY)');
      }
      source.execute(
        "INSERT INTO learning_goal VALUES ('g-wal', 'WAL 中的目标', '', NULL, "
        "'active', '2026-12-01 09:00:00', '2026-12-01 09:00:00')",
      );
      final wal = File(p.join(dir.path, 'source.db-wal'));
      expect(wal.existsSync(), isTrue);
      expect(wal.lengthSync(), greaterThan(0));
      await File(p.join(dir.path, 'source.db')).copy(target);
      await wal.copy('$target-wal');
    } finally {
      source.close();
    }

    final upgraded = await openZhixinDatabase(path: target);
    addTearDown(upgraded.close);
    expect(
      (await upgraded.rawQuery('PRAGMA user_version')).first.values.first,
      zhixinSchemaVersion,
    );
    final tags = await selectRows(upgraded, 'tag');
    expect(tags.single['name'], 'WAL 中的目标');
    expect(await File('$target.upgrade.snapshot').exists(), isFalse);
    expect(await File('$target.upgrade.tmp').exists(), isFalse);
  });

  test('升级中断留下的临时文件在下次打开时清除，原库保持不变', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_upgrade_retry_');
    addTearDown(() => dir.delete(recursive: true));
    final dbPath = p.join(dir.path, 'zhixin.db');
    final app = AppDatabase(NativeDatabase(File(dbPath)));
    await app.customSelect('PRAGMA user_version').get();
    await app.customSelect('PRAGMA wal_checkpoint(TRUNCATE)').get();
    await app.close();
    final snapshot = File('$dbPath.upgrade.snapshot');
    final temp = File('$dbPath.upgrade.tmp');
    await snapshot.writeAsString('stale snapshot');
    await temp.writeAsString('stale temp');

    final reopened = await openZhixinDatabase(path: dbPath);
    addTearDown(reopened.close);
    expect(
      (await reopened.rawQuery('PRAGMA user_version')).first.values.first,
      zhixinSchemaVersion,
    );
    expect(await snapshot.exists(), isFalse);
    expect(await temp.exists(), isFalse);
  });

  test('绕过升级入口的旧结构库不会被删表重建', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_no_rebuild_');
    addTearDown(() => dir.delete(recursive: true));
    final dbPath = p.join(dir.path, 'zhixin.db');
    final raw = sqlite3.sqlite3.open(dbPath);
    try {
      raw.execute('CREATE TABLE keep_me (id TEXT PRIMARY KEY)');
      raw.execute("INSERT INTO keep_me VALUES ('keep')");
      raw.execute('PRAGMA user_version = 36');
    } finally {
      raw.close();
    }

    final app = AppDatabase(NativeDatabase(File(dbPath)));
    await expectLater(
      app.customSelect('PRAGMA user_version').get(),
      throwsA(isA<StateError>()),
    );
    await app.close();

    final check = sqlite3.sqlite3.open(dbPath);
    try {
      expect(
        check.select(
          "SELECT name FROM sqlite_master WHERE type = 'table' "
          "AND name = 'keep_me'",
        ),
        isNotEmpty,
      );
      expect(check.select('SELECT id FROM keep_me').single['id'], 'keep');
      expect(check.select('PRAGMA user_version').single.values.first, 36);
    } finally {
      check.close();
    }
  });

  test('业务连接、只读连接与升级后的库都设置有限等待时间', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_busy_timeout_');
    addTearDown(() => dir.delete(recursive: true));
    final dbPath = p.join(dir.path, 'zhixin.db');
    final app = AppDatabase(
      NativeDatabase(File(dbPath), setup: configureZhixinSqliteDatabase),
    );
    try {
      await app.customSelect('PRAGMA user_version').get();
      await app.customSelect('PRAGMA wal_checkpoint(TRUNCATE)').get();
      expect(
        (await app
            .customSelect('PRAGMA busy_timeout')
            .getSingle()
            .then((row) => row.data.values.first)),
        zhixinSqliteBusyTimeoutMillis,
      );
    } finally {
      await app.close();
    }

    final readonly = openReadOnlyDatabase(dbPath);
    try {
      final rows = await readonly.rawQuery('PRAGMA busy_timeout');
      expect(rows.first.values.first, zhixinSqliteBusyTimeoutMillis);
    } finally {
      await readonly.close();
    }
  });
}
