-- Sync v2 与 1.0.0 服务端结构收敛（ADR-0120、ADR-0125）：
-- 1. 建立行级同步状态 sync_account 与数据行 sync_row，保留永久轻量软删除墓碑；
--    旧账号生成新世代编号并清零游标，客户端按 v2 全量重拉对齐。
-- 2. 删除旧提交日志与命名版本表 sync_asset_ref、sync_ref、sync_commit_seen、
--    sync_commit、sync_state；sync_device 删除 snapshot_capable 列。
-- 3. 新增动态配置表 app_setting，保存无需重启即可生效的管理端设置。
-- 4. 扩展 llm_usage、llm_settlement_failure 与 llm_route_usage 的用途约束支持 pdf。
-- 5. 删除旧快照模型留下的 attachment.orphaned_at；附件回收只按活跃 sync_row 的
--    四类引用列判断。

CREATE TABLE IF NOT EXISTS sync_account (
  user_id     TEXT PRIMARY KEY REFERENCES app_user(id) ON DELETE CASCADE,
  head        BIGINT NOT NULL DEFAULT 0,
  generation  INTEGER NOT NULL DEFAULT 1,
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS sync_row (
  user_id     TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  table_name  TEXT NOT NULL,
  row_id      TEXT NOT NULL,
  server_seq  BIGINT NOT NULL,
  updated_at  TIMESTAMPTZ NOT NULL,
  deleted_at  TIMESTAMPTZ,
  payload     JSONB,
  PRIMARY KEY (user_id, table_name, row_id)
);
CREATE INDEX IF NOT EXISTS idx_sync_row_cursor ON sync_row (user_id, server_seq);

INSERT INTO sync_account (user_id, head, generation, updated_at)
SELECT user_id, 0, GREATEST(COALESCE(generation, 0)::integer + 1, 1), now()
FROM sync_state
ON CONFLICT (user_id) DO NOTHING;

DROP TABLE IF EXISTS sync_asset_ref CASCADE;
DROP TABLE IF EXISTS sync_ref CASCADE;
DROP TABLE IF EXISTS sync_commit_seen CASCADE;
DROP TABLE IF EXISTS sync_commit CASCADE;
DROP TABLE IF EXISTS sync_state CASCADE;

ALTER TABLE sync_device
  DROP COLUMN IF EXISTS snapshot_capable;

CREATE TABLE IF NOT EXISTS app_setting (
  key         TEXT PRIMARY KEY,
  value       TEXT NOT NULL,
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE llm_usage DROP CONSTRAINT IF EXISTS llm_usage_kind_check;
ALTER TABLE llm_usage
  ADD CONSTRAINT llm_usage_kind_check CHECK (kind IN ('chat', 'embedding', 'pdf'));

ALTER TABLE llm_settlement_failure DROP CONSTRAINT IF EXISTS llm_settlement_failure_kind_check;
ALTER TABLE llm_settlement_failure
  ADD CONSTRAINT llm_settlement_failure_kind_check CHECK (kind IN ('chat', 'embedding', 'pdf'));

-- llm_route_usage 已在 0016 删除，按表存在与否执行，升级链可以重放。
DO $$
BEGIN
  IF to_regclass('llm_route_usage') IS NOT NULL THEN
    ALTER TABLE llm_route_usage DROP CONSTRAINT IF EXISTS llm_route_usage_kind_check;
    ALTER TABLE llm_route_usage
      ADD CONSTRAINT llm_route_usage_kind_check CHECK (kind IN ('chat', 'embedding', 'pdf'));
  END IF;
END $$;

ALTER TABLE attachment
  DROP COLUMN IF EXISTS orphaned_at;
