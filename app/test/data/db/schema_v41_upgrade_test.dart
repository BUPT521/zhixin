import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:zhixin/data/db/schema_upgrade.dart';
import 'package:zhixin/domain/rules/schema_version.dart';

void main() {
  test('schema 40 无损升级至 43：精简事项、扁平记忆并丢弃学习时长', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_v41_upgrade_');
    addTearDown(() => dir.delete(recursive: true));
    final dbPath = p.join(dir.path, 'zhixin.db');

    final legacy = sqlite.sqlite3.open(dbPath);
    try {
      legacy.execute('PRAGMA foreign_keys = ON;');
      legacy.execute('''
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
  "draft_text" TEXT NOT NULL DEFAULT '',
  "solution_note" TEXT NOT NULL DEFAULT '',
  "is_correct" INTEGER NULL,
  "max_hint_level" INTEGER NOT NULL DEFAULT 0,
  "feedback" TEXT NOT NULL DEFAULT '',
  "model_result" TEXT NULL,
  "model_basis" TEXT NULL,
  "user_basis" TEXT NULL,
  "redo_of_attempt_id" TEXT NULL REFERENCES attempt (id) ON DELETE SET NULL,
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
  "priority" INTEGER NOT NULL DEFAULT 0,
  "estimated_minutes" INTEGER NULL,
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
  "goal_id" TEXT NULL REFERENCES learning_goal (id) ON DELETE SET NULL,
  "material_id" TEXT NULL REFERENCES material (id) ON DELETE SET NULL,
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
CREATE TABLE "memory_usage" (
  "memory_id" TEXT NOT NULL PRIMARY KEY REFERENCES memory (id) ON DELETE CASCADE,
  "recall_count" INTEGER NOT NULL DEFAULT 0,
  "search_count" INTEGER NOT NULL DEFAULT 0,
  "last_used_at" TEXT NULL
);
PRAGMA user_version = 40;
''');

      const t = '2026-12-20T10:00:00.000Z';
      legacy.execute(
        "INSERT INTO learning_goal VALUES ('g1', '高数', NULL, '$t', '$t', NULL)",
      );
      legacy.execute(
        "INSERT INTO material VALUES ('m1', 'g1', '讲义', 'pdf', NULL, NULL, 1, 1, NULL, 'ready', '$t', '$t', NULL)",
      );
      legacy.execute(
        "INSERT INTO question VALUES ('q1', 'g1', NULL, NULL, 'm1', 1, '求极限', '[]', '', 'unmastered', 0, 0, 0, NULL, NULL, '$t', '$t', NULL)",
      );
      legacy.execute(
        "INSERT INTO attempt VALUES ('a-open', 'q1', NULL, '', '做到第二步', '注意符号', NULL, 0, '', NULL, NULL, '旧依据', NULL, NULL, '$t', '$t', NULL)",
      );
      legacy.execute(
        "INSERT INTO attempt VALUES ('a-sub', 'q1', NULL, '最终答案', '残留草稿', '完整思路', 1, 0, '步骤完整', 'correct', '条件成立', '旧依据', NULL, '$t', '$t', '$t', NULL)",
      );
      legacy.execute(
        "INSERT INTO plan_item VALUES ('p-doing', 'g1', NULL, NULL, NULL, NULL, '进行中项', '', 'doing', 2, 30, NULL, NULL, '$t', '$t', NULL)",
      );
      legacy.execute(
        "INSERT INTO plan_item VALUES ('p-deferred', 'g1', NULL, NULL, NULL, NULL, '暂缓项', '', 'deferred', 1, 15, NULL, NULL, '$t', '$t', NULL)",
      );
      legacy.execute(
        "INSERT INTO plan_item VALUES ('p-done', 'g1', NULL, NULL, NULL, NULL, '完成项', '', 'done', 0, NULL, NULL, '$t', '$t', '$t', NULL)",
      );
      legacy.execute(
        "INSERT INTO study_log VALUES ('s-active', 'g1', NULL, NULL, NULL, 'active', '$t', '2026-12-20T10:05:00.000Z', 300, '', '$t', '$t', NULL)",
      );
      legacy.execute(
        "INSERT INTO study_log VALUES ('s-focus', 'g1', NULL, NULL, NULL, 'focus', '$t', '2026-12-20T10:25:00.000Z', 1500, '', '$t', '$t', NULL)",
      );
      legacy.execute(
        "INSERT INTO study_log VALUES ('s-manual', 'g1', NULL, NULL, NULL, 'manual', '$t', '2026-12-20T10:30:00.000Z', 1800, '', '$t', '$t', NULL)",
      );
      legacy.execute(
        "INSERT INTO memory VALUES ('mem-1', 'g1', 'm1', '喜欢先看反例', 1, NULL, 'conversation', 'conv-9', '$t', '$t', NULL)",
      );
      legacy.execute("INSERT INTO memory_usage VALUES ('mem-1', 4, 2, '$t')");
      legacy.execute(
        "INSERT INTO app_meta VALUES ('schema_version', '40', '$t')",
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
      final tables = upgraded
          .select(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
          )
          .map((row) => row['name'] as String)
          .toSet();
      expect(tables, isNot(contains('memory_usage')));
      expect(tables, isNot(contains('study_log')));
      expect(tables, isNot(contains('knowledge_tag')));
      expect(tables, isNot(contains('question_tag')));

      final attemptCols = upgraded
          .select('PRAGMA table_info("attempt")')
          .map((row) => row['name'] as String)
          .toSet();
      expect(attemptCols, isNot(contains('draft_text')));
      expect(attemptCols, isNot(contains('user_basis')));
      expect(attemptCols, isNot(contains('max_hint_level')));
      expect(attemptCols, isNot(contains('redo_of_attempt_id')));
      expect(attemptCols, contains('used_hint'));
      final openAttempt = upgraded
          .select("SELECT answer_text FROM attempt WHERE id = 'a-open'")
          .single;
      expect(openAttempt['answer_text'], '做到第二步');
      final subAttempt = upgraded
          .select("SELECT answer_text FROM attempt WHERE id = 'a-sub'")
          .single;
      expect(subAttempt['answer_text'], '最终答案');

      final planCols = upgraded
          .select('PRAGMA table_info("plan_item")')
          .map((row) => row['name'] as String)
          .toSet();
      expect(planCols, isNot(contains('priority')));
      expect(planCols, isNot(contains('estimated_minutes')));
      expect(planCols, isNot(contains('due_at')));
      expect(planCols, contains('start_at'));
      expect(planCols, isNot(contains('completed_at')));
      final statuses = {
        for (final row in upgraded.select('SELECT id, status FROM plan_item'))
          row['id'] as String: row['status'] as String,
      };
      expect(statuses, {
        'p-doing': 'todo',
        'p-deferred': 'todo',
        'p-done': 'done',
      });

      final memCols = upgraded
          .select('PRAGMA table_info("memory")')
          .map((row) => row['name'] as String)
          .toSet();
      expect(memCols, isNot(contains('goal_id')));
      expect(memCols, isNot(contains('material_id')));
      expect(memCols, isNot(contains('source_kind')));
      expect(memCols, isNot(contains('source_id')));
      expect(memCols, isNot(contains('link')));
      final memRow = upgraded.select('SELECT * FROM memory').single;
      expect(memRow['content'], '喜欢先看反例');
      expect(
        upgraded.select(
          "SELECT * FROM link WHERE source_table = 'memory' AND kind = 'origin'",
        ),
        isEmpty,
        reason: '来源会话不存在时保留事实但不写悬空关联',
      );
    } finally {
      upgraded.close();
    }
  });
}
