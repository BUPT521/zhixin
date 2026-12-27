-- ADR-0182。先停所有 API 实例，保全原库并完成旧账核对，再在原库执行一次。
-- 以每积分 2000 个旧计量单位为前提。曾自定义换算比例的环境须先处理旧账，不能直接套用。
-- 此脚本只处理积分与采购的分离，路由配置另按 model_routing.sql 执行。
BEGIN;
LOCK TABLE llm_usage, llm_instance_usage, llm_settlement_failure, llm_charge_pending, nowpay_charge IN ACCESS EXCLUSIVE MODE;
DO $$
BEGIN
  IF EXISTS (SELECT FROM llm_usage WHERE reserved_micro_yuan <> 0)
     OR EXISTS (SELECT FROM llm_settlement_failure)
     OR EXISTS (SELECT FROM llm_charge_pending)
     OR EXISTS (SELECT FROM nowpay_charge WHERE status IN ('pending','processing')) THEN
    RAISE EXCEPTION '请先完成未结算的预留、补偿及积分核销';
  END IF;
END;
$$;

-- 旧采购总额仍保留在 provider_micro_yuan，历史账号总额与核销流水均不重算。
ALTER TABLE llm_instance_usage DROP COLUMN cost_micro_yuan;
ALTER TABLE llm_settlement_failure
  ADD COLUMN provider_actual BIGINT NOT NULL DEFAULT 0,
  DROP CONSTRAINT llm_settlement_failure_reserved_micro_yuan_check,
  ADD CHECK (reserved_micro_yuan >= 0);

-- 每个账号独立选择购买积分使用方式。默认需要逐次授权，后台不能动用购买积分。
CREATE TABLE llm_spending_policy (
  user_id            TEXT PRIMARY KEY REFERENCES app_user(id) ON DELETE CASCADE,
  mode               TEXT NOT NULL DEFAULT 'ask' CHECK (mode IN ('ask','never','auto')),
  daily_paid_limit   BIGINT NOT NULL DEFAULT 0 CHECK (daily_paid_limit >= 0),
  background_paid    BOOLEAN NOT NULL DEFAULT FALSE,
  foreground_reserve BIGINT NOT NULL DEFAULT 0 CHECK (foreground_reserve >= 0),
  key_limits         JSONB NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(key_limits) = 'object')
);

-- 请求摘要仅用于验证幂等，禁止写入原文、附件和凭据。删号后采购成本仍计入全站统计。
CREATE TABLE llm_attempt (
  attempt_id          TEXT PRIMARY KEY,
  user_id             TEXT REFERENCES app_user(id) ON DELETE SET NULL,
  api_key_id          TEXT NOT NULL DEFAULT '',
  day                 DATE NOT NULL,
  task_id             TEXT NOT NULL,
  step_id             TEXT NOT NULL,
  request_hash        TEXT NOT NULL,
  kind                TEXT NOT NULL CHECK (kind IN ('chat','embedding','pdf')),
  purpose             TEXT NOT NULL,
  model               TEXT NOT NULL,
  provider_id         TEXT NOT NULL,
  route               TEXT NOT NULL,
  priority            INTEGER NOT NULL,
  attempt_no          INTEGER NOT NULL,
  is_backup           BOOLEAN NOT NULL DEFAULT FALSE,
  route_weight        INTEGER NOT NULL DEFAULT 0 CHECK (route_weight BETWEEN 0 AND 1000),
  cache_saved_micro_yuan BIGINT NOT NULL DEFAULT 0 CHECK (cache_saved_micro_yuan >= 0),
  background          BOOLEAN NOT NULL,
  price_version       TEXT NOT NULL,
  procurement_version TEXT NOT NULL,
  reason              TEXT NOT NULL DEFAULT '',
  failure_scope       TEXT NOT NULL DEFAULT '',
  failure_reason      TEXT NOT NULL DEFAULT '',
  outcome             TEXT NOT NULL DEFAULT 'pending',
  cost_status         TEXT NOT NULL DEFAULT 'unknown',
  reserved_units      BIGINT NOT NULL CHECK (reserved_units >= 0),
  reserved_free       BIGINT NOT NULL DEFAULT 0 CHECK (reserved_free BETWEEN 0 AND reserved_units),
  billed_units        BIGINT NOT NULL DEFAULT 0 CHECK (billed_units >= 0),
  free_units          BIGINT NOT NULL DEFAULT 0 CHECK (free_units BETWEEN 0 AND billed_units),
  provider_reserved   BIGINT NOT NULL CHECK (provider_reserved >= 0),
  provider_actual     BIGINT NOT NULL DEFAULT 0 CHECK (provider_actual >= 0),
  input_tokens        BIGINT NOT NULL DEFAULT 0,
  cached_tokens       BIGINT NOT NULL DEFAULT 0,
  output_tokens       BIGINT NOT NULL DEFAULT 0,
  cached_reported     BOOLEAN NOT NULL DEFAULT FALSE,
  latency_ms          BIGINT NOT NULL DEFAULT 0,
  first_token_ms      BIGINT NOT NULL DEFAULT 0,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  settled_at          TIMESTAMPTZ
);
CREATE INDEX llm_attempt_task_idx ON llm_attempt (user_id, api_key_id, task_id, step_id);
CREATE INDEX llm_attempt_day_idx ON llm_attempt (day, user_id, created_at DESC);

-- ADR-0182 tariff and tasks. 用户价目按版本只追加，采购报价在路由组。
CREATE TABLE llm_tariff (
  version TEXT PRIMARY KEY,
  input_points BIGINT NOT NULL CHECK (input_points BETWEEN 1 AND 1000000),
  output_points BIGINT NOT NULL CHECK (output_points BETWEEN 1 AND 1000000),
  embedding_points BIGINT NOT NULL CHECK (embedding_points BETWEEN 1 AND 1000000),
  pdf_page_units BIGINT NOT NULL CHECK (pdf_page_units BETWEEN 1 AND 2000000),
  activated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
INSERT INTO llm_tariff(version,input_points,output_points,embedding_points,pdf_page_units)
VALUES ('v1',500,1000,50,2000);

CREATE TABLE llm_task (
  user_id TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  api_key_id TEXT NOT NULL,
  task_id TEXT NOT NULL,
  purpose TEXT NOT NULL,
  model TEXT NOT NULL,
  day DATE NOT NULL,
  price_version TEXT NOT NULL REFERENCES llm_tariff(version),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY(user_id,api_key_id,task_id)
);

COMMIT;
