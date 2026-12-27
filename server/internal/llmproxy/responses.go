package llmproxy

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// RequestOptions 是请求头里与调度有关的选项，由路由层从契约参数转进来。
type RequestOptions struct {
	// RoundBudgetMs 是客户端带来的本轮剩余预算，单位毫秒，见 roundDeadline。
	RoundBudgetMs *int64
	// SessionID 是客户端为一条讨论生成的稳定标识，见 sessionKey。
	SessionID *string
	// Standard 为真表示这是开放门（/v1/open/*）：请求与响应是标准 OpenAI
	// Responses 形状，不读知新的本轮预算与讨论标识扩展，流式正文原速转发不
	// 经过 stream_pacer，429 只按购买积分口径回答（ADR-0156 决定 3、4）。
	Standard bool
}

// Responses 在来源可替换时由 dispatch 串行尝试。一旦开始流式写回，
// 只有当前来源可以继续这条回答。完整 JSON 和流式事件都按实际交付结算。
func (p *Proxy) Responses(w http.ResponseWriter, r *http.Request, opts RequestOptions) {
	principal := auth.MustPrincipal(r.Context())
	done, ok := p.beginRequest(w, r, principal.UserID, false)
	if !ok {
		return
	}
	defer done()

	req := p.readChatRequest(w, r, opts)
	if req == nil {
		return
	}
	r, day, ok := p.priceRequest(w, r, req.model.Name, req.purpose, req.fields, false)
	if !ok {
		return
	}
	deadline := req.deadline
	if !deadline.IsZero() && !p.now().Before(deadline) {
		writeRoundExpired(w, r)
		return
	}
	ctx := r.Context()
	if req.stream {
		streamCtx, release := streamContext(ctx)
		defer release()
		ctx = streamCtx
	}
	ctx, cancel := p.responseContext(ctx, deadline)
	defer cancel()

	need := requiredCapabilities(req.fields)
	if !modelSupports(req.model, need) {
		httpx.WriteProblem(w, r, http.StatusBadGateway, httpx.CodeUpstreamFailed, capabilityDetail(need))
		return
	}
	session := routingSessionKey(principal.UserID, opts.SessionID, r.Header, req.fields["prompt_cache_key"], req.fields["input"])
	stripClientHints(req.fields)
	plan := attemptPlan{
		model:        req.model,
		session:      session,
		candidates:   p.router.candidates(req.model, session, need),
		reserve:      p.budget(r, principal.UserID, day, req.model),
		waitForWrite: !req.stream,
	}
	defer plan.finishDelivery(false)
	reply, err := p.dispatch(ctx, &plan, req.fields, req.stream, req.output, deadline)
	switch {
	case err != nil:
		p.writeChatError(ctx, w, r, day, err)
	case reply.status < 200 || reply.status >= 300:
		writeUpstreamStatus(w, r, reply.status, reply.retryAfter)
	case req.stream:
		p.deliverStream(ctx, w, r, &plan, &reply, req)
	default:
		// 响应体一直占用实例预算，直到写回结束。
		defer reply.releaseBody()
		plan.writeJSON(r.Context(), w, reply.status, reply.body)
	}
}

// OpenResponses 是开放门的对话入口（ADR-0156 决定 3）：只接受个人 API Key，
// 按标准 OpenAI Responses 协议转发，与应用门共用同一台引擎。它不走知新的本轮
// 预算与讨论标识扩展，流式正文原速转发，额度只使用购买积分。
func (p *Proxy) OpenResponses(w http.ResponseWriter, r *http.Request) {
	if !p.allowOpen(auth.MustPrincipal(r.Context()).KeyID, w, r) {
		return
	}
	p.Responses(w, r, RequestOptions{Standard: true})
}

func (p *Proxy) writeChatError(ctx context.Context, w http.ResponseWriter, r *http.Request, day string, err error) {
	cause := context.Cause(ctx)
	switch {
	case r.Context().Err() != nil:
		return
	case errors.Is(cause, errStreamShutdown):
		httpx.WriteProblem(w, r, http.StatusServiceUnavailable, httpx.CodeUnavailable, "server shutting down")
	case errors.Is(cause, errRoundExpired), errors.Is(err, errRoundExpired):
		writeRoundExpired(w, r)
	case errors.Is(cause, context.DeadlineExceeded), errors.Is(err, context.DeadlineExceeded):
		writeUpstreamTimeout(w, r, p.cfg.StreamTotalTimeout)
	default:
		if p.writeAttemptProblem(w, r, day, KindChat, err) {
			return
		}
		detail := "could not get a valid response from any model source"
		if errors.Is(err, errResponseTooLarge) {
			detail = fmt.Sprintf("provider response exceeds %d bytes", p.cfg.MaxResponseBytes)
		}
		httpx.WriteProblemExtra(w, r, http.StatusBadGateway, httpx.CodeUpstreamFailed, detail,
			map[string]any{"reason": "candidates_exhausted"})
	}
}

// writeRoundExpired 表示这一轮回答的预算已经用完，服务端没有交付任何有效输出。
// 客户端据此进入降级或恢复提示，不再等待这一轮。
func writeRoundExpired(w http.ResponseWriter, r *http.Request) {
	httpx.WriteProblem(w, r, http.StatusGatewayTimeout, httpx.CodeUpstreamFailed,
		"this round's time budget is used up before a model source answered")
}

// writeUpstreamTimeout 表示到点的是服务端的整段时限，客户端本轮预算并没有用完：
// 说明文案不能写成“你的预算用完了”，否则客户端会把服务端的上限当成自己的状态。
func writeUpstreamTimeout(w http.ResponseWriter, r *http.Request, limit time.Duration) {
	detail := "model source did not answer within the server time limit"
	if limit > 0 {
		detail = fmt.Sprintf("model source did not answer within the server time limit of %s", limit)
	}
	httpx.WriteProblem(w, r, http.StatusGatewayTimeout, httpx.CodeUpstreamFailed, detail)
}

// 只在首个有效输出通过检查后写响应头。后续断开、停机或超时都由当前尝试收尾。
func (p *Proxy) deliverStream(reqCtx context.Context, w http.ResponseWriter, r *http.Request, plan *attemptPlan, reply *chatReply, req *chatRequest) {
	adapter := newDSMLAdapter(reply.route, req.fields)
	w.Header().Set("Content-Type", "text/event-stream")
	w.WriteHeader(reply.status)
	var body io.Reader = reply.stream
	if idle := p.cfg.StreamIdleTimeout; idle > 0 {
		streamCtx, stop := context.WithCancelCause(reqCtx)
		defer stop(nil)
		reqCtx = streamCtx
		body = &idleReader{body: body, timeout: idle, cancel: stop}
	}
	if p.cfg.MaxResponseBytes > 0 {
		body = &streamLimit{body: body, left: p.cfg.MaxResponseBytes}
	}
	// forwardStream 负责关闭来源响应体，等待读取协程退出后才返回。
	result, end, streamErr, clientWriteFailed := p.forwardStream(reqCtx, w, body, reply.stream, req.deadline, &reply.stats, adapter, !req.standard)
	outcome := end.outcome()
	outcome.sourceReached = true
	switch {
	case result.terminalDelivered:
		// 客户端收到终止事件就可以关流。此后的断开不改变已交付的结果，
		// 也不影响备用来源接手同一条讨论的后续请求。
		streamErr, clientWriteFailed = nil, false
	case r.Context().Err() != nil || clientWriteFailed:
		outcome = healthOutcome{reason: "客户端已取消请求"}
		result.clientCanceled = true
		result.userStopped = r.Context().Err() == context.Canceled && !clientWriteFailed
	case errors.Is(context.Cause(reqCtx), errStreamShutdown) && end == responseInterrupted:
		outcome = healthOutcome{reason: "服务停机中断回答"}
		result.clientCanceled = true
	case errors.Is(context.Cause(reqCtx), errRoundExpired):
		// 本轮预算在服务端这一侧用完：不是来源的故障，按取消计，不增加失败数。
		outcome = healthOutcome{reason: healthReasonRoundBudget}
		result.clientCanceled = true
	case errors.Is(streamErr, errResponseTooLarge):
		// 实例的响应字节上限到了：来源已经把这段回答生成并转出，是代理自己停下
		// 来的。按没有来源故障结束，不把代理的上限算成来源的毛病、让它进冷却。
		outcome = healthOutcome{reason: "流式响应超过上限", sourceReached: true}
		p.log.Warn("流式响应超过上限",
			slog.String("request_id", httpx.RequestIDFrom(r.Context())),
			slog.String("provider", reply.route.Provider.ID),
			slog.String("upstream_model", reply.route.UpstreamModel),
			slog.Int64("limit_bytes", p.cfg.MaxResponseBytes))
	}
	p.logStream(plan.model.Name, reply.route, &reply.stats, streamResult(reqCtx, end, streamErr, clientWriteFailed))
	if result.delivered.text || result.delivered.tool {
		result.firstMS = reply.firstMS
		if result.firstMS == 0 && !reply.started.IsZero() && !reply.stats.first.IsZero() {
			result.firstMS = max(1, reply.stats.first.Sub(reply.started).Milliseconds())
		}
	}
	result.outputLimited = end == responseOutputLimit
	p.finishAttempt(plan, reply.attempt, result, reply.status, outcome)
}
