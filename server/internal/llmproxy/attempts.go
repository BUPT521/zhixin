package llmproxy

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"

	"github.com/BUPT521/zhixin/server/internal/api"
)

type attemptPlan struct {
	// Health and capacity belong to the provider. Only the account charge waits
	// for the HTTP writer to accept the full non-streaming response.
	waitForWrite    bool
	pendingDelivery func(bool)
	deniedGroups    map[int]bool
	providerRefusal error
	model           *liveModel
	candidates      []liveRoute
	reserve         attemptBudget
	targeted        bool
	trace           *[]api.AdminProbeAttempt
	// session 是这条讨论的调度键；首次尝试失败、后面的来源接住时，按它记住接手的
	// 路由，短时间内同一条讨论继续从那里开始。
	session string
	// background 表示这次请求可以等，只能用没有留给前台的内存与并发名额。
	background       bool
	inputCount       int
	contextTokens    int64
	capacityBusy     bool
	deferredPriority int
	reason           string

	started     int
	skipSources map[string]bool
}

type routeAttempt struct {
	capacity capacityLease
	rt       liveRoute
	lease    routeLease
	settle   finishAttempt
}

func (p *Proxy) beginAttempt(ctx context.Context, plan *attemptPlan, rt liveRoute, estimate Usage) (routeAttempt, bool, error) {
	if err := ctx.Err(); err != nil {
		return routeAttempt{}, false, err
	}
	if plan.skipSources[rt.Provider.ID] || plan.deniedGroups[rt.Priority] {
		return routeAttempt{}, false, nil
	}
	if plan.background && plan.capacityBusy && rt.Priority > plan.deferredPriority {
		return routeAttempt{}, false, nil
	}
	lease, ok := p.router.health.acquire(plan.model, rt, plan.targeted)
	if !ok {
		plan.reason = "health"
		return routeAttempt{}, false, nil
	}
	capacity, ok := p.router.health.reserveCapacity(plan.model, rt, plan.demand(rt, estimate))
	if !ok {
		p.router.health.complete(lease, false, healthOutcome{})
		plan.capacityBusy, plan.deferredPriority, plan.reason = true, rt.Priority, "capacity"
		return routeAttempt{}, false, nil
	}
	if lease.probing() {
		rt.SelectionReason = "recovery_probe"
	} else if plan.started > 0 {
		rt.SelectionReason = "failover"
	} else if plan.reason != "" {
		rt.SelectionReason = plan.reason
	}
	settle, err := plan.reserve.start(rt, estimate, plan.started == 0)
	if err != nil {
		p.releaseCapacity(capacity, true, 0)
		p.router.health.complete(lease, false, healthOutcome{})
		var quota *QuotaExceededError
		if errors.As(err, &quota) && quota.Reason == QuotaReasonProvider {
			// 采购预留跟分组走，未发出时不计为一次尝试，也不影响来源健康。
			plan.providerRefusal = err
			if plan.deniedGroups == nil {
				plan.deniedGroups = make(map[int]bool)
			}
			plan.deniedGroups[rt.Priority] = true
			plan.reason = "procurement"
			return routeAttempt{}, false, nil
		}
		return routeAttempt{}, false, err
	}
	plan.providerRefusal = nil
	if err := ctx.Err(); err != nil {
		p.releaseCapacity(capacity, true, 0)
		p.router.health.complete(lease, false, healthOutcome{})
		settle(attemptResult{notSent: true})
		return routeAttempt{}, false, err
	}
	plan.started++
	return routeAttempt{lease: lease, settle: settle, capacity: capacity, rt: rt}, true, nil
}

func (p *Proxy) attemptsRemain(plan *attemptPlan) bool {
	return p.cfg.MaxAttempts <= 0 || plan.started < p.cfg.MaxAttempts
}

func (p *Proxy) finishAttempt(plan *attemptPlan, attempt routeAttempt, result attemptResult, status int, outcome healthOutcome) {
	p.releaseCapacity(attempt.capacity, result.notSent, result.usage.Total())
	if !result.success && attempt.rt.Provider != nil {
		rt := attempt.rt
		switch status {
		case http.StatusUnauthorized:
			outcome.sharedFailure = rt.Provider.credentialScope
		case http.StatusPaymentRequired:
			if rt.Provider.LimitGroup != "" {
				outcome.sharedFailure = "#provider/" + rt.Provider.LimitGroup
			}
		case http.StatusTooManyRequests:
			if rt.LimitGroup != "" {
				outcome.sharedFailure = "#route/" + rt.LimitGroup
			} else if rt.Provider.LimitGroup != "" {
				outcome.sharedFailure = "#provider/" + rt.Provider.LimitGroup
			}
		}
		if outcome.sharedFailure != "" && outcome.retryAfter == "" {
			outcome.retryAfter = "30"
		}
	}
	p.router.health.complete(attempt.lease, result.success, outcome)
	if result.success && attempt.rt.SelectionReason != "sticky" {
		// 同一讨论优先复用上次成功来源。正常命中不续期，避免一直压住已恢复的主组。
		p.router.rememberTakeover(plan.session, attempt.lease.route.key)
	}
	if outcome.scope == sourceFailure {
		if plan.skipSources == nil {
			plan.skipSources = make(map[string]bool)
		}
		plan.skipSources[attempt.lease.source.key.provider] = true
	}
	if plan.trace != nil {
		key := attempt.lease.route.key
		trace := api.AdminProbeAttempt{
			ProviderId: key.provider, UpstreamModel: key.upstream, Ok: result.success,
			RecoveryProbe: attempt.lease.probing(),
		}
		if status != 0 {
			trace.Status = &status
		}
		if outcome.reason != "" {
			trace.Error = &outcome.reason
		}
		*plan.trace = append(*plan.trace, trace)
	}
	if !result.success {
		result.failureReason = outcome.reason
		switch {
		case outcome.sharedFailure != "":
			result.failureScope = "shared"
		case outcome.scope == sourceFailure:
			result.failureScope = "source"
		case outcome.scope == routeFailure:
			result.failureScope = "route"
		default:
			result.failureScope = "request"
		}
	}
	if plan.waitForWrite && (result.success || result.outputLimited) {
		plan.pendingDelivery = func(delivered bool) {
			if !delivered {
				result.success = false
				result.outputLimited = false
				result.clientCanceled = true
				result.delivered = delivery{}
				result.firstMS = 0
				result.failureScope = "request"
				result.failureReason = "write_failed"
			}
			attempt.settle(result)
		}
		return
	}
	attempt.settle(result)
}

// 两类请求都按候选顺序判断。某组采购预算不足时还可尝试下一组，
// 全部尝试结束后再区分预算不足、无空闲容量和上游失败。
func (plan *attemptPlan) unavailable() error {
	if plan.providerRefusal != nil {
		return plan.providerRefusal
	}
	if plan.started == 0 && plan.capacityBusy {
		return errInstanceBusy
	}
	return nil
}

// 整段回答和合并后的向量都须完整写回才确认交付。处理器在异常退出时
// 仍会调用 finishDelivery(false)，已完成的尝试不会重复结算。
func (plan *attemptPlan) writeJSON(ctx context.Context, w http.ResponseWriter, status int, body []byte) {
	if ctx.Err() != nil {
		plan.finishDelivery(false)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	err := writeAndFlush(w, body)
	plan.finishDelivery(err == nil)
}

// HTTP 和压缩中间件可能先接收全部字节，直到刷新时才发现连接已断开。
// JSON 与流式事件均须写全，并在支持刷新的连接上确认缓冲区未报错。
func writeAndFlush(w http.ResponseWriter, blocks ...[]byte) error {
	for _, block := range blocks {
		n, err := w.Write(block)
		if err != nil {
			return err
		}
		if n != len(block) {
			return io.ErrShortWrite
		}
	}
	err := http.NewResponseController(w).Flush()
	if errors.Is(err, http.ErrNotSupported) {
		return nil
	}
	return err
}

func (plan *attemptPlan) finishDelivery(ok bool) {
	if finish := plan.pendingDelivery; finish != nil {
		plan.pendingDelivery = nil
		finish(ok)
	}
}

// 401 说明这把共用的凭据被上游拒绝，402 说明凭据背后的账户没有余额或额度，
// 两者都会让同一来源的其他路由一起失败，因此按来源级故障处理；其他状态码可能
// 只与这个模型有关，按路由级故障处理。取舍见 ADR-0075。
func httpFailure(status int, retryAfter string) healthOutcome {
	out := healthOutcome{reason: fmt.Sprintf("HTTP %d", status), sourceReached: true}
	switch {
	case status == http.StatusUnauthorized || status == http.StatusPaymentRequired:
		out.scope, out.sourceReached = sourceFailure, false
	case retryable(status):
		out.scope = routeFailure
	}
	if status == http.StatusTooManyRequests || status == http.StatusServiceUnavailable {
		out.retryAfter = retryAfter
	}
	return out
}

type sourceConnectionError struct{ error }

func (e sourceConnectionError) Unwrap() error { return e.error }

// 健康原因里两段跨文件复用的文案：代理的流式收尾、尝试结束与嵌入都会写它们，
// 会进后台探测的 trace.Error，同一件事只维护一份写法。
const (
	healthReasonRoundBudget = "本轮预算用完"
	healthReasonCanceled    = "请求已取消或超时"
)

// 两类停止原因的健康状态是固定的：预算用完按到达来源处理，请求取消不算来源
// 故障。代理收尾与 requestFailure 直接引用，不在每处重写。
var (
	roundBudgetHealth = healthOutcome{reason: healthReasonRoundBudget, sourceReached: true}
	canceledHealth    = healthOutcome{reason: healthReasonCanceled}
)

func requestFailure(ctx context.Context, err error) healthOutcome {
	if ctx.Err() != nil {
		return canceledHealth
	}
	var timeout *firstOutputTimeoutError
	if errors.As(err, &timeout) {
		// 等待响应头的时限由代理设置，连接没建起来也不等于整个来源不可用：按
		// 路由故障处理，与流式门控里的“首个有效输出超时”同一口径。
		return healthOutcome{reason: "首个有效输出超时", scope: routeFailure, sourceReached: timeout.connected}
	}
	var connection sourceConnectionError
	if errors.As(err, &connection) {
		return healthOutcome{reason: "无法连接模型来源", scope: sourceFailure}
	}
	return healthOutcome{reason: "未收到模型响应", scope: routeFailure}
}
