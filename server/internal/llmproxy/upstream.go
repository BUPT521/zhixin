package llmproxy

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptrace"
	"strings"
	"sync/atomic"
	"time"

	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// upstreamResponsesPath 是来源侧接收对话请求的路径。来源都是 OpenAI 兼容地址，
// 以 /v1 结尾；管理员在后台配置来源时写的就是这个结尾。
const upstreamResponsesPath = "/responses"

// attempt 向一个来源发一次请求。eventStream 表示这是等待流式事件的聊天请求，
// 请求带上 Accept: text/event-stream；headerTimeout 大于 0 时，响应头必须在这段
// 时间内到达，否则尝试下一条路由。非流式聊天要等整段回答生成完才有响应头，传 0。
//
// session 是这条讨论的调度键，同时作为 OpenCode Go 通道要求的 `x-opencode-session`
// 头发出去：它的网关按这个头把同一会话的请求排到同一个上游，缺这个头直接回 400
// `MissingSessionID`。其余来源忽略这个头，只在地址指向 OpenCode 时才带。
func (p *Proxy) attempt(ctx context.Context, prov *liveProvider, path string, body []byte, eventStream bool, headerTimeout time.Duration, session string) (*http.Response, error) {
	actx, cancel := context.WithCancel(ctx)
	var gotConnection atomic.Bool
	actx = httptrace.WithClientTrace(actx, &httptrace.ClientTrace{
		GotConn: func(httptrace.GotConnInfo) { gotConnection.Store(true) },
	})
	req, err := http.NewRequestWithContext(actx, http.MethodPost, prov.BaseURL+path, bytes.NewReader(body))
	if err != nil {
		cancel()
		return nil, sourceConnectionError{err}
	}
	req.Header.Set("Content-Type", "application/json")
	if prov.APIKey != "" {
		req.Header.Set("Authorization", "Bearer "+prov.APIKey)
	}
	if eventStream {
		req.Header.Set("Accept", "text/event-stream")
	}
	host := strings.ToLower(req.URL.Hostname())
	if path == upstreamResponsesPath && (host == "opencode.ai" || strings.HasSuffix(host, ".opencode.ai")) {
		if session == "" {
			// 后台自测与探活没有讨论标识，用固定值即可：这个头只要求同一个会话内
			// 稳定，否则网关按缺少会话标识拒绝整次请求。
			session = "zhixin-probe"
		}
		req.Header.Set("x-opencode-session", session)
	}
	var timer *time.Timer
	if headerTimeout > 0 {
		timer = time.AfterFunc(headerTimeout, cancel)
	}
	resp, err := p.sendToProvider(req, prov)
	if timer != nil && !timer.Stop() {
		// 期限在 Do 返回前后到点：响应体已经被取消，当作超时。连接是否已经建立
		// 要单独记下，供来源健康判定使用。
		if err == nil {
			resp.Body.Close()
		}
		cancel()
		resp, err = nil, &firstOutputTimeoutError{timeout: headerTimeout, connected: gotConnection.Load()}
	}
	if err != nil {
		cancel()
		var timeout *firstOutputTimeoutError
		if !gotConnection.Load() && !errors.As(err, &timeout) {
			err = sourceConnectionError{err}
		}
		return nil, err
	}
	resp.Body = cancelOnClose{ReadCloser: resp.Body, cancel: cancel}
	return resp, nil
}

type cancelOnClose struct {
	io.ReadCloser
	cancel context.CancelFunc
}

func (c cancelOnClose) Close() error {
	err := c.ReadCloser.Close()
	c.cancel()
	return err
}

// errFirstOutputTimeout 表示等待来源首个有效输出（响应头）的时限到了。这个时限
// 可能取自本轮剩余预算，调用方据此区分来源慢与这一轮没有时间了。
var errFirstOutputTimeout = errors.New("llmproxy: 首个有效输出超时")

// firstOutputTimeoutError 是等待响应头超时的具体错误，带一个“连接是否已经建立”
// 的标记。两种情况都按路由故障归类：时限本身是代理设的，连接没建起来也不能证明
// 整个来源不可用，不能因此跳过同一来源下的其他路由。sourceReached 按连接状态区分。
type firstOutputTimeoutError struct {
	timeout   time.Duration
	connected bool
}

func (e *firstOutputTimeoutError) Error() string {
	return fmt.Sprintf("%v (no response within %s)", errFirstOutputTimeout, e.timeout)
}

func (e *firstOutputTimeoutError) Unwrap() error { return errFirstOutputTimeout }

// errResponseTooLarge 表示上游响应超过配置的字节上限。非流式响应在写响应头之前
// 发现，调用方按 upstream_failed 回 problem，而不是把半截响应交给客户端；流式
// 响应在转发途中发现，调用方结束这次转发，已转出的内容照常交付，但不把到达上限
// 当成来源故障。
var errResponseTooLarge = errors.New("llmproxy: 上游响应过大")

// errInstanceBusy 表示实例的在途字节预算已经用完。发现时还没有写出任何响应内容，
// 调用方按 429 回 problem，客户端稍后重试；这里不排队等待，托管请求本身可能持续
// 几分钟，排队只是把内存压力换成 goroutine 积压。
var errInstanceBusy = errors.New("llmproxy: 实例在途内存预算已用完")

// readResponse 最多读 maxBytes；maxBytes 非正表示不限制。超限时返回
// errResponseTooLarge，不返回部分内容。
func readResponse(body io.Reader, maxBytes int64) ([]byte, error) {
	if maxBytes <= 0 {
		return io.ReadAll(body)
	}
	b, err := io.ReadAll(io.LimitReader(body, maxBytes+1))
	if err != nil {
		return nil, err
	}
	if int64(len(b)) > maxBytes {
		return nil, errResponseTooLarge
	}
	return b, nil
}

// writeUpstreamStatus 把最后一次上游拒绝转给客户端。上游限流单独用
// `rate_limited` 与 `Retry-After` 表示：客户端据此提示稍后重试，与账号当天
// 额度用完（`quota_exceeded`）区分开。
func writeUpstreamStatus(w http.ResponseWriter, r *http.Request, status int, retryAfter string) {
	code, detail := httpx.CodeUpstreamFailed, "model source could not complete the request"
	switch {
	case keyRejected(status) || status < 400:
		status = http.StatusBadGateway
	case status == http.StatusTooManyRequests:
		code, detail = httpx.CodeRateLimited, "model source is temporarily rate limited"
		if retryAfter != "" {
			w.Header().Set("Retry-After", retryAfter)
		}
	}
	httpx.WriteProblem(w, r, status, code, detail)
}

// keyRejected 表示最后一个来源拒绝了服务端的 key。这是服务端的配置问题，
// 提供方的错误体里可能带着打码的 key、组织名与来源侧模型名，不转给客户端。
func keyRejected(status int) bool {
	return status == http.StatusUnauthorized || status == http.StatusForbidden
}

// retryable 报告这个状态码是否换下一个来源再试：限流、服务端错误、key 被拒与
// 上游账户欠费都可能只是这个来源的问题；400、404、422 这类说明请求本身有问题，
// 换来源也一样，直接返回给客户端。402 的含义见 httpFailure 与 ADR-0075。
func retryable(status int) bool {
	return status == http.StatusUnauthorized || status == http.StatusForbidden ||
		status == http.StatusPaymentRequired ||
		status == http.StatusRequestTimeout || status == http.StatusTooManyRequests ||
		status >= 500
}
