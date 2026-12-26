-- ADR-0182。停服并完成备份后由数据库所有者执行一次。
-- 同一对外模型有不同来源别名时，须先核验均属于同一版本、协议和向量空间。
-- 在同一个会话预先创建下面的临时表并填入经核验的统一版本，再执行本文件。
-- CREATE TEMP TABLE checked_model_versions (model TEXT PRIMARY KEY, version TEXT NOT NULL);
-- INSERT INTO checked_model_versions VALUES ('对外模型名', '确认后的版本');
-- 同组报价冲突时事务会回滚，请在原后台先调整价格或拆分优先级。
BEGIN;
LOCK TABLE llm_provider, llm_model, llm_route, llm_health IN ACCESS EXCLUSIVE MODE;
CREATE TEMP TABLE IF NOT EXISTS checked_model_versions (model TEXT PRIMARY KEY, version TEXT NOT NULL);
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM llm_route GROUP BY model, priority
             HAVING count(DISTINCT (cached_input_price,input_price,output_price)) > 1) THEN
    RAISE EXCEPTION '同一模型的同一优先级存在多个采购价格';
  END IF;
  IF EXISTS (SELECT 1 FROM llm_route r LEFT JOIN checked_model_versions v ON v.model=r.model
             GROUP BY r.model, v.version
             HAVING count(DISTINCT r.upstream_model)>1 AND coalesce(length(trim(v.version)),0) NOT BETWEEN 1 AND 128) THEN
    RAISE EXCEPTION '多来源别名尚未核验，请先填写 checked_model_versions';
  END IF;
END $$;
ALTER TABLE llm_provider
  ADD COLUMN limit_group TEXT NOT NULL DEFAULT '',
  ADD COLUMN max_concurrent INTEGER NOT NULL DEFAULT 0 CHECK (max_concurrent BETWEEN 0 AND 10000),
  ADD COLUMN rpm INTEGER NOT NULL DEFAULT 0 CHECK (rpm BETWEEN 0 AND 10000000),
  ADD COLUMN tpm BIGINT NOT NULL DEFAULT 0 CHECK (tpm BETWEEN 0 AND '1000000000000'::bigint);
ALTER TABLE llm_model ADD COLUMN model_version TEXT NOT NULL DEFAULT '';
UPDATE llm_model m SET model_version=coalesce(
  (SELECT trim(version) FROM checked_model_versions WHERE model=m.name),
  (SELECT min(upstream_model) FROM llm_route WHERE model=m.name), m.name);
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
COMMIT;
