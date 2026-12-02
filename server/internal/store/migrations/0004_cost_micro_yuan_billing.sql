-- ADR-0072 第二步：账号账本、实例账本、免费额度、预留与积分核销从计费 token 切换为成本微元（1 元 = 1000000 微元）。

ALTER TABLE llm_usage
  ADD COLUMN IF NOT EXISTS cost_micro_yuan BIGINT NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS reserved_micro_yuan BIGINT NOT NULL DEFAULT 0,
  DROP COLUMN IF EXISTS tokens,
  DROP COLUMN IF EXISTS reserved_tokens,
  DROP COLUMN IF EXISTS embedding_billed_tokens,
  DROP COLUMN IF EXISTS embedding_reserved_tokens;

ALTER TABLE llm_instance_usage
  ADD COLUMN IF NOT EXISTS cost_micro_yuan BIGINT NOT NULL DEFAULT 0,
  DROP COLUMN IF EXISTS tokens;

DELETE FROM llm_settlement_failure;
ALTER TABLE llm_settlement_failure
  ADD COLUMN IF NOT EXISTS reserved_micro_yuan BIGINT NOT NULL CHECK (reserved_micro_yuan > 0),
  ADD COLUMN IF NOT EXISTS cost_micro_yuan BIGINT NOT NULL DEFAULT 0,
  DROP COLUMN IF EXISTS reserved_tokens,
  DROP COLUMN IF EXISTS billed_tokens;

DELETE FROM llm_charge_pending;
ALTER TABLE llm_charge_pending
  ADD COLUMN IF NOT EXISTS chargeable_micro_yuan BIGINT NOT NULL CHECK (chargeable_micro_yuan > 0),
  DROP COLUMN IF EXISTS chargeable_tokens;

ALTER TABLE llm_quota
  ADD COLUMN IF NOT EXISTS daily_micro_yuan BIGINT CHECK (daily_micro_yuan > 0);

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = current_schema() AND table_name = 'llm_quota' AND column_name = 'daily_tokens'
  ) THEN
    EXECUTE 'UPDATE llm_quota SET daily_micro_yuan = GREATEST((daily_tokens + 4) / 5, 1) WHERE daily_micro_yuan IS NULL AND daily_tokens IS NOT NULL';
  END IF;
END $$;

ALTER TABLE llm_quota
  DROP COLUMN IF EXISTS daily_tokens,
  DROP COLUMN IF EXISTS embedding_daily_tokens;

ALTER TABLE nowpay_charge
  ADD COLUMN IF NOT EXISTS cost_micro_yuan BIGINT;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = current_schema() AND table_name = 'nowpay_charge' AND column_name = 'billed_tokens'
  ) THEN
    EXECUTE 'UPDATE nowpay_charge SET cost_micro_yuan = GREATEST((billed_tokens + 4) / 5, 1) WHERE cost_micro_yuan IS NULL';
  END IF;
END $$;

ALTER TABLE nowpay_charge
  ALTER COLUMN cost_micro_yuan SET NOT NULL,
  DROP CONSTRAINT IF EXISTS nowpay_charge_cost_micro_yuan_check,
  ADD CONSTRAINT nowpay_charge_cost_micro_yuan_check CHECK (cost_micro_yuan > 0),
  DROP COLUMN IF EXISTS billed_tokens;
