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
-- 任务明细分别保留已承诺的免费量与已授权的购买量。反序结算时同一份免费额度
-- 可能暂时出现在一笔回执和另一笔预留中，取两种分配的较大值，不能累加。
-- name: UsedCostMicroYuan :one
WITH amounts AS (
  SELECT
    COALESCE(SUM(cost_micro_yuan + reserved_micro_yuan) FILTER (WHERE api_key_id = ''), 0)::bigint AS app_micro_yuan,
    COALESCE(SUM(cost_micro_yuan + reserved_micro_yuan) FILTER (WHERE api_key_id <> ''), 0)::bigint AS key_micro_yuan
  FROM llm_usage u
  WHERE u.user_id = sqlc.arg(user_id) AND u.day = sqlc.arg(day)::date
), allocation AS (
  SELECT
    GREATEST(COALESCE(SUM(free_units),0),
             COALESCE(SUM(CASE WHEN outcome='pending' THEN reserved_free
                               ELSE LEAST(billed_units,reserved_free) END),0))::bigint AS app_free,
    COALESCE(SUM(CASE WHEN outcome='pending' THEN reserved_units-reserved_free
                      ELSE billed_units-free_units END),0)::bigint AS app_paid
  FROM llm_attempt a
  WHERE a.user_id = sqlc.arg(user_id) AND a.day = sqlc.arg(day)::date AND a.api_key_id = ''
    AND a.attempt_id <> sqlc.arg(exclude_attempt)::text
)
SELECT amounts.*, allocation.* FROM amounts CROSS JOIN allocation;

-- 账号当天已经结算的积分子单位，核销只按这一份算：在途预留还没有产生实际用量，
-- 算进去会在并发时多扣积分（ADR-0071、ADR-0072）。
-- name: SettledCostMicroYuan :one
SELECT COALESCE(SUM(cost_micro_yuan), 0)::bigint
FROM llm_usage
WHERE user_id = sqlc.arg(user_id) AND day = sqlc.arg(day)::date
  AND (sqlc.arg(kind)::text = '' OR kind = sqlc.arg(kind));

-- 账号当天已经结算的积分子单位，按调用凭据拆成应用门与开放门两份；核销与余额
-- 放行用这一份：免费额度只冲抵应用门用量，开放门用量整额由购买积分承担
-- （ADR-0156 决定 4）。用途为空时汇总全部用途。
-- name: SettledCostMicroYuanBySource :one
WITH amounts AS (
  SELECT
    COALESCE(SUM(cost_micro_yuan) FILTER (WHERE api_key_id = ''), 0)::bigint AS app_micro_yuan,
    COALESCE(SUM(cost_micro_yuan) FILTER (WHERE api_key_id <> ''), 0)::bigint AS key_micro_yuan
  FROM llm_usage u
  WHERE u.user_id = sqlc.arg(user_id) AND u.day = sqlc.arg(day)::date
    AND (sqlc.arg(kind)::text = '' OR u.kind = sqlc.arg(kind))
), allocation AS (
  SELECT
    COALESCE(SUM(free_units),0)::bigint AS app_free,
    COALESCE(SUM(billed_units-free_units),0)::bigint AS app_paid
  FROM llm_attempt a
  WHERE a.user_id = sqlc.arg(user_id) AND a.day = sqlc.arg(day)::date AND a.api_key_id = ''
    AND (sqlc.arg(kind)::text = '' OR a.kind = sqlc.arg(kind))
)
SELECT amounts.*, allocation.* FROM amounts CROSS JOIN allocation;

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

-- 采购费用按自然日单行原子更新，预留超出采购上限时由调用方回滚。
-- name: ProviderUsed :one
SELECT COALESCE((SELECT provider_micro_yuan FROM llm_instance_usage WHERE day = sqlc.arg(day)::date), 0)::bigint;

-- name: AdjustProviderUsage :one
INSERT INTO llm_instance_usage (day, provider_micro_yuan)
VALUES (sqlc.arg(day)::date, GREATEST(sqlc.arg(delta)::bigint, 0))
ON CONFLICT (day) DO UPDATE SET
  provider_micro_yuan = GREATEST(llm_instance_usage.provider_micro_yuan + sqlc.arg(delta)::bigint, 0)
RETURNING provider_micro_yuan;

-- 结算一次预留：把 reserved 从在途预留里扣掉，把 actual 记进已结算积分子单位。行一定
-- 已经由 Reserve 写好，这里仍然用 upsert，重复结算或异常顺序都不会写坏数据；插入
-- 与更新两个分支都把结果限在 0 以上，异常参数也不会留下负用量。行按签发这次调用
-- 的密钥分开记，api_key_id 为空字符串表示访问令牌（ADR-0063）。
--
-- cost_micro_yuan 是已结算积分子单位，reserved_micro_yuan 是预留积分子单位：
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
-- name: HeldPointsOtherDays :many
WITH amounts AS (
  SELECT u.day,
    COALESCE(SUM(u.cost_micro_yuan + u.reserved_micro_yuan) FILTER (WHERE u.api_key_id = ''), 0)::bigint AS app_micro_yuan,
    COALESCE(SUM(u.cost_micro_yuan + u.reserved_micro_yuan) FILTER (WHERE u.api_key_id <> ''), 0)::bigint AS key_micro_yuan
  FROM llm_usage AS u
  WHERE u.user_id = sqlc.arg(user_id)::text AND u.day <> sqlc.arg(current_day)::date
    AND (EXISTS (SELECT 1 FROM llm_charge_pending p WHERE p.user_id = u.user_id AND p.day = u.day)
      OR EXISTS (SELECT 1 FROM llm_usage r WHERE r.user_id = u.user_id AND r.day = u.day AND r.reserved_micro_yuan > 0))
  GROUP BY u.day
)
SELECT amounts.*, allocation.*,
  (COALESCE((SELECT SUM(c.points) FROM nowpay_charge c
    WHERE c.user_id = sqlc.arg(user_id) AND c.day = amounts.day AND c.status <> 'failed'), 0)
   + COALESCE((SELECT g.points + g.waived_points FROM point_grant_spend g
    WHERE g.user_id = sqlc.arg(user_id) AND g.day = amounts.day), 0))::bigint AS applied
FROM amounts CROSS JOIN LATERAL (
  SELECT
    GREATEST(COALESCE(SUM(free_units),0),
             COALESCE(SUM(CASE WHEN outcome='pending' THEN reserved_free
                               ELSE LEAST(billed_units,reserved_free) END),0))::bigint AS app_free,
    COALESCE(SUM(CASE WHEN outcome='pending' THEN reserved_units-reserved_free
                      ELSE billed_units-free_units END),0)::bigint AS app_paid
  FROM llm_attempt a
  WHERE a.user_id = sqlc.arg(user_id) AND a.day = amounts.day AND a.api_key_id = ''
) AS allocation;

-- name: GetSpendingPolicy :one
SELECT * FROM llm_spending_policy WHERE user_id = $1;

-- name: SaveSpendingPolicy :exec
INSERT INTO llm_spending_policy(user_id, mode, daily_paid_limit, background_paid, foreground_reserve, key_limits)
VALUES ($1,$2,$3,$4,$5,$6)
ON CONFLICT (user_id) DO UPDATE SET mode = EXCLUDED.mode, daily_paid_limit = EXCLUDED.daily_paid_limit,
  background_paid = EXCLUDED.background_paid, foreground_reserve = EXCLUDED.foreground_reserve,
  key_limits = EXCLUDED.key_limits;

-- name: ApiKeyUsageUnits :one
SELECT COALESCE(SUM(reserved_micro_yuan + cost_micro_yuan), 0)::bigint
FROM llm_usage WHERE user_id=$1 AND day=$2 AND api_key_id=$3;

-- name: HasAttemptConflict :one
SELECT EXISTS (
 SELECT 1 FROM llm_attempt
 WHERE user_id=sqlc.arg(user_id)::text AND api_key_id=sqlc.arg(api_key_id) AND task_id=sqlc.arg(task_id)
 AND (kind <> sqlc.arg(kind)
      OR (kind='chat' AND (outcome IN ('pending','success') OR billed_units>0))
      OR (step_id=sqlc.arg(step_id) AND (request_hash<>sqlc.arg(request_hash)
          OR outcome IN ('pending','success','step') OR billed_units>0)))
)::boolean;

-- name: StartAttempt :exec
INSERT INTO llm_attempt(attempt_id,user_id,api_key_id,day,task_id,step_id,request_hash,kind,purpose,model,
  provider_id,route,priority,attempt_no,background,price_version,procurement_version,reason,reserved_units,provider_reserved,is_backup,reserved_free,route_weight)
VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,$17,$18,$19,$20,$21,$22,$23);

-- name: FinishAttempt :one
UPDATE llm_attempt SET outcome=sqlc.arg(outcome), cost_status=sqlc.arg(cost_status),
  cache_saved_micro_yuan=sqlc.arg(cache_saved_micro_yuan),
  failure_scope=sqlc.arg(failure_scope), failure_reason=sqlc.arg(failure_reason),
  reason=CASE WHEN sqlc.arg(reason)::text='' THEN reason ELSE sqlc.arg(reason) END,
  billed_units=sqlc.arg(billed_units),free_units=sqlc.arg(free_units),provider_actual=sqlc.arg(provider_actual),
  input_tokens=sqlc.arg(input_tokens),cached_tokens=sqlc.arg(cached_tokens),output_tokens=sqlc.arg(output_tokens),
  cached_reported=sqlc.arg(cached_reported),latency_ms=sqlc.arg(latency_ms),first_token_ms=sqlc.arg(first_token_ms),
  settled_at=clock_timestamp()
WHERE attempt_id=sqlc.arg(attempt_id) AND user_id=sqlc.arg(user_id)::text AND api_key_id=sqlc.arg(api_key_id)
  AND day=sqlc.arg(day) AND kind=sqlc.arg(kind) AND outcome='pending' AND reserved_units=sqlc.arg(reserved_units)
RETURNING provider_reserved,reserved_free;

-- name: RecentTaskReceipts :many
SELECT task_id, (api_key_id<>'')::boolean AS is_key, (array_agg(purpose ORDER BY created_at DESC))[1]::text AS purpose,
       CASE WHEN bool_or(outcome='pending') THEN 'pending' ELSE (array_agg(outcome ORDER BY created_at DESC))[1] END::text AS outcome,
       SUM(billed_units)::bigint AS billed_units, SUM(free_units)::bigint AS free_units,
       MIN(created_at)::timestamptz AS created_at,
       CASE WHEN bool_or(outcome='pending') THEN NULL::timestamptz ELSE MAX(settled_at) END::timestamptz AS settled_at
FROM llm_attempt WHERE user_id=sqlc.arg(user_id)::text
  AND ((sqlc.arg(task_filter)::text='' AND day=sqlc.arg(day)) OR task_id=sqlc.arg(task_filter))
GROUP BY task_id, api_key_id ORDER BY MIN(created_at) DESC, task_id LIMIT 50;

-- name: LimitedKeyCount :one
SELECT COUNT(*)::bigint FROM api_key WHERE user_id = $1 AND revoked_at IS NULL AND id=ANY(sqlc.arg(key_ids)::text[]);

-- name: FailPendingAttempt :one
UPDATE llm_attempt SET outcome='failed', reason='settlement_failed', cost_status='unknown', settled_at=now(),
  provider_actual=sqlc.arg(provider_actual)
WHERE attempt_id=sqlc.arg(attempt_id) AND user_id=sqlc.arg(user_id)::text AND outcome='pending'
RETURNING provider_reserved;

-- name: OtherTaskUnits :one
SELECT COALESCE(SUM(CASE WHEN outcome='pending' THEN reserved_units ELSE billed_units END),0)::bigint
FROM llm_attempt WHERE user_id=sqlc.arg(user_id)::text AND api_key_id=sqlc.arg(api_key_id)
  AND task_id=sqlc.arg(task_id) AND attempt_id<>sqlc.arg(attempt_id);

-- 并发请求可能按相反的顺序结算。先结算的付费请求暂时享受剩余的免费额度，直到
-- 持有免费预留的请求结算。只从期间结算的回执中调回超过其免费预留的部分。
-- 额度调低时即使没有可调回的回执，原请求在预留范围内仍按免费结算。
-- name: RestoreReservedFree :exec
WITH eligible AS (
  SELECT source.attempt_id, source.free_units - source.reserved_free AS excess,
    COALESCE(SUM(source.free_units - source.reserved_free) OVER (ORDER BY source.settled_at DESC, source.attempt_id
      ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0)::bigint AS previous
  FROM llm_attempt source
  JOIN llm_attempt target ON target.attempt_id=sqlc.arg(attempt_id)
  WHERE source.settled_at >= target.created_at AND source.user_id=sqlc.arg(user_id)::text AND source.day=sqlc.arg(day) AND source.api_key_id='' AND source.free_units>source.reserved_free
), moved AS (
  UPDATE llm_attempt a
  SET free_units=a.free_units-LEAST(e.excess, sqlc.arg(needed)::bigint-e.previous)
  FROM eligible e
  WHERE a.attempt_id=e.attempt_id AND e.previous<sqlc.arg(needed)
)
UPDATE llm_attempt target SET free_units=target.free_units+sqlc.arg(needed)::bigint
WHERE target.attempt_id=sqlc.arg(attempt_id);

-- 注销后只保留同一任务内的尝试关系。调用方提供的任务、步骤与密钥编号均不能保留。
-- name: AnonymizeAttempts :exec
WITH tasks AS MATERIALIZED (
  SELECT a.api_key_id, a.task_id, gen_random_uuid()::text AS anonymous_task
  FROM llm_attempt a WHERE a.user_id=sqlc.arg(user_id)::text
  GROUP BY a.api_key_id, a.task_id
), steps AS MATERIALIZED (
  SELECT b.api_key_id, b.task_id, b.step_id, gen_random_uuid()::text AS anonymous_step
  FROM llm_attempt b WHERE b.user_id=sqlc.arg(user_id)::text
  GROUP BY b.api_key_id, b.task_id, b.step_id
)
UPDATE llm_attempt dst SET user_id=NULL, task_id=t.anonymous_task, step_id=s.anonymous_step, request_hash='',
  api_key_id=CASE WHEN dst.api_key_id='' THEN '' ELSE 'key' END,
  outcome=CASE WHEN dst.outcome='pending' THEN 'interrupted' ELSE dst.outcome END,
  settled_at=COALESCE(dst.settled_at,now())
FROM tasks t JOIN steps s ON (s.api_key_id,s.task_id)=(t.api_key_id,t.task_id)
WHERE dst.user_id=sqlc.arg(user_id)::text
  AND (dst.api_key_id,dst.task_id,dst.step_id)=(s.api_key_id,s.task_id,s.step_id);
