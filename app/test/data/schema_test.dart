import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite3;
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/db/drift/app_database.dart';
import 'package:zhixin/data/db/drift/tables.dart';
import 'package:zhixin/data/db/schema.dart';
import 'package:zhixin/data/db/schema_objects.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/db/raw_executor.dart' show openReadOnlyDatabase;
import 'package:zhixin/data/db/sqlite_settings.dart';
import 'package:zhixin/domain/rules/schema_version.dart';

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

  test('拒绝其他版本和未标版本的非空库，保留原始数据', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_schema_reject_');
    addTearDown(() => dir.delete(recursive: true));
    for (final version in [
      0,
      zhixinSchemaVersion - 1,
      zhixinSchemaVersion + 1,
    ]) {
      final path = p.join(dir.path, '$version.db');
      final original = sqlite3.sqlite3.open(path);
      try {
        original.execute('CREATE TABLE keep_me (id TEXT PRIMARY KEY)');
        original.execute("INSERT INTO keep_me VALUES ('keep')");
        original.userVersion = version;
      } finally {
        original.close();
      }
      await expectLater(openZhixinDatabase(path: path), throwsStateError);
      await expectLater(
        openZhixinDatabaseInCurrentIsolate(path: path),
        throwsStateError,
      );
      final check = sqlite3.sqlite3.open(path, mode: sqlite3.OpenMode.readOnly);
      try {
        expect(check.userVersion, version);
        expect(check.select('SELECT id FROM keep_me').single['id'], 'keep');
        expect(
          check
              .select("SELECT name FROM sqlite_master WHERE type = 'table'")
              .single['name'],
          'keep_me',
        );
      } finally {
        check.close();
      }
    }
  });

  test('当前结构版本的本机库也必须有匹配的版本记录', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_meta_reject_');
    addTearDown(() => dir.delete(recursive: true));
    final path = p.join(dir.path, 'zhixin.db');
    final db = await openZhixinDatabase(path: path);
    await db.execute("DELETE FROM app_meta WHERE key = 'schema_version'");
    await db.close();
    await expectLater(openZhixinDatabase(path: path), throwsStateError);
    final check = openReadOnlyDatabase(path);
    addTearDown(check.close);
    expect(
      await check.rawQuery(
        "SELECT value FROM app_meta WHERE key = 'schema_version'",
      ),
      isEmpty,
    );
  });

  test('业务连接与只读连接都设置有限等待时间', () async {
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
