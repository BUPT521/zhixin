-- 遥测扩展（ADR-0138）：恢复可选的版本与平台，只用于未登录设备的匿名活跃
-- 分布；新增按天去重的功能使用位，随匿名活跃一起在 180 天后清理。
-- 旧版服务端曾直接从表定义删除这两列但没有执行线上 ALTER，部分库仍保留
-- NOT NULL DEFAULT '' 的原列；这里既补齐缺失列，也把已有列统一成可空、无默认值。
ALTER TABLE install_active
  ADD COLUMN IF NOT EXISTS app_version TEXT,
  ADD COLUMN IF NOT EXISTS platform TEXT;
ALTER TABLE install_active
  ALTER COLUMN app_version DROP NOT NULL,
  ALTER COLUMN app_version DROP DEFAULT,
  ALTER COLUMN platform DROP NOT NULL,
  ALTER COLUMN platform DROP DEFAULT;

CREATE TABLE install_feature_active (
  install_hash  TEXT NOT NULL,
  day           DATE NOT NULL,
  feature       TEXT NOT NULL CHECK (feature IN
    ('records', 'search', 'ai_chat', 'review_plan', 'materials', 'memory', 'sync_backup', 'import_export')),
  PRIMARY KEY (install_hash, day, feature)
);
