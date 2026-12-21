-- schema 42（开发版，1.0.0 冻结前的最后一版旧结构）的建表语句与索引。
--
-- 来源：f4321b4f「refactor: 切换 schema 42 表结构与升级投影」提交的
-- docs/01-ER数据模型.md 第 4、6 章。这里只保留建表与索引。
--
CREATE TABLE "action_receipt" (
  "id" TEXT NOT NULL,
  "action_kind" TEXT NOT NULL,
  "summary" TEXT NOT NULL,
  "undo_payload_json" TEXT NOT NULL,
  "conversation_id" TEXT NULL,
  "reverted_at" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "expires_at" TEXT NOT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE "app_meta" (
  "key" TEXT NOT NULL,
  "value" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  PRIMARY KEY ("key")
);

CREATE TABLE "attempt" (
  "id" TEXT NOT NULL,
  "question_id" TEXT NOT NULL REFERENCES question (id) ON DELETE CASCADE,
  "source_message_id" TEXT NULL,
  "answer_text" TEXT NOT NULL DEFAULT '',
  "solution_note" TEXT NOT NULL DEFAULT '',
  "is_correct" INTEGER NULL CHECK ("is_correct" IN (0, 1)),
  "used_hint" INTEGER NOT NULL DEFAULT 0 CHECK ("used_hint" IN (0, 1)),
  "feedback" TEXT NOT NULL DEFAULT '',
  "model_result" TEXT NULL CHECK("model_result" IN ('correct', 'partial', 'wrong', 'uncertain')),
  "model_basis" TEXT NULL,
  "submitted_at" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE "conversation" (
  "id" TEXT NOT NULL,
  "goal_id" TEXT NULL REFERENCES learning_goal (id) ON DELETE SET NULL,
  "material_id" TEXT NULL REFERENCES material (id) ON DELETE SET NULL,
  "attempt_id" TEXT NULL REFERENCES attempt (id) ON DELETE SET NULL,
  "title" TEXT NOT NULL DEFAULT '',
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE "learning_goal" (
  "id" TEXT NOT NULL,
  "title" TEXT NOT NULL,
  "target_date" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE "material" (
  "id" TEXT NOT NULL,
  "goal_id" TEXT NULL REFERENCES learning_goal (id) ON DELETE SET NULL,
  "title" TEXT NOT NULL,
  "source_kind" TEXT NOT NULL CHECK("source_kind" IN ('pdf', 'docx', 'pptx', 'markdown', 'text', 'image', 'manual')),
  "source_file_name" TEXT NULL,
  "source_file_hash" TEXT NULL,
  "last_read_page" INTEGER NOT NULL DEFAULT 1 CHECK("last_read_page" >= 1),
  "total_pages" INTEGER NOT NULL DEFAULT 0 CHECK("total_pages" >= 0),
  "outline_json" TEXT NULL,
  "parse_status" TEXT NOT NULL DEFAULT 'ready' CHECK("parse_status" IN ('pending', 'ready', 'failed')),
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE "material_page" (
  "id" TEXT NOT NULL,
  "material_id" TEXT NOT NULL REFERENCES material (id) ON DELETE CASCADE,
  "page_no" INTEGER NOT NULL CHECK("page_no" >= 1),
  "label" TEXT NOT NULL DEFAULT '',
  "content" TEXT NOT NULL DEFAULT '',
  "image_hash" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL,
  PRIMARY KEY ("id"),
  UNIQUE ("material_id", "page_no")
);

CREATE TABLE "memory" (
  "id" TEXT NOT NULL,
  "content" TEXT NOT NULL,
  "is_pinned" INTEGER NOT NULL DEFAULT 0 CHECK ("is_pinned" IN (0, 1)),
  "valid_until" TEXT NULL,
  "link" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE "message" (
  "id" TEXT NOT NULL,
  "conversation_id" TEXT NOT NULL REFERENCES conversation (id) ON DELETE CASCADE,
  "role" TEXT NOT NULL CHECK("role" IN ('user', 'assistant')),
  "help_kind" TEXT NULL CHECK("help_kind" IN ('hint', 'explain', 'grade')),
  "content" TEXT NOT NULL DEFAULT '',
  "image_hashes_json" TEXT NOT NULL DEFAULT '[]',
  "structured_json" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE "plan_item" (
  "id" TEXT NOT NULL,
  "question_id" TEXT NULL REFERENCES question (id) ON DELETE SET NULL,
  "title" TEXT NOT NULL,
  "status" TEXT NOT NULL DEFAULT 'todo' CHECK("status" IN ('todo', 'done')),
  "start_at" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE "question" (
  "id" TEXT NOT NULL,
  "goal_id" TEXT NULL REFERENCES learning_goal (id) ON DELETE SET NULL,
  "material_id" TEXT NULL REFERENCES material (id) ON DELETE SET NULL,
  "page_no" INTEGER NULL CHECK("page_no" IS NULL OR "page_no" >= 1),
  "origin_link" TEXT NULL,
  "stem" TEXT NOT NULL DEFAULT '',
  "image_hashes_json" TEXT NOT NULL DEFAULT '[]',
  "reference_solution" TEXT NOT NULL DEFAULT '',
  "tags" TEXT NOT NULL DEFAULT '[]',
  "mastery" TEXT NOT NULL DEFAULT 'unmastered' CHECK("mastery" IN ('unmastered', 'vague', 'basic', 'mastered')),
  "interval_days" INTEGER NOT NULL DEFAULT 0 CHECK("interval_days" >= 0),
  "review_count" INTEGER NOT NULL DEFAULT 0 CHECK("review_count" >= 0),
  "next_review_at" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  "deleted_at" TEXT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE "sync_outbox" (
  "table_name" TEXT NOT NULL,
  "row_id" TEXT NOT NULL,
  "queued_at" TEXT NOT NULL,
  PRIMARY KEY ("table_name", "row_id")
);
-- 索引：42 的 docs/01 第 6 章逐条列出的业务索引。
CREATE INDEX "idx_material_goal" ON "material" ("goal_id");
CREATE INDEX "idx_material_source_file_hash" ON "material" ("source_file_hash");
CREATE INDEX "idx_material_page_image_hash" ON "material_page" ("image_hash");
CREATE INDEX "idx_conversation_updated" ON "conversation" ("updated_at");
CREATE INDEX "idx_conversation_goal" ON "conversation" ("goal_id");
CREATE INDEX "idx_conversation_material" ON "conversation" ("material_id");
CREATE UNIQUE INDEX "idx_conversation_attempt" ON "conversation" ("attempt_id");
CREATE INDEX "idx_question_goal" ON "question" ("goal_id");
CREATE INDEX "idx_question_material" ON "question" ("material_id");
CREATE INDEX "idx_question_review" ON "question" ("next_review_at", "mastery", "deleted_at");
CREATE INDEX "idx_attempt_question" ON "attempt" ("question_id", "submitted_at");
CREATE INDEX "idx_message_conversation" ON "message" ("conversation_id", "created_at");
CREATE INDEX "idx_plan_item_status_start" ON "plan_item" ("status", "start_at");
CREATE INDEX "idx_plan_item_question" ON "plan_item" ("question_id");
CREATE INDEX "idx_memory_active" ON "memory" ("deleted_at", "is_pinned", "valid_until");
CREATE INDEX "idx_action_receipt_created" ON "action_receipt" ("created_at");
