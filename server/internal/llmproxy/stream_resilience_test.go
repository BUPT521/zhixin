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
	"testing/synctest"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
)

func TestCopyStreamCancelsDuringPacingWait(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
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
		time.AfterFunc(25*time.Millisecond, cancel)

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
		if elapsed != 25*time.Millisecond {
			t.Fatalf("收到取消时应立即结束节奏等待，实际用了 %v", elapsed)
		}
		body := writer.body.String()
		if !strings.Contains(body, first) || strings.Contains(body, "不该写出") {
			t.Fatalf("取消前已写的正文应保留、取消后的事件不应写出，得到 %q", body)
		}
	})
}

type deadlineWriter struct {
	header               http.Header
	body                 bytes.Buffer
	deadline             time.Time
	blockAfterFirst      bool
	blockedAt, timeLimit time.Time
	cleared              bool
}

func (w *deadlineWriter) Header() http.Header { return w.header }
func (w *deadlineWriter) WriteHeader(int)     {}
func (w *deadlineWriter) Flush()              {}
func (w *deadlineWriter) SetWriteDeadline(t time.Time) error {
	w.deadline = t
	if t.IsZero() {
		w.cleared = true
	}
	return nil
}
func (w *deadlineWriter) Write(p []byte) (int, error) {
	if !w.blockAfterFirst || w.body.Len() == 0 {
		return w.body.Write(p)
	}
	w.blockedAt, w.timeLimit = time.Now(), w.deadline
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
	upstreamClosed := make(chan time.Time, 1)
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		flusher := w.(http.Flusher)
		fmt.Fprint(w, sseEvent(`{"type":"response.output_text.delta","delta":"首段"}`))
		fmt.Fprint(w, sseEvent(`{"type":"response.output_text.delta","delta":"堵住客户端"}`))
		flusher.Flush()
		<-r.Context().Done()
		upstreamClosed <- time.Now()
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
	// 在第二次写入时同步进入阻塞，避免依赖额外协程恰好在两次写入之间获调度。
	writer := &deadlineWriter{header: make(http.Header), blockAfterFirst: true}

	ctx := auth.WithPrincipal(t.Context(), auth.Principal{UserID: env.quota.seedAccount(t, "slow-client")})
	req := httptest.NewRequestWithContext(ctx, http.MethodPost, "/v1/llm/responses",
		strings.NewReader(`{"model":"m","input":[],"stream":true}`))
	env.proxy.Responses(writer, req, RequestOptions{})
	if writer.blockedAt.IsZero() || writer.timeLimit.IsZero() {
		t.Fatal("没有触发第二次写入阻塞")
	}
	// 计时范围是写入阻塞到上游断开，排除数据库预留、结算和请求建连时间。
	select {
	case closed := <-upstreamClosed:
		if elapsed := closed.Sub(writer.blockedAt); closed.Before(writer.timeLimit) || elapsed > 500*time.Millisecond {
			t.Fatalf("写期限超时应迅速关闭上游，实际用了 %v", elapsed)
		}
	case <-time.After(time.Second):
		t.Fatal("写期限超时后应取消并关闭上游连接")
	}
	if !writer.cleared {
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

// 仅用管道模拟上游持续到达的字节，首字检查、流式转发和结算均走真实处理器。
// 虚拟时钟保证 30ms 的事件间隔不受本机调度延迟影响。
func TestStreamDecoupledReadResetsIdleDuringPacingWait(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		q := &deliveryQuota{}
		p := newChatUnitProxyAt(t, "http://stream.invalid", func(cfg *config.LLMConfig, _ *ModelRecord) {
			cfg.StreamIdleTimeout = 110 * time.Millisecond
		}, q)
		first := sseEvent(`{"type":"response.output_text.delta","delta":"` + strings.Repeat("字", 48) + `"}`)
		next := sseEvent(`{"type":"response.output_text.delta","delta":"续"}`)
		end := sseEvent(`{"type":"response.completed","response":{"usage":{"total_tokens":9}}}`)
		p.client.Transport = testRoundTripper(func(r *http.Request) (*http.Response, error) {
			_ = r.Body.Close()
			rd, wr := io.Pipe()
			go func() {
				defer wr.Close()
				io.WriteString(wr, first)
				for range 8 {
					time.Sleep(30 * time.Millisecond)
					io.WriteString(wr, next)
				}
				io.WriteString(wr, end)
			}()
			return &http.Response{StatusCode: http.StatusOK, Header: http.Header{"Content-Type": {"text/event-stream"}}, Body: rd}, nil
		})
		rec := callResponses(t.Context(), p, `{"model":"chat","input":[],"stream":true}`, RequestOptions{})
		want := first + strings.Repeat(next, 8) + end
		if rec.Code != http.StatusOK || rec.Body.String() != want || q.receipt.Outcome != "success" {
			t.Fatalf("节奏等待不应触发空闲超时，得到 %d %q %+v", rec.Code, rec.Body, q.receipt)
		}
	})
}

func TestStreamQueueBackpressureAndCancel(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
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
		time.AfterFunc(100*time.Millisecond, cancel)
		p := &Proxy{}
		_, _, streamErr, failed := p.copyStreamContext(ctx, slowWriter, pr, pr, time.Time{})
		if failed || !errors.Is(streamErr, context.Canceled) {
			t.Fatalf("取消后应干净结束并退出读取协程，得到 failed=%v err=%v", failed, streamErr)
		}
		// 12 条各 64 KiB 超过 256 KiB 队列上限，背压下写端只来得及消费少数几条，读取不会一次全部吞完。
		if pushed.Load() >= 12 {
			t.Fatalf("队列满时应通过背压暂停读取，实际写入端已读完全部 %d 条", pushed.Load())
		}
	})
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
