package llmproxy

import (
	"context"
	"errors"
	"github.com/BUPT521/zhixin/server/internal/api"
	"log/slog"
	"net/http"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

type attemptResult struct {
	failureScope, failureReason string
	delivered                   delivery
	firstMS                     int64
	userStopped                 bool

	// usage 是来源报告的原始用量，额度结算、账号统计与路由统计都从这里取数。
	// 没有来源用量时它为零值，结算改按估算；是否按 0 结算由 unbilled 决定。
	usage Usage
	// estimated 是没有拿到上游用量时的估算 token 数，由 settledUsage 补齐。
	// 嵌入按批次估算，只进统计。聊天失败且交付前没有取得用量时同样只进统计。
	estimated int64
	// unbilled 表示这次尝试不向账号结算：请求没有发出、连接都没有建立，来源
	// 明确拒绝（非 2xx），或者首个有效输出交付前中断且没有可核对的上游用量。
	// 来源回了带 usage 或能解析成响应对象的整段响应时
	// 按用量的口径结算，不记 0（ADR-0070）；嵌入只要没有一批带回 usage 就按这条
	// 记 0，估算的输入只进统计（ADR-0084）。
	unbilled bool
	// outputEstimate 是已经转给客户端的输出 token 估算；没有 usage 时按它加
	// 输入估算结算，不沿用预留量。
	outputEstimate int64

	success        bool
	notSent        bool
	outputLimited  bool
	clientCanceled bool
	// 只在有效输出与终止事件都成功写回后设置，随后的关流不再计作主动停止。
	terminalDelivered bool
}

type finishAttempt func(attemptResult)

// attemptBudget reserves quota and supplies a completion function for a route.
// A nil budget is used for admin probes.
type attemptBudget func(liveRoute, Usage, bool) (finishAttempt, error)

func (budget attemptBudget) start(route liveRoute, estimate Usage, first bool) (finishAttempt, error) {
	if budget == nil {
		return func(attemptResult) {}, nil
	}
	return budget(route, estimate, first)
}

var errRouteMissingPrice = errors.New("model route has no unit price")

type quotaReservationError struct{ cause error }

func (e quotaReservationError) Error() string { return e.cause.Error() }
func (e quotaReservationError) Unwrap() error { return e.cause }

func (p *Proxy) budget(r *http.Request, userID, day string, model *liveModel) attemptBudget {
	// 用量记到这次调用所用的模型代理密钥上；用访问令牌时编号为空字符串。
	keyID := auth.MustPrincipal(r.Context()).KeyID
	task, _ := r.Context().Value(priceKey{}).(*pricedTask)
	if task == nil {
		task = &pricedTask{prices: api.UserTariff{InputPoints: 500, OutputPoints: 1000, EmbeddingPoints: 50}}
	}
	return func(route liveRoute, estimate Usage, first bool) (finishAttempt, error) {
		supplier, priced := reserveCostMicroYuan(model.Kind, route.Route, estimate)
		if !priced {
			return nil, quotaReservationError{cause: errRouteMissingPrice}
		}
		want := customerUnits(task.prices, model.Kind, estimate.Input, estimate.Output)
		task.quoted = want
		a := task.Accounting
		for _, other := range model.Live {
			if other.Priority < route.Priority {
				a.IsBackup = true
				break
			}
		}
		a.ProviderReserved = supplier
		a.ProviderID = route.ProviderID
		a.Route = route.UpstreamModel
		a.Priority = route.Priority
		a.RouteWeight = route.Weight
		a.AttemptNo = task.attempts + 1
		a.Reason = route.SelectionReason
		a.ProcurementVersion = route.ModelUpdatedAt.UTC().Format(time.RFC3339Nano)
		ctx := WithReservation(r.Context())
		a.AttemptID = ReservationID(ctx)
		attemptRequest := r.WithContext(WithAccounting(ctx, a))
		reserved, err := p.quota.Reserve(attemptRequest.Context(), userID, day, model.Kind, keyID, want)
		if err != nil {
			return nil, quotaReservationError{cause: err}
		}
		task.attempts++
		start := time.Now()
		return func(result attemptResult) {
			var attempt SettleAttempt
			if !result.notSent {
				attempt = attemptOf(!result.success)
			}
			a.FailureScope = result.failureScope
			a.FailureReason = result.failureReason
			a.LatencyMS = time.Since(start).Milliseconds()
			a.FirstTokenMS = result.firstMS
			a.CachedReported = result.usage.CachedReported
			su, hasUsage := settledUsage(model.Kind, estimate, &result)
			switch {
			case result.notSent:
				a.CostStatus = "zero"
			case result.usage.Total() > 0:
				a.CostStatus = "reported"
				a.ProviderActual, _ = CostMicroYuan(model.Kind, route.Route, result.usage)
				if result.usage.CachedReported && result.usage.Cached > 0 {
					uncached := result.usage
					uncached.Cached = 0
					gross, _ := CostMicroYuan(model.Kind, route.Route, uncached)
					a.CacheSavedMicroYuan = max(0, gross-a.ProviderActual)
				}
				if model.Kind == KindEmbedding && result.estimated > 0 {
					// Only some chunks reported their tokens. Keep that cost and estimate the rest.
					all := result.usage
					all.Input += result.estimated
					a.ProviderActual, _ = CostMicroYuan(model.Kind, route.Route, all)
					a.CostStatus = "estimated"
				}
			case hasUsage:
				a.ProviderActual, _ = CostMicroYuan(model.Kind, route.Route, su)
				a.CostStatus = "estimated"
			case result.unbilled && result.failureScope != "route":
				a.CostStatus = "zero"
			default:
				a.CostStatus = "unknown"
			}
			var actual int64
			a.Outcome, actual = billDelivery(model.Kind, a, keyID != "", estimate, result, task)
			attemptRequest = attemptRequest.WithContext(WithAccounting(ctx, a))
			if err := p.settle(attemptRequest, userID, day, model.Kind, keyID, reserved, actual, result.usage, attempt); err != nil {
				p.logSettlementFailure(attemptRequest.Context(), userID, day, model.Kind, keyID, reserved, actual, err)
			}
			if result.notSent {
				return
			}
			canceled := result.clientCanceled || (!result.terminalDelivered && r.Context().Err() != nil)
			p.logRouteUsage(r.Context(), routeUsageEvent{
				day: day, kind: model.Kind, model: model.Name,
				providerID: route.ProviderID, upstreamModel: route.UpstreamModel,
				first: first, canceled: canceled, costMicroYuan: a.ProviderActual, result: result,
			})
		}, nil
	}
}

// routeUsageEvent 是一次路由尝试的用量与结果，只写成一条结构化日志，不落库
// （ADR-0156 决定 2）。字段与原来的 llm_route_usage 列一一对应：来源、模型、
// 用途、token 量、成本与这次尝试的结果。
type routeUsageEvent struct {
	day           string
	kind          Kind
	model         string
	providerID    string
	upstreamModel string
	first         bool
	canceled      bool
	costMicroYuan int64
	result        attemptResult
}

// logRouteUsage 把一次尝试写成一条结构化日志。token 量与成本按原来的口径取值：
// 有来源用量时记上游报告的合计，没有时记估算；估算量单独一列，按 0 结算的尝试
// 也留得下原本的量。
func (p *Proxy) logRouteUsage(ctx context.Context, ev routeUsageEvent) {
	tokens, estimated := routeAttemptTokens(ev.result)
	outcome := "success"
	switch {
	case !ev.result.success && ev.result.outputLimited:
		outcome = "truncated"
	case !ev.result.success && ev.canceled:
		outcome = "canceled"
	case !ev.result.success:
		outcome = "failed"
	}
	p.metrics.IncLLMAttempt(string(ev.kind), outcome, ev.first)
	p.metrics.AddLLMCostMicroYuan(string(ev.kind), ev.costMicroYuan)
	p.log.Info("llm route usage",
		slog.String("request_id", httpx.RequestIDFrom(ctx)),
		slog.String("day", ev.day),
		slog.String("kind", string(ev.kind)),
		slog.String("model", ev.model),
		slog.String("provider_id", ev.providerID),
		slog.String("upstream_model", ev.upstreamModel),
		slog.Bool("first_attempt", ev.first),
		slog.String("outcome", outcome),
		slog.Bool("unbilled", ev.result.unbilled),
		slog.Int64("tokens", tokens),
		slog.Int64("estimated_tokens", estimated),
		slog.Int64("input_tokens", ev.result.usage.Input),
		slog.Int64("cached_tokens", ev.result.usage.Cached),
		slog.Bool("cached_reported", ev.result.usage.CachedReported),
		slog.Int64("cost_micro_yuan", ev.costMicroYuan))
}

// routeAttemptTokens 返回这次尝试要记的 token 合计与估算量。来源报告了用量时
// 两者各按报告值与估算值；上游拒绝或没有带回用量时合计记 0，估算量照样记下；
// 没有来源用量但按估算结算时两者是同一个数。
func routeAttemptTokens(result attemptResult) (tokens, estimated int64) {
	estimated = result.estimated
	switch {
	case result.unbilled:
		return 0, estimated
	case result.usage.Total() > 0:
		return result.usage.Total(), estimated
	default:
		return estimated, estimated
	}
}

// settledUsage 返回一次尝试应当结算的原始用量，并把估算列要记的原始 token
// 写回 result.estimated。有 usage 就按 usage；没有 usage 时按输入估算与已经转出
// 的输出估算结算，确定没有产生上游费用的失败记 0，不再沿用预留量。
//
// 估算列与结算在同一处得出：来源没有报告用量时两边是同一份数字，嵌入按批次算过
// 一部分的沿用那一部分。后台因此分得清哪一笔按估算记账、哪一笔有来源用量。
func settledUsage(kind Kind, estimate Usage, result *attemptResult) (Usage, bool) {
	if result.estimated <= 0 {
		result.estimated = estimatedTokens(estimate, *result)
	}
	switch {
	case result.notSent:
		return Usage{}, false
	case kind == KindEmbedding && result.success && result.usage.Total() == 0:
		return Usage{Input: estimate.Input}, true
	case result.unbilled:
		return Usage{}, false
	case result.usage.Total() > 0:
		return result.usage, true
	case kind == KindEmbedding:
		return Usage{Input: result.estimated}, result.estimated > 0 && result.success
	case result.outputEstimate > 0:
		return Usage{Input: estimate.Input, Output: result.outputEstimate}, true
	default:
		return Usage{Input: estimate.Input}, true
	}
}

// estimatedTokens 返回一次尝试按输入与已转出输出估算的原始 token 数：来源报告了
// 用量，或者请求根本没有发出时返回 0，其余情况就是结算用的那份估算。嵌入按批次
// 已经算过一部分时由嵌入自己写进 result.estimated，不经过这里。
func estimatedTokens(estimate Usage, result attemptResult) int64 {
	if result.notSent || result.usage.Total() > 0 {
		return 0
	}
	return estimate.Input + result.outputEstimate
}

// 同一请求可能换来源重试，预留编号用于区分各次结算。仅用请求与预留编号定位待核对记录。
func (p *Proxy) logSettlementFailure(ctx context.Context, userID, day string, kind Kind, keyID string, reserved, actual int64, err error) {
	p.log.Error("settle llm usage",
		slog.String("request_id", httpx.RequestIDFrom(ctx)),
		slog.String("reservation_id", ReservationID(ctx)),

		slog.String("day", day),
		slog.String("kind", string(kind)),
		slog.Bool("personal_api", keyID != ""),
		slog.Int64("reserved_units", reserved),
		slog.Int64("billed_units", actual),
		slog.String("error", err.Error()))
}

// settle 即使客户端断开也结算本次预留。reserved 与 actual 都以最小积分单位计，
// usage 是来源报告的原始用量，只用于统计缓存命中，不参与扣减；attempt 是这次
// 尝试与它是否失败，只进 llm_usage 的尝试统计，让后台看得见按 0 结算的调用。
//
// 返回的错误由调用方记日志，不能就地丢掉：reserved_micro_yuan 只有结算会减，一次失败
// 就留下这笔预留一直占着当天的额度，所以失败时额度实现要退回预留或者留下一条待补
// 偿记录（ADR-0086）。
func (p *Proxy) settle(r *http.Request, userID, day string, kind Kind, keyID string, reserved, actual int64, usage Usage, attempt SettleAttempt) error {
	ctx, cancel := context.WithTimeout(context.WithoutCancel(r.Context()), 5*time.Second)
	defer cancel()
	return p.quota.Settle(ctx, userID, day, kind, keyID, reserved, actual, usage, attempt)
}
