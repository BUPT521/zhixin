-- 功能位改名（ADR-0154 决定 4）：records 改为 library，review_plan 改为 todo。
-- 旧编号已在表里写过，先按新名补行再删旧行，同一天两个编号都出现过时也不会
-- 撞主键；两个编号同指的仍是同一个功能位。
INSERT INTO install_feature_active (install_hash, day, feature)
SELECT install_hash, day, 'library'
FROM install_feature_active
WHERE feature = 'records'
ON CONFLICT (install_hash, day, feature) DO NOTHING;
DELETE FROM install_feature_active WHERE feature = 'records';

INSERT INTO install_feature_active (install_hash, day, feature)
SELECT install_hash, day, 'todo'
FROM install_feature_active
WHERE feature = 'review_plan'
ON CONFLICT (install_hash, day, feature) DO NOTHING;
DELETE FROM install_feature_active WHERE feature = 'review_plan';

ALTER TABLE install_feature_active
  DROP CONSTRAINT install_feature_active_feature_check,
  ADD CONSTRAINT install_feature_active_feature_check CHECK (feature IN
    ('library', 'search', 'ai_chat', 'todo', 'materials', 'memory', 'sync_backup', 'import_export'));
