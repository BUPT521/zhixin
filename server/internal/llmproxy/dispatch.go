package llmproxy

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"mime"
	"net/http"
	"time"

	"github.com/BUPT521/zhixin/server/internal/httpx"
)

type chatReply struct {
	started time.Time
	firstMS int64

	stats      streamStats
	route      liveRoute
	status     int
	body       []byte
	stream     io.ReadCloser
	attempt    routeAttempt
	completion responseCompletion
	// retryAfter 是上游最后一次拒绝时给出的等待时长，原样转给客户端。
	retryAfter string
	// release 归还在读取非流式正文时占用的实例预算。正文交回写回方之后才调用，
	// 中间不能提前归还，否则写回期间这块字节没有被计入在途占用。
	release func()
}

// releaseBody 归还非流式正文的实例预算；没有预留或调用方已经归还时为空操作。
func (r *chatReply) releaseBody() {
	if r.release != nil {
		r.release()
		r.release = nil
		r.body = nil
	}
}

// dispatch 只在未交付时换来源。整段回答在写回前归还路由容量，
// 流式回答在结束时归还，用户积分都要等实际交付后才能结算。
func (p *Proxy) dispatch(ctx context.Context, plan *attemptPlan, fields map[string]json.RawMessage, stream bool, output int64, deadline time.Time) (chatReply, error) {
	var lastErr error = errors.New("no usable route")
	var reply chatReply
	// 预留按与客户端相同的口径估算：输入按请求里的文字与图片算，不按请求体
	// 字节数算；输出按常见长度占位。上游预留按未命中缓存估算，用户按有效交付计量。
	estimate := Usage{Input: estimateChatInput(fields), Output: reservedOutput(output)}
	plan.contextTokens = estimate.Input + output
	wait, _ := p.firstOutputBudget(plan, 0, deadline)
	plan.prepareRoutes(p.router, estimate, wait, nil)
	for i, rt := range plan.candidates {
		if !p.attemptsRemain(plan) {
			break
		}
		if err := ctx.Err(); err != nil {
			return reply, err
		}
		if !deadline.IsZero() && !p.now().Before(deadline) {
			return reply, errRoundExpired
		}
		body, err := responsesUpstreamBody(fields, rt, plan.session)
		if err != nil {
			return reply, err
		}
		var firstOutput time.Duration
		var budgetOnly bool
		if stream {
			firstOutput, budgetOnly = p.firstOutputBudget(plan, i, deadline)
		}
		attempt, started, err := p.beginAttempt(ctx, plan, rt, estimate)
		if err != nil {
			return reply, err
		}
		if !started {
			continue
		}
		reply = chatReply{route: rt, attempt: attempt, started: p.now()}
		resp, err := p.attempt(ctx, rt.Provider, upstreamResponsesPath, body, stream, firstOutput, plan.session)
		if err != nil {
			if budgetOnly && errors.Is(err, errFirstOutputTimeout) {
				// 最后一次尝试的首字时限就是这一轮剩下的时间，它到点说明预算用完；
				// 本轮总时限的计时器与首字时限的计时器可能同时到点，谁先触发都按
				// 预算用完结束，不算来源故障，也不让客户端收到 candidates_exhausted。
				p.finishAttemptStopped(plan, attempt, 0, Usage{}, true, roundBudgetHealth)
				return reply, errRoundExpired
			}
			// 响应头之前中断的尝试没有可交付内容，建立连接本身不计费。
			p.finishAttempt(plan, attempt, attemptResult{unbilled: true}, 0, requestFailure(ctx, err))
			if ctx.Err() != nil {
				return reply, ctx.Err()
			}
			lastErr = err
			continue
		}
		reply.status = resp.StatusCode
		if reply.status < 200 || reply.status >= 300 {
			resp.Body.Close()
			reply.retryAfter = resp.Header.Get("Retry-After")
			p.log.Warn("模型来源拒绝了请求",
				slog.String("request_id", httpx.RequestIDFrom(ctx)),
				slog.String("provider", rt.Provider.ID),
				slog.String("upstream_model", rt.UpstreamModel),
				slog.Int("status", reply.status),
			)
			p.finishAttempt(plan, attempt, attemptResult{unbilled: true}, reply.status, httpFailure(reply.status, reply.retryAfter))
			if retryable(reply.status) {
				lastErr = nil
				continue
			}
			return reply, nil
		}

		var retry bool
		if stream {
			retry, lastErr = p.openChatStream(ctx, plan, &reply, resp, firstOutput, deadline)
		} else {
			retry, lastErr = p.readChatJSON(ctx, plan, &reply, resp, fields)
		}
		if !retry {
			return reply, lastErr
		}
	}
	if err := plan.unavailable(); err != nil {
		return reply, err
	}
	return reply, lastErr
}

// 上游可能在首字前返回整段 JSON 或一条失败事件。无论是否能核实采购用量，
// 这些内容都没有交付给用户。retry 只在仍有资格换来源时为真。
func (p *Proxy) openChatStream(ctx context.Context, plan *attemptPlan, reply *chatReply, resp *http.Response, firstOutput time.Duration, deadline time.Time) (retry bool, err error) {
	mediaType, _, mediaErr := mime.ParseMediaType(resp.Header.Get("Content-Type"))
	if mediaErr != nil || mediaType != "text/event-stream" {
		wait := 250 * time.Millisecond
		if firstOutput > 0 {
			wait = min(wait, firstOutput-p.now().Sub(reply.started))
		}
		amount, output := p.discardedUsage(resp.Body, mediaType, wait)
		outcome := healthOutcome{reason: "流式响应类型不可用", scope: routeFailure, sourceReached: true}
		p.finishAttempt(plan, reply.attempt, discardedResult(amount, output), reply.status, outcome)
		return true, errors.New("provider did not return a chat stream")
	}
	if firstOutput <= 0 {
		reply.stream = resp.Body
		return false, nil
	}
	now := p.now()
	wait := firstOutput - now.Sub(reply.started)
	if !deadline.IsZero() {
		wait = min(wait, deadline.Sub(now))
	}
	gate := p.gateFirstOutput(resp.Body, wait, &reply.stats)
	if reason := reply.stats.gateResult(gate); reason != "" {
		p.logStream(plan.model.Name, reply.route, &reply.stats, reason)
	}
	if gate.ready && !gate.timeout {
		reply.stream = &prefixed{head: bytes.NewReader(gate.buf), body: resp.Body}
		elapsed := p.now().Sub(reply.started)
		p.router.observeFirst(plan.model, reply.route, elapsed)
		p.metrics.ObserveLLMFirstOutput(plan.model.Name, reply.route.Provider.ID, elapsed)
		reply.firstMS = max(1, elapsed.Milliseconds())
		return false, nil
	}

	resp.Body.Close()
	switch {
	case gate.timeout:
		if !deadline.IsZero() && !p.now().Before(deadline) {
			p.finishAttemptStopped(plan, reply.attempt, reply.status, Usage{}, true, roundBudgetHealth)
			return false, errRoundExpired
		}
		outcome := healthOutcome{reason: "首个有效输出超时", scope: routeFailure, sourceReached: true}
		p.finishAttempt(plan, reply.attempt, attemptResult{unbilled: true}, reply.status, outcome)
		return true, errors.New("model source did not deliver output in time")
	case gate.err != nil:
		if ctx.Err() != nil {
			p.finishAttemptStopped(plan, reply.attempt, reply.status, Usage{}, false, canceledHealth)
			return false, ctx.Err()
		}
		p.finishAttempt(plan, reply.attempt, attemptResult{unbilled: true}, reply.status, preludeReadFailure(gate.err))
		return true, gate.err
	default:
		result, status, outcome := preludeFailure(gate.failure, resp.Header.Get("Retry-After"))
		p.finishAttempt(plan, reply.attempt, discardedResult(result.usage, 0), reply.status, outcome)
		if status != 0 {
			reply.status, reply.retryAfter = status, outcome.retryAfter
			return true, nil
		}
		return true, errors.New(outcome.reason)
	}
}

func preludeReadFailure(err error) healthOutcome {
	out := healthOutcome{reason: "首个有效输出之前中断", scope: routeFailure, sourceReached: true}
	switch {
	case errors.Is(err, errStreamEventTooLarge), errors.Is(err, errStreamEncoding), errors.Is(err, errPreludeTooLarge):
		out.reason = err.Error()
	case errors.Is(err, errReasoningPreludeTooLarge):
		// 本机扫描上限不影响来源的健康度。
		out.reason, out.scope = errReasoningPreludeTooLarge.Error(), noHealthFailure
	}
	return out
}

// readChatJSON 仅将通过协议和大小检查的完整回答交给写回方。
// 响应体预算随正文转交，任何未交付的尝试由本函数释放。
func (p *Proxy) readChatJSON(ctx context.Context, plan *attemptPlan, reply *chatReply, resp *http.Response, fields map[string]json.RawMessage) (retry bool, err error) {
	mediaType, _, _ := mime.ParseMediaType(resp.Header.Get("Content-Type"))
	if mediaType == "text/html" || mediaType == "application/problem+json" {
		resp.Body.Close()
		outcome := healthOutcome{reason: "响应类型不可用", scope: routeFailure, sourceReached: true}
		p.finishAttempt(plan, reply.attempt, attemptResult{unbilled: true}, reply.status, outcome)
		return true, errors.New("provider did not return a usable response")
	}
	release, reserved := p.mem.reserve(p.cfg.MaxResponseBytes)
	if !reserved {
		resp.Body.Close()
		outcome := healthOutcome{reason: "服务端响应预算不足", sourceReached: true}
		p.finishAttempt(plan, reply.attempt, attemptResult{unbilled: true}, reply.status, outcome)
		return false, errInstanceBusy
	}
	reply.release = release
	reply.body, err = readResponse(resp.Body, p.cfg.MaxResponseBytes)
	resp.Body.Close()
	var response responseObject
	if err == nil {
		response, err = parseResponseObject(reply.body)
	}
	amount := response.usage(KindChat)
	if err != nil {
		reply.releaseBody()
		if ctx.Err() != nil {
			p.finishAttemptStopped(plan, reply.attempt, reply.status, amount, false, canceledHealth)
			return false, ctx.Err()
		}
		outcome := healthOutcome{reason: "聊天响应不可用", scope: routeFailure, sourceReached: true}
		p.finishAttempt(plan, reply.attempt, discardedResult(amount, 0), reply.status, outcome)
		return true, err
	}

	end := responseEnd(response.Status, response.IncompleteDetails)
	outcome := end.outcome()
	outcome.sourceReached = true
	if outcome.scope == routeFailure {
		reply.releaseBody()
		result := discardedResult(amount, estimateResponseOutput(response.Output))
		result.firstMS = max(1, p.now().Sub(reply.started).Milliseconds())
		p.finishAttempt(plan, reply.attempt, result, reply.status, outcome)
		return true, errors.New(outcome.reason)
	}
	if err := p.adaptChatJSON(reply, fields, &response); err != nil {
		reply.releaseBody()
		outcome.reason = "改写后响应超过上限"
		if errors.Is(err, errInstanceBusy) {
			outcome.reason = "服务端响应预算不足"
		}
		p.finishAttempt(plan, reply.attempt, attemptResult{usage: amount, unbilled: true}, reply.status, outcome)
		return false, err
	}
	delivered := newDelivery(ctx)
	delivered.output(response.Output)
	p.finishAttempt(plan, reply.attempt, attemptResult{
		usage: amount, delivered: delivered, outputEstimate: estimateResponseOutput(response.Output),
		success: end == responseCompleted, outputLimited: end == responseOutputLimit,
		firstMS: max(1, p.now().Sub(reply.started).Milliseconds()),
	}, reply.status, outcome)
	reply.completion = end
	return false, nil
}

// 只对确实含有 DSML 的正文申请第二份预算。改写后再按客户端收到的输出核对交付。
func (p *Proxy) adaptChatJSON(reply *chatReply, fields map[string]json.RawMessage, response *responseObject) error {
	adapter := newDSMLAdapter(reply.route, fields)
	if adapter == nil || !adapter.mayRewrite(reply.body) {
		return nil
	}
	release, reserved := p.mem.reserve(p.cfg.MaxResponseBytes)
	if !reserved {
		return errInstanceBusy
	}
	rewritten, err := adapter.responseLimited(reply.body, p.cfg.MaxResponseBytes)
	if err != nil {
		release()
		return err
	}
	normalized, err := parseResponseObject(rewritten)
	if err != nil {
		release()
		return err
	}
	reply.releaseBody()
	reply.body, reply.release = rewritten, release
	*response = normalized
	return nil
}

func discardedResult(usage Usage, outputEstimate int64) attemptResult {
	return attemptResult{usage: usage, outputEstimate: outputEstimate, unbilled: usage.Total() <= 0 && outputEstimate <= 0}
}

// finishAttemptStopped 只在交付前调用。取消或预算用完时，未取得实际用量的尝试记 0。
func (p *Proxy) finishAttemptStopped(plan *attemptPlan, attempt routeAttempt, status int, usage Usage, clientCanceled bool, outcome healthOutcome) {
	p.finishAttempt(plan, attempt, attemptResult{usage: usage, unbilled: usage.Total() <= 0, clientCanceled: clientCanceled}, status, outcome)
}

// discardedUsage 在有限的等待时间内核对误返回的非流式响应。
// 有供应商凭证就采用报告值，凭证缺失时只对有效响应估算输出。
func (p *Proxy) discardedUsage(body io.ReadCloser, mediaType string, wait time.Duration) (Usage, int64) {
	if mediaType != "application/json" || wait <= 0 {
		body.Close()
		return Usage{}, 0
	}
	release, reserved := p.mem.reserve(p.cfg.MaxResponseBytes)
	if !reserved {
		body.Close()
		return Usage{}, 0
	}
	defer release()
	// 来源已违反流式协议，读取结算信息不能一直占用备用路由的首字预算。
	timer := time.AfterFunc(wait, func() { _ = body.Close() })
	b, _ := readResponse(body, p.cfg.MaxResponseBytes)
	if timer.Stop() {
		_ = body.Close()
	}
	response, err := parseResponseObject(b)
	if amount := response.usage(KindChat); amount.Total() > 0 {
		return amount, 0
	}
	if err != nil {
		return Usage{}, 0
	}
	return Usage{}, estimateResponseOutput(response.Output)
}
