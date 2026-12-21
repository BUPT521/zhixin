-- 功能位改名（ADR-0154 决定 4）：records 改为 library，review_plan 改为 todo。
-- 旧编号已在表里写过，先按新名补行再删旧行，同一天两个编号都出现过时也不会
-- 撞主键；两个编号同指的仍是同一个功能位。
--
-- 0010 建的约束只允许旧名，库里有旧行时直接插入新名会违反 CHECK 并让整个
-- 迁移事务回滚，所以先放宽成同时允许新旧名称，改名完成后再收窄到最终八项。
ALTER TABLE install_feature_active
  DROP CONSTRAINT install_feature_active_feature_check,
  ADD CONSTRAINT install_feature_active_feature_check CHECK (feature IN
    ('records', 'review_plan', 'library', 'search', 'ai_chat', 'todo', 'materials', 'memory', 'sync_backup', 'import_export'));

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
