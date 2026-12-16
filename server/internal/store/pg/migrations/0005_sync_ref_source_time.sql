-- 命名版本增加本机编辑时间（ADR-0054）：写入与删除都记客户端给的 source_updated_at，
-- 墓碑与写入用同一个时间基准比较；存量行按删除时间或更新时间回填，之后不再为空。
ALTER TABLE sync_ref ADD COLUMN IF NOT EXISTS source_updated_at TIMESTAMPTZ;
UPDATE sync_ref SET source_updated_at = COALESCE(deleted_at, updated_at) WHERE source_updated_at IS NULL;
ALTER TABLE sync_ref ALTER COLUMN source_updated_at SET NOT NULL;
ALTER TABLE sync_ref ALTER COLUMN source_updated_at SET DEFAULT now();
