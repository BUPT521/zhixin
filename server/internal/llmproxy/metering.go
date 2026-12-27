package llmproxy

import (
	"context"
	"errors"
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

	// 供应商报告的用量和缺报时的估算只用于核对采购支出。
	// 用户积分由 billDelivery 按交付单独决定，失败换路不重复收费。
	usage     Usage
	estimated int64
	// unbilled 标记没有可结算用量的尝试，采购支出仍优先保留供应商凭证。
	unbilled bool
	// outputEstimate 是已处理输出的估算，预留用的输出上限不能替代它。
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
		task = &pricedTask{prices: initialTariff()}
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
			a.recordSupplierCost(model.Kind, route.Route, estimate, &result)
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

// 采购按每次尝试核对。向量拆批时部分批次可能缺报，保留其余凭证并只估算缺少的部分。
func (a *Accounting) recordSupplierCost(kind Kind, route Route, estimate Usage, result *attemptResult) {
	a.CachedReported = result.usage.CachedReported
	su, hasUsage := settledUsage(kind, estimate, result)
	switch {
	case result.notSent:
		a.CostStatus = "zero"
	case result.usage.Total() > 0:
		a.CostStatus = "reported"
		a.ProviderActual, _ = CostMicroYuan(kind, route, result.usage)
		if result.usage.CachedReported && result.usage.Cached > 0 {
			uncached := result.usage
			uncached.Cached = 0
			gross, _ := CostMicroYuan(kind, route, uncached)
			a.CacheSavedMicroYuan = max(0, gross-a.ProviderActual)
		}
		if kind == KindEmbedding && result.estimated > 0 {
			all := result.usage
			all.Input += result.estimated
			a.ProviderActual, _ = CostMicroYuan(kind, route, all)
			a.CostStatus = "estimated"
		}
	case hasUsage:
		a.ProviderActual, _ = CostMicroYuan(kind, route, su)
		a.CostStatus = "estimated"
	case result.unbilled && result.failureScope != "route":
		a.CostStatus = "zero"
	default:
		a.CostStatus = "unknown"
	}
}

// routeUsageEvent 只包含运行统计和路由标识。对账用的尝试明细另由结算流程保存。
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

// settledUsage 同时确定采购用量和统计用的估算值。供应商没有给出凭证时，
// 只采用已处理的输入和输出，不按预留上限估算。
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
