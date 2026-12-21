-- schema 35（0.5.0 正式版）的建表语句与索引。
--
-- 来源：v0.5.0 标签的 docs/01-ER数据模型.md 第 4、6 章（该文本由 schema_doc_test
-- 与 drift 建库结果逐字比对过），按发布时的实际结构整理成 SQL。这里只保留建表
-- 与索引：0.5.0 打开库时临时生成的 rev_stage_* 采集暂存表与触发器不随样本保存，
-- 升级投影也不读取它们。
--

CREATE TABLE "app_meta" (
  "key" TEXT NOT NULL,
  "value" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  PRIMARY KEY ("key")
);

CREATE TABLE "learning_goal" (
  "id" TEXT NOT NULL,
  "title" TEXT NOT NULL,
  "scope_text" TEXT NULL,
  "due_date" TEXT NULL,
  "status" TEXT NOT NULL DEFAULT 'active' CHECK("status" IN ('active', 'paused', 'done')),
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE "asset_object" (
  "hash" TEXT NOT NULL,
  "byte_length" INTEGER NOT NULL CHECK("byte_length" >= 0),
  "created_at" TEXT NOT NULL,
  PRIMARY KEY ("hash")
);

CREATE TABLE "material" (
  "id" TEXT NOT NULL,
  "title" TEXT NOT NULL,
  "kind" TEXT NOT NULL DEFAULT 'text' CHECK("kind" IN ('text', 'slides', 'book', 'other')),
  "source_ref" TEXT NULL,
  "source_file_name" TEXT NULL,
  "source_file_hash" TEXT NULL REFERENCES asset_object (hash),
  "goal_id" TEXT NULL REFERENCES learning_goal (id) ON DELETE SET NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  PRIMARY KEY ("id"),
  CHECK ((source_file_name IS NULL) = (source_file_hash IS NULL))
);

CREATE TABLE "material_page" (
  "id" TEXT NOT NULL,
  "material_id" TEXT NOT NULL REFERENCES material (id) ON DELETE CASCADE,
  "page_no" INTEGER NOT NULL CHECK("page_no" > 0),
  "label" TEXT NULL,
  "content" TEXT NOT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  PRIMARY KEY ("id"),
  UNIQUE ("material_id", "page_no")
);

CREATE TABLE "conversation" (
  "id" TEXT NOT NULL,
  "title" TEXT NULL,
  "goal_id" TEXT NULL REFERENCES learning_goal (id) ON DELETE SET NULL,
  "material_id" TEXT NULL REFERENCES material (id) ON DELETE SET NULL,
  "page_no" INTEGER NULL,
  "source_ref" TEXT NULL,
  "context_text" TEXT NULL,
  "question_message_id" TEXT NULL,
  "entry_kind" TEXT NOT NULL DEFAULT 'text' CHECK("entry_kind" IN ('text', 'photo', 'text_photo')),
  "ended_at" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE "message" (
  "id" TEXT NOT NULL,
  "conversation_id" TEXT NOT NULL REFERENCES conversation (id) ON DELETE CASCADE,
  "role" TEXT NOT NULL CHECK("role" IN ('user', 'assistant', 'system')),
  "content" TEXT NOT NULL,
  "image_hashes_json" TEXT NULL,
  "structured_json" TEXT NULL,
  "created_at" TEXT NOT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE "study_plan" (
  "id" TEXT NOT NULL,
  "material_id" TEXT NULL REFERENCES material (id) ON DELETE SET NULL,
  "goal_id" TEXT NULL REFERENCES learning_goal (id) ON DELETE SET NULL,
  "conversation_id" TEXT NULL REFERENCES conversation (id) ON DELETE SET NULL,
  "title" TEXT NOT NULL,
  "page_from" INTEGER NULL,
  "page_to" INTEGER NULL,
  "status" TEXT NOT NULL DEFAULT 'active' CHECK("status" IN ('active', 'paused', 'done')),
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE "plan_item" (
  "id" TEXT NOT NULL,
  "goal_id" TEXT NULL REFERENCES learning_goal (id) ON DELETE SET NULL,
  "conversation_id" TEXT NULL REFERENCES conversation (id) ON DELETE SET NULL,
  "study_plan_id" TEXT NULL REFERENCES study_plan (id) ON DELETE CASCADE,
  "seq" INTEGER NULL CHECK("seq" IS NULL OR "seq" > 0),
  "title" TEXT NOT NULL,
  "note" TEXT NULL,
  "page_from" INTEGER NULL CHECK("page_from" IS NULL OR "page_from" > 0),
  "page_to" INTEGER NULL CHECK("page_to" IS NULL OR "page_to" > 0),
  "due_at" TEXT NULL,
  "est_minutes" INTEGER NULL CHECK("est_minutes" IS NULL OR "est_minutes" BETWEEN 5 AND 240),
  "priority" INTEGER NOT NULL DEFAULT 0 CHECK("priority" BETWEEN 0 AND 2),
  "status" TEXT NOT NULL DEFAULT 'todo' CHECK("status" IN ('todo', 'doing', 'done', 'deferred')),
  "source" TEXT NOT NULL DEFAULT 'user' CHECK("source" IN ('user', 'ai')),
  "origin_json" TEXT NULL,
  "completed_at" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE "study_session" (
  "id" TEXT NOT NULL,
  "goal_id" TEXT NULL REFERENCES learning_goal (id) ON DELETE SET NULL,
  "plan_item_id" TEXT NULL REFERENCES plan_item (id) ON DELETE SET NULL,
  "conversation_id" TEXT NULL REFERENCES conversation (id) ON DELETE CASCADE,
  "summary" TEXT NULL,
  "outcome" TEXT NULL CHECK("outcome" IN ('done', 'partial', 'not_done')),
  "started_at" TEXT NOT NULL,
  "ended_at" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE "attempt" (
  "id" TEXT NOT NULL,
  "conversation_id" TEXT NOT NULL REFERENCES conversation (id) ON DELETE CASCADE,
  "session_id" TEXT NULL REFERENCES study_session (id) ON DELETE SET NULL,
  "redo_of_attempt_id" TEXT NULL REFERENCES attempt (id) ON DELETE SET NULL,
  "user_answer" TEXT NULL,
  "solution" TEXT NULL,
  "is_correct" INTEGER NULL CHECK ("is_correct" IN (0, 1)),
  "independent" INTEGER NULL CHECK ("independent" IN (0, 1)),
  "delayed" INTEGER NOT NULL DEFAULT 0 CHECK ("delayed" IN (0, 1)),
  "help_json" TEXT NULL,
  "feedback" TEXT NULL,
  "submitted_at" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE "assessment" (
  "id" TEXT NOT NULL,
  "attempt_id" TEXT NOT NULL REFERENCES attempt (id) ON DELETE CASCADE,
  "kind" TEXT NOT NULL CHECK("kind" IN ('model', 'user')),
  "result" TEXT NOT NULL,
  "basis" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE "memory" (
  "id" TEXT NOT NULL,
  "kind" TEXT NOT NULL CHECK("kind" IN ('episodic', 'semantic', 'procedural')),
  "content" TEXT NOT NULL CHECK(length(content) <= 2000),
  "scope" TEXT NULL,
  "source_kind" TEXT NOT NULL CHECK("source_kind" IN ('user', 'message', 'attempt', 'session')),
  "source_id" TEXT NULL,
  "valid_until" TEXT NULL,
  "search_terms" TEXT NOT NULL DEFAULT '',
  "reviewed_at" TEXT NULL,
  "status" TEXT NOT NULL DEFAULT 'active' CHECK("status" IN ('active', 'deleted')),
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE "memory_usage" (
  "id" TEXT NOT NULL,
  "memory_id" TEXT NOT NULL REFERENCES memory (id) ON DELETE CASCADE,
  "device_id" TEXT NOT NULL,
  "recall_count" INTEGER NOT NULL DEFAULT 0,
  "search_count" INTEGER NOT NULL DEFAULT 0,
  "last_recalled_at" TEXT NULL,
  "last_searched_at" TEXT NULL,
  "updated_at" TEXT NOT NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE "local_memory_use" (
  "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
  "memory_id" TEXT NOT NULL REFERENCES memory (id) ON DELETE CASCADE,
  "kind" TEXT NOT NULL DEFAULT 'recall' CHECK("kind" IN ('recall', 'search')),
  "used_at" TEXT NOT NULL
);

CREATE TABLE "revision_commit" (
  "id" INTEGER NOT NULL,
  "parent_id" INTEGER NULL REFERENCES revision_commit (id) ON DELETE SET NULL,
  "generation" INTEGER NOT NULL,
  "state_digest" TEXT NOT NULL,
  "actor" TEXT NOT NULL CHECK("actor" IN ('user', 'ai', 'system')),
  "kind" TEXT NOT NULL CHECK("kind" IN ('baseline', 'write', 'undo', 'restore', 'import', 'maintenance')),
  "uid" TEXT NOT NULL,
  "action" TEXT NOT NULL,
  "restored_commit_id" INTEGER NULL,
  "reverted_commit_id" INTEGER NULL,
  "byte_length" INTEGER NOT NULL DEFAULT 0 CHECK("byte_length" >= 0),
  "created_at" TEXT NOT NULL,
  "origin_device" TEXT NULL,
  "authored_at" TEXT NULL,
  "server_seq" INTEGER NULL,
  PRIMARY KEY ("id")
);

CREATE TABLE "revision_change" (
  "commit_id" INTEGER NOT NULL REFERENCES revision_commit (id) ON DELETE CASCADE,
  "seq" INTEGER NOT NULL,
  "table_name" TEXT NOT NULL,
  "row_key" TEXT NOT NULL,
  "op" TEXT NOT NULL CHECK("op" IN ('insert', 'update', 'delete')),
  "before_json" TEXT NULL,
  "after_json" TEXT NULL,
  PRIMARY KEY ("commit_id", "seq")
);

CREATE TABLE "revision_ref" (
  "name" TEXT NOT NULL,
  "commit_uid" TEXT NOT NULL,
  "sync_state" TEXT NOT NULL DEFAULT 'clean' CHECK("sync_state" IN ('clean', 'dirty')),
  "note" TEXT NULL,
  "created_at" TEXT NOT NULL,
  "updated_at" TEXT NOT NULL,
  PRIMARY KEY ("name")
);

CREATE TABLE "revision_ref_tombstone" (
  "name" TEXT NOT NULL,
  "deleted_at" TEXT NOT NULL,
  PRIMARY KEY ("name")
);

CREATE TABLE "revision_checkpoint" (
  "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
  "kind" TEXT NOT NULL CHECK("kind" IN ('initial', 'periodic', 'trimmed', 'named')),
  "commit_id" INTEGER NOT NULL,
  "payload" BLOB NOT NULL,
  "raw_bytes" INTEGER NOT NULL CHECK("raw_bytes" >= 0),
  "state_digest" TEXT NOT NULL,
  "created_at" TEXT NOT NULL
);

CREATE TABLE "revision_state" (
  "id" INTEGER NOT NULL CHECK("id" = 1),
  "active_commit" INTEGER NULL,
  "capturing" INTEGER NOT NULL DEFAULT 0 CHECK ("capturing" IN (0, 1)),
  "suppress" INTEGER NOT NULL DEFAULT 0 CHECK ("suppress" IN (0, 1)),
  "next_commit" INTEGER NOT NULL,
  "head_commit_id" INTEGER NOT NULL DEFAULT 0 CHECK("head_commit_id" >= 0),
  "table_digests_json" TEXT NOT NULL DEFAULT '{}',
  PRIMARY KEY ("id")
);

CREATE TABLE "revision_cursor" (
  "name" TEXT NOT NULL,
  "position" INTEGER NOT NULL,
  "blocking" INTEGER NOT NULL DEFAULT 0 CHECK ("blocking" IN (0, 1)),
  "updated_at" TEXT NOT NULL,
  PRIMARY KEY ("name")
);

CREATE TABLE "revision_asset_ref" (
  "owner_kind" TEXT NOT NULL CHECK("owner_kind" IN ('change', 'checkpoint')),
  "owner_id" INTEGER NOT NULL,
  "hash" TEXT NOT NULL,
  PRIMARY KEY ("owner_kind", "owner_id", "hash")
);

CREATE TABLE "revision_conflict" (
  "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
  "commit_id" INTEGER NOT NULL REFERENCES revision_commit (id) ON DELETE CASCADE,
  "table_name" TEXT NOT NULL,
  "row_key" TEXT NOT NULL,
  "column_name" TEXT NULL,
  "reason" TEXT NOT NULL CHECK("reason" IN ('concurrent_update', 'deleted_locally', 'insert_collision', 'deleted_remotely_modified', 'unique_key_taken')),
  "local_json" TEXT NOT NULL,
  "remote_before_json" TEXT NULL,
  "remote_after_json" TEXT NOT NULL,
  "resolved_commit_id" INTEGER NULL
);

CREATE TABLE "sync_shadow" (
  "table_name" TEXT NOT NULL,
  "row_key" TEXT NOT NULL,
  "column_name" TEXT NOT NULL,
  "upto_commit" INTEGER NOT NULL,
  PRIMARY KEY ("table_name", "row_key", "column_name")
);

-- 索引：0.5.0 的 docs/01 第 6 章逐条列出的业务索引。
CREATE INDEX "idx_material_goal" ON "material" ("goal_id");
CREATE INDEX "idx_material_source_file_hash" ON "material" ("source_file_hash");
CREATE INDEX "idx_plan_item_status_due" ON "plan_item" ("status", "due_at");
CREATE INDEX "idx_plan_item_goal" ON "plan_item" ("goal_id");
CREATE INDEX "idx_plan_item_conversation" ON "plan_item" ("conversation_id");
CREATE UNIQUE INDEX "idx_plan_item_study_seq" ON "plan_item" ("study_plan_id", "seq");
CREATE INDEX "idx_session_plan" ON "study_session" ("plan_item_id", "started_at");
CREATE INDEX "idx_session_conversation" ON "study_session" ("conversation_id", "ended_at");
CREATE INDEX "idx_session_goal" ON "study_session" ("goal_id");
CREATE INDEX "idx_study_plan_material" ON "study_plan" ("material_id", "status");
CREATE INDEX "idx_study_plan_goal" ON "study_plan" ("goal_id");
CREATE INDEX "idx_study_plan_conversation" ON "study_plan" ("conversation_id");
CREATE INDEX "idx_attempt_conversation" ON "attempt" ("conversation_id", "submitted_at");
CREATE INDEX "idx_attempt_session" ON "attempt" ("session_id");
CREATE INDEX "idx_attempt_redo" ON "attempt" ("redo_of_attempt_id");
CREATE INDEX "idx_assessment_attempt" ON "assessment" ("attempt_id", "kind");
CREATE INDEX "idx_conversation_updated" ON "conversation" ("updated_at");
CREATE INDEX "idx_conversation_goal" ON "conversation" ("goal_id");
CREATE INDEX "idx_conversation_material" ON "conversation" ("material_id");
CREATE INDEX "idx_message_conversation" ON "message" ("conversation_id", "created_at");
CREATE INDEX "idx_memory_status" ON "memory" ("status", "kind");
CREATE INDEX "idx_revision_change_target" ON "revision_change" ("table_name", "row_key");
CREATE INDEX "idx_revision_checkpoint_commit" ON "revision_checkpoint" ("commit_id", "id");
CREATE INDEX "idx_revision_ref_uid" ON "revision_ref" ("commit_uid");
CREATE UNIQUE INDEX "idx_revision_uid" ON "revision_commit" ("uid");
CREATE INDEX "idx_revision_commit_parent" ON "revision_commit" ("parent_id");
CREATE INDEX "idx_revision_commit_reverted" ON "revision_commit" ("reverted_commit_id");
CREATE INDEX "idx_revision_asset_hash" ON "revision_asset_ref" ("hash");
CREATE INDEX "idx_revision_conflict_commit" ON "revision_conflict" ("commit_id");
CREATE UNIQUE INDEX "idx_memory_usage_memory_device" ON "memory_usage" ("memory_id", "device_id");
CREATE INDEX "idx_local_memory_use_memory" ON "local_memory_use" ("memory_id");
