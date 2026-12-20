import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:zhixin/data/db/schema_upgrade.dart';
import 'package:zhixin/domain/rules/schema_version.dart';

/// schema 41 旧库的建表语句：12 张同步表 + 4 张本机辅助表（asset_object 在 42 删除）。
const String _v41Schema = '''
CREATE TABLE "learning_goal" (
  "id" TEXT NOT NULL PRIMARY KEY,
  "title" TEXT NOT NULL,
  "target_date" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL
);
CREATE TABLE "material" (
  "id" TEXT NOT NULL PRIMARY KEY,
  "goal_id" TEXT NULL REFERENCES learning_goal (id) ON DELETE SET NULL,
  "title" TEXT NOT NULL,
  "source_kind" TEXT NOT NULL,
  "source_file_name" TEXT NULL,
  "source_file_hash" TEXT NULL,
  "last_read_page" INTEGER NOT NULL DEFAULT 1,
  "total_pages" INTEGER NOT NULL DEFAULT 0,
  "outline_json" TEXT NULL,
  "parse_status" TEXT NOT NULL DEFAULT 'ready',
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL
);
CREATE TABLE "material_page" (
  "id" TEXT NOT NULL PRIMARY KEY,
  "material_id" TEXT NOT NULL REFERENCES material (id) ON DELETE CASCADE,
  "page_no" INTEGER NOT NULL,
  "label" TEXT NOT NULL DEFAULT '',
  "content" TEXT NOT NULL DEFAULT '',
  "semantic_blocks_json" TEXT NULL,
  "image_hash" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL,
  UNIQUE ("material_id", "page_no")
);
CREATE TABLE "knowledge_tag" (
  "id" TEXT NOT NULL PRIMARY KEY,
  "name" TEXT NOT NULL,
  "normalized_name" TEXT NOT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL
);
CREATE TABLE "conversation" (
  "id" TEXT NOT NULL PRIMARY KEY,
  "goal_id" TEXT NULL REFERENCES learning_goal (id) ON DELETE SET NULL,
  "material_id" TEXT NULL REFERENCES material (id) ON DELETE SET NULL,
  "title" TEXT NOT NULL DEFAULT '',
  "ended_at" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL
);
CREATE TABLE "question" (
  "id" TEXT NOT NULL PRIMARY KEY,
  "goal_id" TEXT NULL REFERENCES learning_goal (id) ON DELETE SET NULL,
  "conversation_id" TEXT NULL REFERENCES conversation (id) ON DELETE SET NULL,
  "origin_message_id" TEXT NULL,
  "material_id" TEXT NULL REFERENCES material (id) ON DELETE SET NULL,
  "page_no" INTEGER NULL,
  "stem" TEXT NOT NULL DEFAULT '',
  "image_hashes_json" TEXT NOT NULL DEFAULT '[]',
  "reference_solution" TEXT NOT NULL DEFAULT '',
  "mastery" TEXT NOT NULL DEFAULT 'unmastered',
  "hint_level" INTEGER NOT NULL DEFAULT 0,
  "interval_days" INTEGER NOT NULL DEFAULT 0,
  "review_count" INTEGER NOT NULL DEFAULT 0,
  "next_review_at" TEXT NULL,
  "last_attempted_at" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL
);
CREATE TABLE "question_tag" (
  "id" TEXT NOT NULL PRIMARY KEY,
  "question_id" TEXT NOT NULL REFERENCES question (id) ON DELETE CASCADE,
  "tag_id" TEXT NOT NULL REFERENCES knowledge_tag (id) ON DELETE CASCADE,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL,
  UNIQUE ("question_id", "tag_id")
);
CREATE TABLE "attempt" (
  "id" TEXT NOT NULL PRIMARY KEY,
  "question_id" TEXT NOT NULL REFERENCES question (id) ON DELETE CASCADE,
  "source_message_id" TEXT NULL,
  "answer_text" TEXT NOT NULL DEFAULT '',
  "solution_note" TEXT NOT NULL DEFAULT '',
  "is_correct" INTEGER NULL,
  "max_hint_level" INTEGER NOT NULL DEFAULT 0,
  "feedback" TEXT NOT NULL DEFAULT '',
  "model_result" TEXT NULL,
  "model_basis" TEXT NULL,
  "redo_of_attempt_id" TEXT NULL,
  "submitted_at" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL
);
CREATE TABLE "message" (
  "id" TEXT NOT NULL PRIMARY KEY,
  "conversation_id" TEXT NOT NULL REFERENCES conversation (id) ON DELETE CASCADE,
  "question_id" TEXT NULL REFERENCES question (id) ON DELETE SET NULL,
  "attempt_id" TEXT NULL REFERENCES attempt (id) ON DELETE SET NULL,
  "role" TEXT NOT NULL,
  "help_kind" TEXT NULL,
  "content" TEXT NOT NULL DEFAULT '',
  "image_hashes_json" TEXT NOT NULL DEFAULT '[]',
  "structured_json" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL
);
CREATE TABLE "plan_item" (
  "id" TEXT NOT NULL PRIMARY KEY,
  "goal_id" TEXT NULL REFERENCES learning_goal (id) ON DELETE SET NULL,
  "conversation_id" TEXT NULL REFERENCES conversation (id) ON DELETE SET NULL,
  "question_id" TEXT NULL REFERENCES question (id) ON DELETE SET NULL,
  "material_id" TEXT NULL REFERENCES material (id) ON DELETE SET NULL,
  "page_no" INTEGER NULL,
  "title" TEXT NOT NULL,
  "note" TEXT NOT NULL DEFAULT '',
  "status" TEXT NOT NULL DEFAULT 'todo',
  "due_at" TEXT NULL,
  "completed_at" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL
);
CREATE TABLE "study_log" (
  "id" TEXT NOT NULL PRIMARY KEY,
  "goal_id" TEXT NULL REFERENCES learning_goal (id) ON DELETE SET NULL,
  "material_id" TEXT NULL REFERENCES material (id) ON DELETE SET NULL,
  "conversation_id" TEXT NULL REFERENCES conversation (id) ON DELETE SET NULL,
  "question_id" TEXT NULL REFERENCES question (id) ON DELETE SET NULL,
  "mode" TEXT NOT NULL,
  "started_at" TEXT NOT NULL,
  "ended_at" TEXT NOT NULL,
  "duration_seconds" INTEGER NOT NULL,
  "note" TEXT NOT NULL DEFAULT '',
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL
);
CREATE TABLE "memory" (
  "id" TEXT NOT NULL PRIMARY KEY,
  "content" TEXT NOT NULL,
  "is_pinned" INTEGER NOT NULL DEFAULT 0,
  "valid_until" TEXT NULL,
  "source_kind" TEXT NOT NULL DEFAULT 'user',
  "source_id" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL
);
CREATE TABLE "app_meta" (
  "key" TEXT NOT NULL PRIMARY KEY,
  "value" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL
);
CREATE TABLE "asset_object" (
  "hash" TEXT NOT NULL PRIMARY KEY,
  "byte_length" INTEGER NOT NULL,
  "mime_type" TEXT NOT NULL DEFAULT 'application/octet-stream',
  "created_at" TEXT NOT NULL
);
CREATE TABLE "sync_outbox" (
  "table_name" TEXT NOT NULL,
  "row_id" TEXT NOT NULL,
  "queued_at" TEXT NOT NULL,
  PRIMARY KEY ("table_name", "row_id")
);
CREATE TABLE "action_receipt" (
  "id" TEXT NOT NULL PRIMARY KEY,
  "action_kind" TEXT NOT NULL,
  "summary" TEXT NOT NULL,
  "undo_payload_json" TEXT NOT NULL,
  "conversation_id" TEXT NULL,
  "reverted_at" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "expires_at" TEXT NOT NULL
);
''';

/// schema 33–36 的旧业务表；只建投影会读到的列，空表也算存在。
const String _v33Schema = '''
CREATE TABLE "learning_goal" (id TEXT PRIMARY KEY, title TEXT NOT NULL, scope_text TEXT, due_date TEXT, status TEXT NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
CREATE TABLE "material" (id TEXT PRIMARY KEY, title TEXT NOT NULL, kind TEXT NOT NULL, source_ref TEXT, source_file_name TEXT, source_file_hash TEXT, goal_id TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
CREATE TABLE "material_page" (id TEXT PRIMARY KEY, material_id TEXT NOT NULL, page_no INTEGER NOT NULL, label TEXT, content TEXT NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
CREATE TABLE "conversation" (id TEXT PRIMARY KEY, title TEXT, goal_id TEXT, material_id TEXT, page_no INTEGER, source_ref TEXT, context_text TEXT, ended_at TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
CREATE TABLE "study_plan" (id TEXT PRIMARY KEY, material_id TEXT);
CREATE TABLE "plan_item" (id TEXT PRIMARY KEY, goal_id TEXT, conversation_id TEXT, study_plan_id TEXT, seq INTEGER, title TEXT NOT NULL, note TEXT, page_from INTEGER, page_to INTEGER, due_at TEXT, est_minutes INTEGER, priority INTEGER NOT NULL, status TEXT NOT NULL, source TEXT NOT NULL, completed_at TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
CREATE TABLE "study_session" (id TEXT PRIMARY KEY, goal_id TEXT, plan_item_id TEXT, conversation_id TEXT, summary TEXT, outcome TEXT, started_at TEXT NOT NULL, ended_at TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
CREATE TABLE "attempt" (id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL, question_message_id TEXT, session_id TEXT, redo_of_attempt_id TEXT, user_answer TEXT, solution TEXT, is_correct INTEGER, independent INTEGER, delayed INTEGER NOT NULL, source_message_id TEXT, feedback TEXT, model_result TEXT, model_basis TEXT, model_at TEXT, user_basis TEXT, submitted_at TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
CREATE TABLE "message" (id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL, role TEXT NOT NULL, content TEXT NOT NULL, attempt_id TEXT, image_hashes_json TEXT, structured_json TEXT, created_at TEXT NOT NULL);
CREATE TABLE "memory" (id TEXT PRIMARY KEY, kind TEXT NOT NULL, content TEXT NOT NULL, scope TEXT, source_kind TEXT NOT NULL, source_id TEXT, valid_until TEXT, reviewed_at TEXT, status TEXT NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
CREATE TABLE "memory_usage" (id TEXT PRIMARY KEY);
CREATE TABLE "app_meta" (key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at TEXT NOT NULL);
CREATE TABLE "sync_outbox" (table_name TEXT NOT NULL, row_id TEXT NOT NULL, queued_at TEXT NOT NULL, PRIMARY KEY (table_name, row_id));
CREATE TABLE "action_receipt" (id TEXT PRIMARY KEY, action_kind TEXT NOT NULL, summary TEXT NOT NULL, undo_payload_json TEXT NOT NULL, conversation_id TEXT, reverted_at TEXT, created_at TEXT NOT NULL, expires_at TEXT NOT NULL);
''';

void main() {
  test('schema 41 无损升级至 42：标签、来源链接、求助线程与出处逐项搬运', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_v42_upgrade_');
    addTearDown(() => dir.delete(recursive: true));
    final dbPath = p.join(dir.path, 'zhixin.db');
    const t1 = '2026-12-19T10:00:00.000Z';
    const t2 = '2026-12-19T11:00:00.000Z';
    const t3 = '2026-12-19T12:00:00.000Z';

    final legacy = sqlite.sqlite3.open(dbPath);
    try {
      legacy.execute('PRAGMA foreign_keys = ON;');
      legacy.execute('$_v41Schema PRAGMA user_version = 41;');
      legacy.execute(
        "INSERT INTO learning_goal VALUES ('g1', '高数', NULL, '$t1', '$t1', NULL)",
      );
      legacy.execute(
        "INSERT INTO material VALUES ('m1', 'g1', '讲义', 'pdf', NULL, NULL, 1, 1, NULL, 'ready', '$t1', '$t1', NULL)",
      );
      legacy.execute(
        "INSERT INTO material_page VALUES ('p1', 'm1', 1, '', '第一页正文', '[{\"kind\":\"body\",\"text\":\"第一页正文\"}]', NULL, '$t1', '$t1', NULL)",
      );
      // c1 是自由讨论：有用户消息，题目来源指向它。
      legacy.execute(
        "INSERT INTO conversation VALUES ('c1', 'g1', 'm1', '求极限', NULL, '$t1', '$t1', NULL)",
      );
      // c2 是 a1 的求助线程：没有用户消息，只有一条带 attempt_id 的助手消息。
      legacy.execute(
        "INSERT INTO conversation VALUES ('c2', 'g1', NULL, '', NULL, '$t1', '$t1', NULL)",
      );
      legacy.execute(
        "INSERT INTO question VALUES ('q1', 'g1', 'c1', 'msg1', 'm1', 1, '求极限', '[]', '', 'unmastered', 3, 2, 4, '$t3', '$t3', '$t1', '$t2', NULL)",
      );
      // q2 是从求助线程里提出的题：求助线程不是来源讨论，origin_link 应为空。
      legacy.execute(
        "INSERT INTO question VALUES ('q2', 'g1', 'c2', 'msg2', NULL, NULL, '求助题', '[]', '', 'basic', 0, 3, 1, NULL, NULL, '$t1', '$t2', NULL)",
      );
      legacy.execute(
        "INSERT INTO attempt VALUES ('a1', 'q1', NULL, '答案一', '', NULL, 3, '', NULL, NULL, NULL, NULL, '$t1', '$t2', NULL)",
      );
      legacy.execute(
        "INSERT INTO attempt VALUES ('a2', 'q1', NULL, '答案二', '', 1, 0, '', 'correct', '步骤完整', 'a1', '$t2', '$t2', '$t3', NULL)",
      );
      legacy.execute(
        "INSERT INTO message VALUES ('msg1', 'c1', 'q1', NULL, 'user', NULL, '求极限', '[]', NULL, '$t1', '$t1', NULL)",
      );
      legacy.execute(
        "INSERT INTO message VALUES ('msg2', 'c2', 'q2', 'a1', 'assistant', 'hint', '先看定义', '[]', NULL, '$t2', '$t2', NULL)",
      );
      legacy.execute(
        "INSERT INTO message VALUES ('msg3', 'c1', 'q1', 'a1', 'assistant', 'check', '检查这一步', '[]', NULL, '$t2', '$t2', NULL)",
      );
      // 标签：两个名称、去重后按关联创建顺序排列。
      legacy.execute(
        "INSERT INTO knowledge_tag VALUES ('kt1', '极限', '极限', '$t1', '$t1', NULL)",
      );
      legacy.execute(
        "INSERT INTO knowledge_tag VALUES ('kt2', ' 极限 ', '极限', '$t1', '$t1', NULL)",
      );
      legacy.execute(
        "INSERT INTO knowledge_tag VALUES ('kt3', '导数', '导数', '$t2', '$t2', NULL)",
      );
      legacy.execute(
        "INSERT INTO question_tag VALUES ('qt1', 'q1', 'kt1', '$t1', '$t1', NULL)",
      );
      legacy.execute(
        "INSERT INTO question_tag VALUES ('qt2', 'q1', 'kt3', '$t2', '$t2', NULL)",
      );
      legacy.execute(
        "INSERT INTO question_tag VALUES ('qt3', 'q1', 'kt2', '$t3', '$t3', NULL)",
      );
      legacy.execute(
        "INSERT INTO plan_item VALUES ('pi1', 'g1', 'c1', 'q1', 'm1', 1, '复习极限', '备注', 'doing', '$t3', NULL, '$t1', '$t2', NULL)",
      );
      legacy.execute(
        "INSERT INTO plan_item VALUES ('pi2', NULL, NULL, NULL, NULL, NULL, '完成项', '', 'done', NULL, '$t3', '$t1', '$t3', NULL)",
      );
      legacy.execute(
        "INSERT INTO study_log VALUES ('sl1', 'g1', 'm1', 'c1', 'q1', 'focus', '$t1', '$t2', 1800, '', '$t1', '$t2', NULL)",
      );
      // 记忆出处：消息 ID、会话 ID、题目、用户手动各一条。
      legacy.execute(
        "INSERT INTO memory VALUES ('mem1', '先看定义', 1, NULL, 'conversation', 'msg2', '$t1', '$t2', NULL)",
      );
      legacy.execute(
        "INSERT INTO memory VALUES ('mem2', '讨论里的偏好', 0, NULL, 'conversation', 'c1', '$t1', '$t2', NULL)",
      );
      legacy.execute(
        "INSERT INTO memory VALUES ('mem3', '这道题要细心', 0, NULL, 'question', 'q1', '$t1', '$t2', NULL)",
      );
      legacy.execute(
        "INSERT INTO memory VALUES ('mem4', '手写偏好', 0, NULL, 'user', NULL, '$t1', '$t2', NULL)",
      );
      legacy.execute(
        "INSERT INTO app_meta VALUES ('schema_version', '41', '$t1')",
      );
      legacy.execute(
        "INSERT INTO app_meta VALUES ('sync_last_seq', '10', '$t1')",
      );
      legacy.execute(
        "INSERT INTO app_meta VALUES ('sync_generation', '2', '$t1')",
      );
      legacy.execute(
        "INSERT INTO app_meta VALUES ('sync_baseline_push_started', '1', '$t1')",
      );
      legacy.execute(
        "INSERT INTO app_meta VALUES ('day_cutoff_hour', '4', '$t1')",
      );
      legacy.execute(
        "INSERT INTO app_meta VALUES ('conversation_delete:c9', '{}', '$t1')",
      );
    } finally {
      legacy.close();
    }

    await upgradeClientDatabaseIfNeeded(
      path: dbPath,
      assetsDir: p.join(dir.path, 'assets'),
      inCurrentIsolate: true,
    );

    final upgraded = sqlite.sqlite3.open(dbPath);
    try {
      expect(
        upgraded.select('PRAGMA user_version').single.values.single,
        zhixinSchemaVersion,
      );
      expect(zhixinSchemaVersion, 42);

      final tables = {
        for (final row in upgraded.select(
          "SELECT name FROM sqlite_master WHERE type = 'table' "
          "AND name NOT LIKE 'sqlite_%'",
        ))
          row['name'] as String,
      };
      for (final dropped in const [
        'knowledge_tag',
        'question_tag',
        'study_log',
        'asset_object',
      ]) {
        expect(tables, isNot(contains(dropped)), reason: '$dropped 应已删除');
      }
      expect(tables, hasLength(12));

      final q1 = upgraded
          .select("SELECT * FROM question WHERE id = 'q1'")
          .single;
      expect(q1['origin_link'], 'zhixin://conversation/c1#msg1');
      expect(q1['tags'], '["极限","导数"]');
      expect(q1.containsKey('conversation_id'), isFalse);
      expect(q1.containsKey('hint_level'), isFalse);
      expect(q1.containsKey('last_attempted_at'), isFalse);
      final q2 = upgraded
          .select("SELECT * FROM question WHERE id = 'q2'")
          .single;
      expect(q2['origin_link'], isNull, reason: '求助线程不是来源讨论');
      expect(q2['tags'], '[]');

      final conversation2 = upgraded
          .select("SELECT * FROM conversation WHERE id = 'c2'")
          .single;
      expect(conversation2['attempt_id'], 'a1');
      expect(conversation2.containsKey('ended_at'), isFalse);
      final conversation1 = upgraded
          .select("SELECT * FROM conversation WHERE id = 'c1'")
          .single;
      expect(conversation1['attempt_id'], isNull);

      final a1 = upgraded
          .select("SELECT * FROM attempt WHERE id = 'a1'")
          .single;
      expect(a1['used_hint'], 1);
      expect(a1.containsKey('max_hint_level'), isFalse);
      expect(a1.containsKey('redo_of_attempt_id'), isFalse);
      final a2 = upgraded
          .select("SELECT * FROM attempt WHERE id = 'a2'")
          .single;
      expect(a2['used_hint'], 0);

      final m3 = upgraded
          .select("SELECT * FROM message WHERE id = 'msg3'")
          .single;
      expect(m3['help_kind'], isNull, reason: 'check 不再是帮助种类');
      final messageColumns = upgraded
          .select('PRAGMA table_info("message")')
          .map((row) => row['name'] as String)
          .toList();
      expect(messageColumns, isNot(contains('question_id')));
      expect(messageColumns, isNot(contains('attempt_id')));
      expect(
        upgraded
            .select("SELECT help_kind FROM message WHERE id = 'msg2'")
            .single['help_kind'],
        'hint',
      );

      final pi1 = upgraded
          .select("SELECT * FROM plan_item WHERE id = 'pi1'")
          .single;
      expect(pi1['start_at'], t3);
      expect(pi1['status'], 'todo');
      expect(pi1['question_id'], 'q1');
      expect(pi1.containsKey('due_at'), isFalse);
      expect(pi1.containsKey('note'), isFalse);
      final pi2 = upgraded
          .select("SELECT * FROM plan_item WHERE id = 'pi2'")
          .single;
      expect(pi2['status'], 'done');
      expect(pi2['start_at'], isNull);

      final memories = {
        for (final row in upgraded.select('SELECT * FROM memory'))
          row['id'] as String: row['link'] as String?,
      };
      expect(memories['mem1'], 'zhixin://conversation/c2#msg2');
      expect(memories['mem2'], 'zhixin://conversation/c1');
      expect(memories['mem3'], 'zhixin://question/q1');
      expect(memories['mem4'], isNull);

      final meta = {
        for (final row in upgraded.select('SELECT key, value FROM app_meta'))
          row['key'] as String: row['value'] as String,
      };
      expect(meta['schema_version'], '42');
      expect(meta['sync_protocol_version'], '2');
      expect(meta['sync_restore_pending'], '1');
      expect(meta.containsKey('sync_last_seq'), isFalse);
      expect(meta.containsKey('sync_generation'), isFalse);
      expect(meta.containsKey('sync_baseline_push_started'), isFalse);
      expect(meta.containsKey('day_cutoff_hour'), isFalse);
      expect(meta.containsKey('conversation_delete:c9'), isTrue);
    } finally {
      upgraded.close();
    }
  });

  test('schema 33 旧库经投影链端到端升级至 42', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_v33_upgrade_');
    addTearDown(() => dir.delete(recursive: true));
    final dbPath = p.join(dir.path, 'zhixin.db');
    const t1 = '2026-12-19T10:00:00.000Z';

    final legacy = sqlite.sqlite3.open(dbPath);
    try {
      legacy.execute('$_v33Schema PRAGMA user_version = 33;');
      legacy.execute(
        "INSERT INTO learning_goal VALUES ('g1', '旧目标', '', NULL, 'active', '$t1', '$t1')",
      );
      legacy.execute(
        "INSERT INTO conversation VALUES ('c1', '旧讨论', 'g1', NULL, NULL, NULL, NULL, NULL, '$t1', '$t1')",
      );
      legacy.execute(
        "INSERT INTO message VALUES ('msg1', 'c1', 'user', '旧题干', NULL, NULL, NULL, '$t1')",
      );
      legacy.execute(
        "INSERT INTO attempt VALUES ('at1', 'c1', 'msg1', NULL, NULL, '2', '解法', 1, 1, 0, 'msg1', 'ok', 'correct', NULL, NULL, NULL, '$t1', '$t1', '$t1')",
      );
      legacy.execute(
        "INSERT INTO memory VALUES ('mem1', 'semantic', '旧记忆', NULL, 'message', 'msg1', NULL, NULL, 'active', '$t1', '$t1')",
      );
      legacy.execute(
        "INSERT INTO app_meta VALUES ('schema_version', '33', '$t1')",
      );
    } finally {
      legacy.close();
    }

    await upgradeClientDatabaseIfNeeded(
      path: dbPath,
      assetsDir: p.join(dir.path, 'assets'),
      inCurrentIsolate: true,
    );

    final upgraded = sqlite.sqlite3.open(dbPath);
    try {
      expect(
        upgraded.select('PRAGMA user_version').single.values.single,
        zhixinSchemaVersion,
      );
      final question = upgraded.select('SELECT * FROM question').single;
      expect(question['origin_link'], 'zhixin://conversation/c1#msg1');
      expect(question['tags'], '[]');
      expect(question['mastery'], 'basic');
      final attempt = upgraded.select('SELECT * FROM attempt').single;
      expect(attempt['question_id'], question['id']);
      expect(attempt['answer_text'], '2');
      expect(attempt['used_hint'], 0);
      final memory = upgraded.select('SELECT * FROM memory').single;
      expect(memory['link'], 'zhixin://conversation/c1#msg1');
      expect(
        (upgraded.select('SELECT value FROM app_meta WHERE key = ?', [
          'sync_protocol_version',
        ]).single['value']),
        '2',
      );
    } finally {
      upgraded.close();
    }
  });
}
