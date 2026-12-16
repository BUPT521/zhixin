-- 积分规则统一（ADR-0104、docs/积分规则.md）：按账号调整的免费额度改按积分保存，
-- 核销流水增加 waived（免扣）状态。旧的成本微元覆盖值按默认面值 2000 微元一分
-- 向上取整换成积分。
ALTER TABLE llm_quota ADD COLUMN IF NOT EXISTS daily_points BIGINT;
UPDATE llm_quota
SET daily_points = LEAST(GREATEST((daily_micro_yuan + 1999) / 2000, 1), 1000000)
WHERE daily_points IS NULL AND daily_micro_yuan IS NOT NULL;
ALTER TABLE llm_quota
  DROP COLUMN IF EXISTS daily_micro_yuan,
  DROP CONSTRAINT IF EXISTS llm_quota_daily_points_check,
  ADD CONSTRAINT llm_quota_daily_points_check CHECK (daily_points > 0 AND daily_points <= 1000000);

ALTER TABLE nowpay_charge
  DROP CONSTRAINT IF EXISTS nowpay_charge_status_check,
  ADD CONSTRAINT nowpay_charge_status_check
    CHECK (status IN ('pending', 'processing', 'succeeded', 'failed', 'abandoned', 'waived'));
