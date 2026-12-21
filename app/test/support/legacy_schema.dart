/// 41 版旧库的建表语句：12 张同步表与 4 张本机辅助表（asset_object 在 42 删除）。
/// 38 至 42 之间没有改过业务列，投影测试共用这份样本。
const String legacyV41Schema = '''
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
