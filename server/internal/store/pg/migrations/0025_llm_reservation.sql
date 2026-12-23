-- 既有失败行继续等待补退。新请求先按编号登记，只有失败后才进入补退队列。
ALTER TABLE llm_settlement_failure ADD COLUMN IF NOT EXISTS in_flight BOOLEAN NOT NULL DEFAULT FALSE;
