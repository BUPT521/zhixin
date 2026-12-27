-- 由 model_upgrade.sql 在同一个事务中调用。
\set ON_ERROR_STOP on
DO $$
BEGIN
  IF current_setting('zhixin.model_upgrade', true) IS DISTINCT FROM 'running' THEN
    RAISE EXCEPTION '请通过 model_upgrade.sql 同时升级模型路由与计量';
  END IF;
  IF EXISTS (
    SELECT FROM pg_temp.checked_route_priorities p
    LEFT JOIN llm_route r USING (model, provider_id, upstream_model)
    WHERE (r.priority, r.cached_input_price, r.input_price, r.output_price)
          IS DISTINCT FROM (p.old_priority, p.cached_input_price, p.input_price, p.output_price)
  ) THEN
    RAISE EXCEPTION '核准的旧路由、优先级或采购报价与原库不符';
  END IF;
  UPDATE llm_route r SET priority = p.new_priority
  FROM pg_temp.checked_route_priorities p
  WHERE (r.model, r.provider_id, r.upstream_model) = (p.model, p.provider_id, p.upstream_model);

  IF EXISTS (SELECT FROM llm_route GROUP BY model, priority
             HAVING count(DISTINCT (cached_input_price,input_price,output_price)) > 1) THEN
    RAISE EXCEPTION '同一模型的同一优先级存在多个采购价格';
  END IF;
  IF EXISTS (
    SELECT FROM pg_temp.checked_model_versions v LEFT JOIN llm_model m ON m.name = v.model
    WHERE m.name IS NULL OR length(trim(v.version)) NOT BETWEEN 1 AND 128 OR v.version ~ '[[:cntrl:]]'
  ) THEN
    RAISE EXCEPTION 'checked_model_versions 中模型名或版本无效';
  END IF;
  IF EXISTS (SELECT FROM llm_route r LEFT JOIN pg_temp.checked_model_versions v ON v.model=r.model
             WHERE v.model IS NULL GROUP BY r.model HAVING count(DISTINCT r.upstream_model) > 1) THEN
    RAISE EXCEPTION '多来源别名尚未核验，请先填写 checked_model_versions';
  END IF;
END $$;
ALTER TABLE llm_provider
  ADD COLUMN limit_group TEXT NOT NULL DEFAULT '',
  ADD COLUMN max_concurrent INTEGER NOT NULL DEFAULT 0 CHECK (max_concurrent BETWEEN 0 AND 10000),
  ADD COLUMN rpm INTEGER NOT NULL DEFAULT 0 CHECK (rpm BETWEEN 0 AND 10000000),
  ADD COLUMN tpm BIGINT NOT NULL DEFAULT 0 CHECK (tpm BETWEEN 0 AND '1000000000000'::bigint);
ALTER TABLE llm_model ADD COLUMN model_version TEXT NOT NULL DEFAULT '';
-- 只有一个来源名称时沿用该名称。没有路由也没有核准版本的模型保留空值。
UPDATE llm_model m SET model_version = coalesce(
  (SELECT trim(version) FROM pg_temp.checked_model_versions WHERE model = m.name),
  (SELECT DISTINCT upstream_model FROM llm_route WHERE model = m.name), '');
CREATE TABLE llm_route_group (
  model TEXT NOT NULL REFERENCES llm_model(name) ON DELETE CASCADE,
  priority INTEGER NOT NULL CHECK (priority BETWEEN 0 AND 100),
  cached_input_price BIGINT CHECK (cached_input_price >= 0),
  input_price BIGINT CHECK (input_price >= 0),
  output_price BIGINT CHECK (output_price >= 0),
  PRIMARY KEY (model, priority)
);
INSERT INTO llm_route_group (model,priority,cached_input_price,input_price,output_price)
SELECT DISTINCT model,priority,cached_input_price,input_price,output_price FROM llm_route;
ALTER TABLE llm_route
  ADD COLUMN limit_group TEXT NOT NULL DEFAULT '',
  ADD COLUMN max_concurrent INTEGER NOT NULL DEFAULT 0 CHECK (max_concurrent BETWEEN 0 AND 10000),
  ADD COLUMN rpm INTEGER NOT NULL DEFAULT 0 CHECK (rpm BETWEEN 0 AND 10000000),
  ADD COLUMN tpm BIGINT NOT NULL DEFAULT 0 CHECK (tpm BETWEEN 0 AND '1000000000000'::bigint),
  ADD COLUMN context_window INTEGER NOT NULL DEFAULT 0 CHECK (context_window BETWEEN 0 AND 100000000),
  DROP CONSTRAINT llm_route_model_fkey,
  ADD FOREIGN KEY (model,priority) REFERENCES llm_route_group(model,priority) ON DELETE CASCADE,
  DROP COLUMN cached_input_price,
  DROP COLUMN input_price,
  DROP COLUMN output_price;
ALTER TABLE llm_health ADD COLUMN recovered_at TIMESTAMPTZ, ADD COLUMN capacity TEXT NOT NULL DEFAULT '';
