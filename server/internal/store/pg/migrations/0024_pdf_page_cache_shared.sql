-- 将 pdf_page_cache 改为无期限、与来源账号解耦的长期共享解析结果表（ADR-0167）。
-- 保留已有解析结果，删除 owner_id、expires_at 及其索引与外键，新增 created_at。
DROP INDEX IF EXISTS pdf_page_cache_expiry;
DROP INDEX IF EXISTS pdf_page_cache_owner;
ALTER TABLE pdf_page_cache
  DROP COLUMN owner_id,
  DROP COLUMN expires_at,
  ADD COLUMN created_at TIMESTAMPTZ NOT NULL DEFAULT now();
