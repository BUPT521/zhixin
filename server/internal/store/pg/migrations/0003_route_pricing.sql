-- ADR-0072 第一步：为 llm_route 增加三项单价列（微元/百万 token），
-- 为 llm_route_usage 增加按路由单价累计的成本微元列。

ALTER TABLE llm_route
  ADD COLUMN IF NOT EXISTS cached_input_price BIGINT CHECK (cached_input_price >= 0),
  ADD COLUMN IF NOT EXISTS input_price BIGINT CHECK (input_price >= 0),
  ADD COLUMN IF NOT EXISTS output_price BIGINT CHECK (output_price >= 0);

-- llm_route_usage 已在 0016 删除；从 schema 34 升级的库仍然有这张表，重建过的新库
-- 与只回放迁移的测试库没有，这里按表存在与否执行，升级链因此可以重放。
DO $$
BEGIN
  IF to_regclass('llm_route_usage') IS NOT NULL THEN
    ALTER TABLE llm_route_usage
      ADD COLUMN IF NOT EXISTS cost_micro_yuan BIGINT NOT NULL DEFAULT 0 CHECK (cost_micro_yuan >= 0);
  END IF;
END $$;
