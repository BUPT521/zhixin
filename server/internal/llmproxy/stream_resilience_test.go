package llmproxy

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
)

func TestCopyStreamCancelsDuringPacingWait(t *testing.T) {
	// 首条增量含 48 个字，按 240 字/秒算需要等 200 毫秒才写出第二条增量。
	first := strings.Repeat("字", 48)
	input := "event: response.output_text.delta\n" +
		`data: {"type":"response.output_text.delta","delta":"` + first + `"}` + "\n\n" +
		"event: response.output_text.delta\n" +
		`data: {"type":"response.output_text.delta","delta":"不该写出"}` + "\n\n" +
		"event: response.completed\n" +
		`data: {"type":"response.completed","response":{}}` + "\n\n"

	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	writer := &flushRecorder{header: make(http.Header)}
	go func() {
		time.Sleep(25 * time.Millisecond)
		cancel()
	}()

	start := time.Now()
	p := &Proxy{}
	_, end, streamErr, failed := p.copyStreamContext(ctx, writer, strings.NewReader(input), nil, time.Time{})
	elapsed := time.Since(start)

	if failed || !errors.Is(streamErr, context.Canceled) {
		t.Fatalf("等待期间取消应尽快按取消返回，得到 failed=%v err=%v", failed, streamErr)
	}
	if end != responseInterrupted {
		t.Fatalf("未写完前取消不应标为完成，得到 %v", end)
	}
	if elapsed >= 120*time.Millisecond {
		t.Fatalf("取消应打断节奏等待而不是等满 200 毫秒，实际用了 %v", elapsed)
	}
	body := writer.body.String()
	if !strings.Contains(body, first) || strings.Contains(body, "不该写出") {
		t.Fatalf("取消前已写的正文应保留、取消后的事件不应写出，得到 %q", body)
	}
}

type deadlineWriter struct {
	header       http.Header
	body         bytes.Buffer
	deadline     time.Time
	blockOnWrite atomic.Bool
	firstWritten chan struct{}
	cleared      atomic.Bool
}

func (w *deadlineWriter) Header() http.Header { return w.header }
func (w *deadlineWriter) WriteHeader(int)     {}
func (w *deadlineWriter) Flush()              {}
func (w *deadlineWriter) SetWriteDeadline(t time.Time) error {
	w.deadline = t
	if t.IsZero() {
		w.cleared.Store(true)
	}
	return nil
}
func (w *deadlineWriter) Write(p []byte) (int, error) {
	if !w.blockOnWrite.Load() {
		n, err := w.body.Write(p)
		if w.firstWritten != nil {
			select {
			case <-w.firstWritten:
			default:
				close(w.firstWritten)
			}
		}
		return n, err
	}
	if w.deadline.IsZero() {
		return 0, errors.New("missing write deadline")
	}
	wait := time.Until(w.deadline)
	if wait > 0 {
		time.Sleep(wait)
	}
	return 0, os.ErrDeadlineExceeded
}

type flushDeadlineWriter struct {
	deadlineWriter
	deadlines []time.Time
}

func (w *flushDeadlineWriter) Flush() {
	w.deadlines = append(w.deadlines, w.deadline)
}

func TestStreamFinalFlushHasWriteDeadline(t *testing.T) {
	now := time.Unix(1000, 0)
	deadline := now.Add(time.Second)
	p := &Proxy{cfg: config.LLMConfig{StreamWriteTimeout: 5 * time.Second}, now: func() time.Time { return now }}
	w := &flushDeadlineWriter{}
	_, end, err, failed := p.copyStreamContext(t.Context(), w, strings.NewReader("data: [DONE]\n\n"), nil, deadline)
	if failed || end != responseCompleted || !errors.Is(err, io.EOF) {
		t.Fatalf("end=%v err=%v failed=%v", end, err, failed)
	}
	if len(w.deadlines) != 2 || !w.deadlines[0].Equal(deadline) || !w.deadlines[1].Equal(deadline) {
		t.Fatalf("事件与收尾刷新都应受本轮剩余时间限制，实际期限 %v", w.deadlines)
	}
	if !w.deadline.IsZero() {
		t.Fatalf("收尾后写期限未清除：%v", w.deadline)
	}
}

func TestStreamWriteTimeoutReleasesConcurrencyAndDoesNotCoolRoute(t *testing.T) {
	upstreamClosed := make(chan struct{})
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		flusher := w.(http.Flusher)
		fmt.Fprint(w, sseEvent(`{"type":"response.output_text.delta","delta":"首段"}`))
		fmt.Fprint(w, sseEvent(`{"type":"response.output_text.delta","delta":"堵住客户端"}`))
		flusher.Flush()
		<-r.Context().Done()
		close(upstreamClosed)
	}))
	defer upstream.Close()

	cfg := baseConfig()
	cfg.ConcurrentPerUser = 1
	cfg.StreamWriteTimeout = 40 * time.Millisecond
	env := newTestServer(t, cfg, func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "p", upstream.URL, "k")
		putModel(t, c, ModelRecord{Name: "m", Kind: KindChat, Routes: []Route{
			{ProviderID: "p", UpstreamModel: "a"},
		}})
	})
	writer := &deadlineWriter{
		header:       make(http.Header),
		firstWritten: make(chan struct{}),
	}
	go func() {
		<-writer.firstWritten
		writer.blockOnWrite.Store(true)
	}()

	ctx := auth.WithPrincipal(t.Context(), auth.Principal{UserID: env.quota.seedAccount(t, "slow-client")})
	req := httptest.NewRequestWithContext(ctx, http.MethodPost, "/v1/llm/responses",
		strings.NewReader(`{"model":"m","input":[],"stream":true}`))
	start := time.Now()
	env.proxy.Responses(writer, req, RequestOptions{})
	if elapsed := time.Since(start); elapsed > 500*time.Millisecond {
		t.Fatalf("写期限超时应迅速结束请求，实际用了 %v", elapsed)
	}
	select {
	case <-upstreamClosed:
	case <-time.After(time.Second):
		t.Fatal("写期限超时后应取消并关闭上游连接")
	}
	if !writer.cleared.Load() {
		t.Fatal("写完首段事件后应清除连接写期限")
	}

	// 并发名额应已经归还：同一账号再次发起请求不会被 429 挡住。
	if !env.proxy.acquireConcurrency("slow-client", false) {
		t.Fatal("慢客户端写超时后应立即归还账号并发名额")
	}
	env.proxy.releaseConcurrency("slow-client", false)

	// 慢客户端写出超时属于客户端断开，不应给上游路由累计失败次数。
	m, _ := env.proxy.router.current().model("m")
	if got := env.proxy.router.health.modelViews(m)[0]; got.route.failures != 0 || got.source.failures != 0 {
		t.Fatalf("写超时不应记成上游故障，得到 %+v", got)
	}
	if records := env.log.routeUsage(t); len(records) != 1 ||
		usageString(t, records[0], "outcome") != "canceled" {
		t.Fatalf("写超时应按客户端取消计入用量明细，得到 %+v", records)
	}
}

func TestStreamDecoupledReadResetsIdleDuringPacingWait(t *testing.T) {
	// 读端持续收到来源事件并重置空闲计时，不能因为写端正处于 200ms 节奏等待而被
	// 误判为来源空闲超时。
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		flusher := w.(http.Flusher)
		// 连续发出足够多字数的增量，使写端吃满 200ms 节奏等待；期间来源每 30ms 继续
		// 产出小增量，总耗时约 240ms，大于 110ms 的空闲上限。
		fmt.Fprint(w, sseEvent(`{"type":"response.output_text.delta","delta":"`+strings.Repeat("字", 48)+`"}`))
		flusher.Flush()
		for range 8 {
			time.Sleep(30 * time.Millisecond)
			fmt.Fprint(w, sseEvent(`{"type":"response.output_text.delta","delta":"续"}`))
			flusher.Flush()
		}
		fmt.Fprint(w, sseEvent(`{"type":"response.completed","response":{"usage":{"total_tokens":9}}}`))
		flusher.Flush()
	}))
	defer upstream.Close()

	cfg := baseConfig()
	cfg.StreamIdleTimeout = 110 * time.Millisecond
	env := newTestServer(t, cfg, func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "p", upstream.URL, "k")
		putModel(t, c, ModelRecord{Name: "m", Kind: KindChat, Routes: []Route{
			{ProviderID: "p", UpstreamModel: "a"},
		}})
	})
	ctx := auth.WithPrincipal(t.Context(), auth.Principal{UserID: env.quota.seedAccount(t, "decoupled-idle")})
	req := httptest.NewRequestWithContext(ctx, http.MethodPost, "/v1/llm/responses",
		strings.NewReader(`{"model":"m","input":[],"stream":true}`))
	rec := httptest.NewRecorder()
	env.proxy.Responses(rec, req, RequestOptions{})

	body := rec.Body.String()
	if rec.Code != http.StatusOK || !strings.Contains(body, "response.completed") {
		t.Fatalf("读取与下发解耦后不应在节奏等待期间误触发空闲超时，得到 %d %q", rec.Code, body)
	}
}

func TestStreamQueueBackpressureAndCancel(t *testing.T) {
	pr, pw := io.Pipe()
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()

	// 制造总大小超过 maxStreamQueueBytes 的事件流，并在写端放慢节奏验证背压与取消。
	payload := strings.Repeat("x", 64<<10)
	event := "event: response.created\ndata: {\"type\":\"response.created\",\"p\":\"" + payload + "\"}\n\n"
	var pushed atomic.Int64
	go func() {
		defer pw.Close()
		for range 12 {
			if _, err := io.WriteString(pw, event); err != nil {
				return
			}
			pushed.Add(1)
		}
	}()

	slowWriter := &slowBlockWriter{header: make(http.Header), delay: 40 * time.Millisecond}
	go func() {
		time.Sleep(100 * time.Millisecond)
		cancel()
	}()
	p := &Proxy{}
	_, _, streamErr, failed := p.copyStreamContext(ctx, slowWriter, pr, pr, time.Time{})
	if failed || !errors.Is(streamErr, context.Canceled) {
		t.Fatalf("取消后应干净结束并退出读取协程，得到 failed=%v err=%v", failed, streamErr)
	}
	// 12 条各 64 KiB 超过 256 KiB 队列上限，背压下写端只来得及消费少数几条，读取不会一次全部吞完。
	if pushed.Load() >= 12 {
		t.Fatalf("队列满时应通过背压暂停读取，实际写入端已读完全部 %d 条", pushed.Load())
	}
}

type slowBlockWriter struct {
	header http.Header
	body   bytes.Buffer
	delay  time.Duration
}

func (w *slowBlockWriter) Header() http.Header         { return w.header }
func (w *slowBlockWriter) WriteHeader(int)             {}
func (w *slowBlockWriter) Flush()                      {}
func (w *slowBlockWriter) Write(p []byte) (int, error) { time.Sleep(w.delay); return w.body.Write(p) }

func TestStreamHeartbeatSendsKeepaliveBetweenEvents(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		flusher := w.(http.Flusher)
		fmt.Fprint(w, sseEvent(`{"type":"response.output_text.delta","delta":"前"}`))
		flusher.Flush()
		time.Sleep(85 * time.Millisecond)
		fmt.Fprint(w, sseEvent(`{"type":"response.output_text.delta","delta":"后"}`))
		fmt.Fprint(w, sseEvent(`{"type":"response.completed","response":{"usage":{"total_tokens":11}}}`))
		flusher.Flush()
	}))
	defer upstream.Close()

	cfg := baseConfig()
	cfg.StreamHeartbeatInterval = 30 * time.Millisecond
	env := newTestServer(t, cfg, func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "p", upstream.URL, "k")
		putModel(t, c, ModelRecord{Name: "m", Kind: KindChat, Routes: []Route{
			{ProviderID: "p", UpstreamModel: "a"},
		}})
	})
	ctx := auth.WithPrincipal(t.Context(), auth.Principal{UserID: env.quota.seedAccount(t, "heartbeat-user")})
	req := httptest.NewRequestWithContext(ctx, http.MethodPost, "/v1/llm/responses",
		strings.NewReader(`{"model":"m","input":[],"stream":true}`))
	rec := httptest.NewRecorder()
	env.proxy.Responses(rec, req, RequestOptions{})

	if rec.Code != http.StatusOK {
		t.Fatalf("期望 200，得到 %d %q", rec.Code, rec.Body.String())
	}
	want := sseEvent(`{"type":"response.output_text.delta","delta":"前"}`)
	body := rec.Body.String()
	afterFirst, ok := strings.CutPrefix(body, want)
	if !ok {
		t.Fatalf("首个事件内容被改动：%q", body)
	}
	if !strings.Contains(afterFirst, ": keepalive\n\n") {
		t.Fatalf("等待期间应在事件之间补发注释心跳，得到 %q", body)
	}
	if !strings.Contains(body, sseEvent(`{"type":"response.output_text.delta","delta":"后"}`)) ||
		!strings.Contains(body, `"total_tokens":11`) {
		t.Fatalf("心跳不应影响后续事件与结束事件，得到 %q", body)
	}
	records := env.log.routeUsage(t)
	if len(records) != 1 || usageString(t, records[0], "outcome") != "success" ||
		usageInt(t, records[0], "tokens") != 11 {
		t.Fatalf("心跳不应影响用量结算，得到 %+v", records)
	}
}
