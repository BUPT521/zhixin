-- 两张临时表只在当前 psql 会话内有效。核准文件只向这里插入记录，不直接修改业务表。
-- 多个来源别名须核对版本、协议和向量空间后填写统一版本。
CREATE TEMP TABLE IF NOT EXISTS checked_model_versions (
  model TEXT PRIMARY KEY,
  version TEXT NOT NULL
);

-- 按旧路由逐项核对原优先级和原报价，缺省价仍填 NULL。只为获准调整的路由指定新优先级。
CREATE TEMP TABLE IF NOT EXISTS checked_route_priorities (
  model TEXT NOT NULL,
  provider_id TEXT NOT NULL,
  upstream_model TEXT NOT NULL,
  old_priority INTEGER NOT NULL,
  cached_input_price BIGINT,
  input_price BIGINT,
  output_price BIGINT,
  new_priority INTEGER NOT NULL CHECK (new_priority BETWEEN 0 AND 100),
  PRIMARY KEY (model, provider_id, upstream_model)
);
