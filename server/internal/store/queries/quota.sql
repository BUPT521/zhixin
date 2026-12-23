-- 模型代理额度的实例日账本与结算（internal/store/schema.sql 的 llm_usage 与
-- llm_instance_usage）。
--
-- 账号当天的共享额度用量、预留与结算，以及按账号调整的每日免费积分都写在这里；
-- 实例账本独立于账号，删号不会减少它（ADR-0036、ADR-0072）。额度与备份是两件事，
-- 这两组查询不放在 backup.sql。
--
-- 参数一律用 sqlc.arg(名字)：同一个名字在一句里出现多次也只绑一次。

-- 账号当天的共享额度用量，额度判定看已结算成本与在途预留之和：同时发起的请求
-- 必须互相看得见，否则各自按旧值通过（ADR-0063、ADR-0071、ADR-0072）。
--
-- 按调用凭据拆成两份：应用门（访问令牌，api_key_id 为空）与开放门（模型代理
-- 密钥，api_key_id 非空）。每日免费额度只冲抵应用门这一份，开放门的用量全部
-- 由购买积分承担（ADR-0156 决定 4）。
-- name: UsedCostMicroYuan :one
SELECT
  COALESCE(SUM(cost_micro_yuan + reserved_micro_yuan) FILTER (WHERE api_key_id = ''), 0)::bigint AS app_micro_yuan,
  COALESCE(SUM(cost_micro_yuan + reserved_micro_yuan) FILTER (WHERE api_key_id <> ''), 0)::bigint AS key_micro_yuan
FROM llm_usage
WHERE user_id = sqlc.arg(user_id) AND day = sqlc.arg(day)::date;

-- 账号当天已经结算的成本微元，核销只按这一份算：在途预留还没有产生实际用量，
-- 算进去会在并发时多扣积分（ADR-0071、ADR-0072）。
-- name: SettledCostMicroYuan :one
SELECT COALESCE(SUM(cost_micro_yuan), 0)::bigint
FROM llm_usage
WHERE user_id = sqlc.arg(user_id) AND day = sqlc.arg(day)::date
  AND (sqlc.arg(kind)::text = '' OR kind = sqlc.arg(kind));

-- 账号当天已经结算的成本微元，按调用凭据拆成应用门与开放门两份；核销与余额
-- 放行用这一份：免费额度只冲抵应用门用量，开放门用量整额由购买积分承担
-- （ADR-0156 决定 4）。用途为空时汇总全部用途。
-- name: SettledCostMicroYuanBySource :one
SELECT
  COALESCE(SUM(cost_micro_yuan) FILTER (WHERE api_key_id = ''), 0)::bigint AS app_micro_yuan,
  COALESCE(SUM(cost_micro_yuan) FILTER (WHERE api_key_id <> ''), 0)::bigint AS key_micro_yuan
FROM llm_usage
WHERE user_id = sqlc.arg(user_id) AND day = sqlc.arg(day)::date
  AND (sqlc.arg(kind)::text = '' OR kind = sqlc.arg(kind));

-- 记一笔在途预留。api_key_id 记录这次调用用的是哪把密钥，用访问令牌时为空字符串；
-- 结算时由 SettleCost 把它转进 cost_micro_yuan。
-- name: AddReservedCostMicroYuan :exec
INSERT INTO llm_usage (user_id, day, kind, api_key_id, reserved_micro_yuan)
VALUES (
  sqlc.arg(user_id), sqlc.arg(day)::date, sqlc.arg(kind),
  sqlc.arg(api_key_id), sqlc.arg(reserved_micro_yuan)::bigint
)
ON CONFLICT (user_id, day, kind, api_key_id)
DO UPDATE SET
  reserved_micro_yuan = llm_usage.reserved_micro_yuan + EXCLUDED.reserved_micro_yuan;

-- 按账号调整的每日免费积分；没有行或者对应列为空时用配置的默认值。
-- name: LLMQuotaOverride :one
SELECT daily_points
FROM llm_quota
WHERE user_id = sqlc.arg(user_id);

-- 管理后台整体替换一个账号的覆盖值；额度与备注都为空时调用方先删除这一行，不写
-- 一条没有意义的记录。updated_at 在更新分支同样推进，页面据此看出最近一次保存。
-- name: UpsertAccountQuota :exec
INSERT INTO llm_quota (user_id, daily_points, note, updated_at)
VALUES (
  sqlc.arg(user_id), sqlc.narg(daily_points),
  sqlc.arg(note), now()
)
ON CONFLICT (user_id) DO UPDATE SET
  daily_points = EXCLUDED.daily_points,
  note = EXCLUDED.note,
  updated_at = now();

-- name: DeleteAccountQuota :exec
DELETE FROM llm_quota
WHERE user_id = sqlc.arg(user_id);

-- 管理后台的账号列表一次读回一页账号的覆盖行，避免逐账号查询。
-- name: AccountQuotasByUsers :many
SELECT user_id, daily_points, note, updated_at
FROM llm_quota
WHERE user_id = ANY(sqlc.arg(user_ids)::text[]);

-- 实例当天已经占用的成本微元。账本行不存在时返回 0，调用方不必区分“没有行”
-- 与“用量为零”。
-- name: InstanceCostMicroYuan :one
SELECT COALESCE(
  (SELECT cost_micro_yuan FROM llm_instance_usage WHERE day = sqlc.arg(day)::date),
  0
)::bigint;

-- 原子预留实例当日免费预算：仅当预留后不超过 limit（limit <= 0 表示不限制）时写入。
-- 并发的不同账号只在这单行上短时竞争行锁，不再需要按天的全局咨询锁。
-- name: ReserveInstanceCostMicroYuan :execrows
INSERT INTO llm_instance_usage (day, cost_micro_yuan)
SELECT sqlc.arg(day)::date, sqlc.arg(delta)::bigint
WHERE sqlc.arg(limit_micro_yuan)::bigint <= 0
   OR sqlc.arg(delta)::bigint <= sqlc.arg(limit_micro_yuan)::bigint
ON CONFLICT (day)
DO UPDATE SET cost_micro_yuan = llm_instance_usage.cost_micro_yuan + EXCLUDED.cost_micro_yuan
WHERE sqlc.arg(limit_micro_yuan)::bigint <= 0
   OR llm_instance_usage.cost_micro_yuan <= sqlc.arg(limit_micro_yuan)::bigint - EXCLUDED.cost_micro_yuan;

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

-- 跨日未核销部分也占用同一钱包。以整积分为单位逐日向上取整，已申请量由余额账本处理。
-- name: HeldPointsOtherDays :one
WITH costs AS (
  SELECT u.day,
    SUM(CASE WHEN u.api_key_id <> '' THEN u.reserved_micro_yuan + u.cost_micro_yuan ELSE 0 END)
    + CASE WHEN sqlc.arg(free_limit)::bigint > 0 THEN GREATEST(0,
       SUM(CASE WHEN u.api_key_id = '' THEN u.reserved_micro_yuan + u.cost_micro_yuan ELSE 0 END)
       - sqlc.arg(free_limit)::bigint) ELSE 0 END AS due
  FROM llm_usage AS u
  WHERE u.user_id = sqlc.arg(user_id) AND u.day <> sqlc.arg(current_day)::date
    AND (EXISTS (SELECT 1 FROM llm_charge_pending p WHERE p.user_id = u.user_id AND p.day = u.day)
      OR EXISTS (SELECT 1 FROM llm_usage r WHERE r.user_id = u.user_id AND r.day = u.day AND r.reserved_micro_yuan > 0))
  GROUP BY u.day
)
SELECT COALESCE(SUM(GREATEST(0, ceil(costs.due / sqlc.arg(per_point)::bigint) - COALESCE(
  (SELECT SUM(c.points) FROM nowpay_charge c WHERE c.user_id = sqlc.arg(user_id) AND c.day = costs.day AND c.status <> 'failed'),0))),0)::bigint AS held
FROM costs;
