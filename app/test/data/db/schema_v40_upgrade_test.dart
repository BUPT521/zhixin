import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:zhixin/data/db/drift/app_database.dart';
import 'package:zhixin/data/db/schema_upgrade.dart';
import 'package:zhixin/domain/rules/schema_version.dart';
import 'package:zhixin/domain/rules/uuid_v5.dart';

void main() {
  test('schema 39 无损升级至 40：精简 learning_goal 并全局去重 knowledge_tag', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_v40_upgrade_');
    addTearDown(() => dir.delete(recursive: true));
    final dbPath = p.join(dir.path, 'zhixin.db');

    final legacy = sqlite.sqlite3.open(dbPath);
    try {
      legacy.execute('PRAGMA foreign_keys = ON;');
      legacy.execute('''
CREATE TABLE "learning_goal" (
  "id" TEXT NOT NULL PRIMARY KEY,
  "title" TEXT NOT NULL,
  "description" TEXT NOT NULL DEFAULT '',
  "status" TEXT NOT NULL DEFAULT 'active' CHECK("status" IN ('active', 'paused', 'done')),
  "target_date" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL
);
CREATE TABLE "material" (
  "id" TEXT NOT NULL PRIMARY KEY,
  "goal_id" TEXT NULL REFERENCES learning_goal (id) ON DELETE SET NULL,
  "title" TEXT NOT NULL,
  "source_kind" TEXT NOT NULL CHECK("source_kind" IN ('pdf', 'docx', 'pptx', 'markdown', 'text', 'image', 'manual')),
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
  "goal_id" TEXT NULL REFERENCES learning_goal (id) ON DELETE SET NULL,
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
PRAGMA user_version = 39;
''');

      const t1 = '2026-12-18T10:00:00.000Z';
      const t2 = '2026-12-19T10:00:00.000Z';
      legacy.execute(
        "INSERT INTO learning_goal VALUES ('g1', '高数', '旧范围', 'paused', '2027-01-10', '$t1', '$t1', NULL)",
      );
      legacy.execute(
        "INSERT INTO learning_goal VALUES ('g2', '线代', '说明二', 'active', NULL, '$t1', '$t1', NULL)",
      );
      legacy.execute(
        "INSERT INTO knowledge_tag VALUES ('old-t1', 'g1', '极限', '极限', '$t1', '$t1', NULL)",
      );
      // 另一目标下的同名标签虽然更新时间更新，但已软删除，合并时应保留活跃行。
      legacy.execute(
        "INSERT INTO knowledge_tag VALUES ('old-t2', 'g2', '极限', '极限', '$t1', '$t2', '$t2')",
      );
      legacy.execute(
        "INSERT INTO question (id, goal_id, stem, created_at, updated_at) VALUES ('q1', 'g1', '求极限', '$t1', '$t1')",
      );
      legacy.execute(
        "INSERT INTO question_tag VALUES ('qt1', 'q1', 'old-t1', '$t1', '$t1', NULL)",
      );
      legacy.execute(
        "INSERT INTO question_tag VALUES ('qt2', 'q1', 'old-t2', '$t1', '$t2', '$t2')",
      );
      legacy.execute(
        "INSERT INTO app_meta VALUES ('schema_version', '39', '$t1')",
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

      final goalCols = upgraded
          .select('PRAGMA table_info("learning_goal")')
          .map((row) => row['name'] as String)
          .toList();
      expect(goalCols, [
        'id',
        'title',
        'target_date',
        'created_at',
        'updated_at',
        'deleted_at',
      ]);

      final tagCols = upgraded
          .select('PRAGMA table_info("knowledge_tag")')
          .map((row) => row['name'] as String)
          .toList();
      expect(tagCols, [
        'id',
        'name',
        'normalized_name',
        'created_at',
        'updated_at',
        'deleted_at',
      ]);

      final expectedTagId = knowledgeTagId(normalizedName: '极限');
      final tagRows = upgraded.select('SELECT * FROM knowledge_tag');
      expect(tagRows, hasLength(1));
      expect(tagRows.single['id'], expectedTagId);
      expect(tagRows.single['deleted_at'], isNull);

      final expectedLinkId = questionTagId(
        questionId: 'q1',
        tagId: expectedTagId,
      );
      final linkRows = upgraded.select('SELECT * FROM question_tag');
      expect(linkRows, hasLength(1));
      expect(linkRows.single['id'], expectedLinkId);
      expect(linkRows.single['tag_id'], expectedTagId);
      expect(linkRows.single['deleted_at'], isNull);
    } finally {
      upgraded.close();
    }

    // 确认 Drift 生成代码可以无误读取升级后的库。
    expect(AppDatabase.memory, isNotNull);
  });
}
