package pg

import (
	"context"

	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
)

// 概览与明细按同一套规则归并任务。概览只读汇总，跳过逐条对账及其路由、核销记录。
func (s *Store) ModelStatistics(ctx context.Context, f llmproxy.ReportFilter) (map[string]any, error) {
	query := taskStatisticsSQL + detailStatisticsSQL
	if f.Summary {
		query = taskStatisticsSQL + dailyStatisticsSQL
	}
	var data map[string]any
	err := s.pool.QueryRow(ctx, query, f.From, f.To, f.Purpose, f.Gate, f.Workload, config.PointUnits).Scan(&data)
	return data, err
}

const taskCountsSQL = `count(*) total,count(*) FILTER (WHERE state='success') complete,
 count(*) FILTER (WHERE state='canceled') canceled,
 count(*) FILTER (WHERE state IN ('pending','step')) pending,
 count(*) FILTER (WHERE state IN ('failed','interrupted','truncated')) failed`

const taskStatisticsSQL = `
WITH a AS MATERIALIZED (
 SELECT *,coalesce(user_id,task_id) owner,
    outcome IN ('failed','interrupted','truncated') failed
 FROM llm_attempt WHERE day BETWEEN $1::text::date AND $2::text::date
 AND ($3='' OR purpose=$3)
 AND ($4='' OR (api_key_id<>'')=($4='key'))
 AND ($5='' OR background=($5='background'))
), by_task AS (
 SELECT owner,api_key_id,task_id,max(purpose) purpose,
 (array_agg(outcome ORDER BY created_at DESC,attempt_id DESC))[1] state,
 (array_agg(failed ORDER BY created_at,attempt_id))[1] first_failed,
 count(distinct (provider_id,route))>1 switched,
 count(distinct price_version)>1 repriced,
 min(day) first_day,min(created_at) started,
 extract(epoch FROM min(created_at+first_token_ms*interval '1 ms') FILTER (WHERE first_token_ms>0 AND outcome IN ('success','truncated','canceled'))-min(created_at))*1000 first_ms,
 bool_or(billed_units>0 AND outcome IN ('failed','interrupted','step')) unearned,
 bool_or(cost_status='unknown' AND settled_at IS NOT NULL) unknown,
 bool_or(outcome='pending' AND created_at<now()-interval '15 minutes') stale
 FROM a GROUP BY owner,api_key_id,task_id
), totals AS (
 SELECT ` + taskCountsSQL + `,
 count(*) FILTER (WHERE first_failed) initial_failures,
 count(*) FILTER (WHERE first_failed AND switched AND state='success') rescued,
 count(*) FILTER (WHERE purpose='grade' AND state='success') graded,
 count(*) FILTER (WHERE purpose='grade') grades,
 count(*) FILTER (WHERE purpose IN ('chat','grade','hint','explain') AND first_ms IS NULL) no_output,
 percentile_cont(0.50) within group (ORDER BY first_ms) p50_ms,
 percentile_cont(0.95) within group (ORDER BY first_ms) p95_ms FROM by_task
), financial AS (
 SELECT coalesce(sum(billed_units),0)/$6::numeric total,coalesce(sum(free_units),0)/$6::numeric free,
 coalesce(sum(billed_units-free_units),0)/$6::numeric paid,
 coalesce(sum(reserved_units) FILTER (WHERE outcome='pending'),0)/$6::numeric reserved,
 coalesce(sum(billed_units) FILTER (WHERE api_key_id<>''),0)/$6::numeric api
 FROM a
), costs AS (
 SELECT count(*) attempts,coalesce(sum(provider_actual),0) total,
 coalesce(sum(cache_saved_micro_yuan),0) cache_saved,
 count(*) FILTER (WHERE settled_at IS NOT NULL AND cost_status<>'unknown') covered,
 count(*) FILTER (WHERE settled_at IS NOT NULL) settled,
 coalesce(sum(provider_actual) FILTER (WHERE failed),0) failed,
 coalesce(sum(provider_actual) FILTER (WHERE attempt_no>1),0) retried,
 coalesce(sum(provider_actual) FILTER (WHERE is_backup),0) standby,
 coalesce(sum(provider_actual) FILTER (WHERE cost_status='reported'),0) reported,
 coalesce(sum(provider_actual) FILTER (WHERE cost_status='estimated'),0) estimated,
 count(*) FILTER (WHERE cost_status='unknown' AND settled_at IS NOT NULL) unknown,
 coalesce(sum(provider_reserved) FILTER (WHERE outcome='pending'),0) reserved
 FROM a
), summary AS (
 SELECT jsonb_build_object('tasks',(SELECT to_jsonb(totals) FROM totals),
  'procurement',(SELECT to_jsonb(costs) FROM costs), 'points',(SELECT to_jsonb(financial) FROM financial)) AS report
)
`

const dailyStatisticsSQL = `
SELECT report || jsonb_build_object('daily',coalesce((
 SELECT jsonb_agg(d ORDER BY day) FROM (
   SELECT first_day::text AS day, ` + taskCountsSQL + `
   FROM by_task GROUP BY first_day
 ) d
),'[]')) FROM summary
`

// 核销按账号和自然日发生，单独汇总，避免随路由尝试重复计算。
const detailStatisticsSQL = `
, steps AS (
 SELECT owner,api_key_id,task_id,step_id,count(*) FILTER(WHERE billed_units>0)>1 duplicate,
 count(distinct reserved_units)>1 AND count(distinct request_hash)=1 changed
 FROM a GROUP BY owner,api_key_id,task_id,step_id
), ordered AS (
 SELECT a.*, row_number() over w AS seq, lag(priority) over w previous_priority,
 lag(failed) over w previous_failed FROM a
 WINDOW w AS (PARTITION BY owner,api_key_id,task_id ORDER BY created_at,attempt_id)
), problems AS (
 SELECT owner,api_key_id,task_id,started,purpose,state,CASE WHEN unearned THEN 'unearned'
 WHEN repriced THEN 'repriced' WHEN duplicate THEN 'duplicate'
 WHEN changed THEN 'reservation' WHEN stale THEN 'stale' WHEN unknown THEN 'unknown' END problem
 FROM by_task JOIN (SELECT owner,api_key_id,task_id,bool_or(duplicate) duplicate,bool_or(changed) changed
 FROM steps GROUP BY owner,api_key_id,task_id) t USING(owner,api_key_id,task_id)
), route_summary AS (
 SELECT model,priority,provider_id,route,count(*) attempts,
 (array_agg(route_weight ORDER BY created_at DESC))[1] AS weight,
 count(*) FILTER (WHERE seq=1) first_attempts,
 count(*) FILTER (WHERE previous_failed AND priority=previous_priority AND attempt_no>1) same_group,
 count(*) FILTER (WHERE previous_failed AND priority<>previous_priority AND attempt_no>1) cross_group,
 count(*) FILTER (WHERE failed) failures,
 count(*) FILTER (WHERE outcome='success') completed,
 count(*) FILTER (WHERE outcome='pending') in_flight,
 count(*) FILTER (WHERE reason='capacity') capacity,
 count(*) FILTER (WHERE reason='latency') latency,
 count(*) FILTER (WHERE reason='recovery_probe') probes,
 count(*) FILTER (WHERE reason='sticky') sticky,
 count(*) FILTER (WHERE reason='failover') failovers,
 count(*) FILTER (WHERE failure_reason='HTTP 429') limited,
 count(*) FILTER (WHERE cached_reported) cache_reports,
 coalesce(sum(input_tokens) FILTER (WHERE cached_reported),0) inputs,
 coalesce(sum(cached_tokens) FILTER (WHERE cached_reported),0) cached,
 count(*) FILTER (WHERE settled_at IS NOT NULL AND cost_status='unknown') unknown,
 coalesce(sum(provider_actual),0) cost,
 percentile_cont(.95) within group (ORDER BY latency_ms) FILTER(WHERE settled_at IS NOT NULL) p95_ms,
 percentile_cont(.95) within group (ORDER BY first_token_ms) FILTER(WHERE first_token_ms>0) first_p95_ms
 FROM ordered GROUP BY model,priority,provider_id,route ORDER BY model,priority,provider_id,route
), payments AS (
 SELECT coalesce(sum(points) FILTER(WHERE status='succeeded'),0) charged,
 coalesce(sum(points) FILTER(WHERE status IN ('pending','processing','abandoned')),0) unsettled,
 coalesce(sum(points) FILTER(WHERE status='waived'),0) waived,
 coalesce(sum(points) FILTER(WHERE status<>'failed'),0) applied
 FROM nowpay_charge WHERE day BETWEEN $1::text::date AND $2::text::date

)
SELECT report || jsonb_build_object(
 'routes',coalesce((SELECT jsonb_agg(route_summary) FROM route_summary),'[]'),
 'payments',(SELECT to_jsonb(payments) FROM payments),
 'anomalies',coalesce((SELECT jsonb_agg(jsonb_build_object(
 'task_id',p.task_id,'started',p.started,'purpose',p.purpose,'state',p.state,'problem',p.problem,
 'attempts',(SELECT jsonb_agg(jsonb_build_object('step',x.step_id,'provider',x.provider_id,
 'route',x.route,'priority',x.priority,'state',x.outcome,'tariff',x.price_version,'quote',x.procurement_version,
 'points',x.billed_units/$6::numeric,'free',x.free_units/$6::numeric,'cost',x.provider_actual,'status',x.cost_status)
 ORDER BY x.created_at) FROM llm_attempt x WHERE coalesce(x.user_id,x.task_id)=p.owner AND x.api_key_id=p.api_key_id AND x.task_id=p.task_id)
 ) ORDER BY p.started DESC) FROM (SELECT * FROM problems WHERE problem IS NOT NULL ORDER BY started DESC LIMIT 50) p),'[]'),
 'failures',coalesce((SELECT jsonb_agg(e) FROM (SELECT failure_scope,failure_reason,count(*) attempts FROM a WHERE failed GROUP BY failure_scope,failure_reason ORDER BY attempts DESC LIMIT 30) e),'[]')) FROM summary
`

var _ llmproxy.StatisticsStore = (*Store)(nil)
var _ llmproxy.SpendingStore = (*Store)(nil)
