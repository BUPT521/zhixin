-- ADR-0072 第一步：为 llm_route 增加三项单价列（微元/百万 token），
-- 为 llm_route_usage 增加按路由单价累计的成本微元列。

ALTER TABLE llm_route
  ADD COLUMN IF NOT EXISTS cached_input_price BIGINT CHECK (cached_input_price >= 0),
  ADD COLUMN IF NOT EXISTS input_price BIGINT CHECK (input_price >= 0),
  ADD COLUMN IF NOT EXISTS output_price BIGINT CHECK (output_price >= 0);

ALTER TABLE llm_route_usage
  ADD COLUMN IF NOT EXISTS cost_micro_yuan BIGINT NOT NULL DEFAULT 0 CHECK (cost_micro_yuan >= 0);
