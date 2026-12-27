-- ADR-0182。确认旧账换算为每积分 2000 个单位，停服并验证备份可恢复后执行一次。
-- 从 server/ 运行 psql -X -v ON_ERROR_STOP=1 -f ops/model_upgrade.sql。
-- 如有待核准的别名或优先级，在同一命令前置 -f ops/model_upgrade_inputs.sql -f 核准文件。
\set ON_ERROR_STOP on
BEGIN;
LOCK TABLE llm_provider, llm_model, llm_route, llm_health,
  llm_usage, llm_instance_usage, llm_settlement_failure, llm_charge_pending, nowpay_charge
  IN ACCESS EXCLUSIVE MODE;
SET LOCAL zhixin.model_upgrade = 'running';
\ir model_upgrade_inputs.sql
\ir model_routing.sql
\ir model_accounting.sql
COMMIT;
