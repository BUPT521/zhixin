-- 停止所有 API 实例后由数据库所有者执行一次。当前仍在册的账号按实际用量和
-- 在途预留合计，已删除账号的免费成本由原实例账本保底，历史付费成本无法还原。
BEGIN;
ALTER TABLE llm_instance_usage ADD COLUMN provider_micro_yuan BIGINT NOT NULL DEFAULT 0;
UPDATE llm_instance_usage SET provider_micro_yuan = cost_micro_yuan;
INSERT INTO llm_instance_usage (day, provider_micro_yuan)
SELECT day, SUM(cost_micro_yuan + reserved_micro_yuan)::bigint
FROM llm_usage GROUP BY day
ON CONFLICT (day) DO UPDATE
SET provider_micro_yuan = GREATEST(llm_instance_usage.provider_micro_yuan, EXCLUDED.provider_micro_yuan);
COMMIT;
