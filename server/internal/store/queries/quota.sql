-- 模型代理额度的实例日账本与结算（internal/store/schema.sql 的 llm_usage 与
-- llm_instance_usage）。
--
-- 账号当天的预留行由 backup.sql 的 AddReservedCost 写入；这里补实例预算需要的账本，
-- 以及结算时按预留与实际用量的差额调整同一个行。实例账本独立于账号，删号不会
-- 减少它（ADR-0036、ADR-0072）。
--
-- 参数一律用 sqlc.arg(名字)：同一个名字在一句里出现多次也只绑一次。

-- 实例当天已经占用的成本微元。账本行不存在时返回 0，调用方不必区分“没有行”
-- 与“用量为零”。
-- name: InstanceCostMicroYuan :one
SELECT COALESCE(
  (SELECT cost_micro_yuan FROM llm_instance_usage WHERE day = sqlc.arg(day)::date),
  0
)::bigint;

-- 按差额调整实例当天的账本：预留时记正数，结算时记多退少补。插入与更新两个分支
-- 都把结果限在 0 以上，异常参数也不会留下负用量。
-- name: AddInstanceCostMicroYuan :exec
INSERT INTO llm_instance_usage (day, cost_micro_yuan)
VALUES (sqlc.arg(day)::date, GREATEST(sqlc.arg(delta)::bigint, 0))
ON CONFLICT (day)
DO UPDATE SET cost_micro_yuan = GREATEST(llm_instance_usage.cost_micro_yuan + sqlc.arg(delta)::bigint, 0);

-- 结算一次预留：把 reserved 从在途预留里扣掉，把 actual 记进已结算成本微元。行一定
-- 已经由 Reserve 写好，这里仍然用 upsert，重复结算或异常顺序都不会写坏数据；插入
-- 与更新两个分支都把结果限在 0 以上，异常参数也不会留下负用量。行按签发这次调用
-- 的密钥分开记，api_key_id 为空字符串表示访问令牌（ADR-0063）。
--
-- cost_micro_yuan 是已结算成本微元，reserved_micro_yuan 是在途预留成本微元：
-- 额度判定看两者之和，核销只看 cost_micro_yuan（ADR-0071、ADR-0072）。
-- input_tokens 与 cached_tokens 是上游报告的原始输入量与其中命中缓存的部分，只为
-- 统计命中率，按差额累加。attempts 与 failures 记录这一次尝试与它是否失败：失败的
-- 尝试按 0 结算，成本两列都不增加，要让后台看得见失败就只能靠这两个计数（ADR-0083）。
-- name: SettleCost :exec
INSERT INTO llm_usage (user_id, day, kind, api_key_id, cost_micro_yuan, input_tokens, cached_tokens, attempts, failures)
VALUES (
  sqlc.arg(user_id),
  sqlc.arg(day)::date,
  sqlc.arg(kind),
  sqlc.arg(api_key_id),
  GREATEST(sqlc.arg(actual)::bigint, 0),
  GREATEST(sqlc.arg(input_tokens)::bigint, 0),
  GREATEST(sqlc.arg(cached_tokens)::bigint, 0),
  GREATEST(sqlc.arg(attempts)::bigint, 0),
  GREATEST(sqlc.arg(failures)::bigint, 0)
)
ON CONFLICT (user_id, day, kind, api_key_id)
DO UPDATE SET
  cost_micro_yuan = llm_usage.cost_micro_yuan + EXCLUDED.cost_micro_yuan,
  reserved_micro_yuan = GREATEST(llm_usage.reserved_micro_yuan - sqlc.arg(reserved)::bigint, 0),
  input_tokens = GREATEST(llm_usage.input_tokens + sqlc.arg(input_tokens)::bigint, 0),
  cached_tokens = GREATEST(llm_usage.cached_tokens + sqlc.arg(cached_tokens)::bigint, 0),
  attempts = GREATEST(llm_usage.attempts + sqlc.arg(attempts)::bigint, 0),
  failures = GREATEST(llm_usage.failures + sqlc.arg(failures)::bigint, 0);
