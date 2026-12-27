package llmproxy

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"testing/iotest"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
)

const firstDelta = "data: {\"type\":\"response.output_text.delta\",\"delta\":\"A\",\"sequence_number\":7}\n\n"

// 只使用下游可见的 SSE 和 JSON 字段核对补发事件。
func checkFailure(t *testing.T, body, code, id string) {
	t.Helper()
	payload, ok := strings.CutPrefix(body, "event: response.failed\ndata: ")
	var event struct {
		Type     string
		Sequence int `json:"sequence_number"`
		Response struct {
			ID, Status, Object string
			Error              struct{ Code, Message string }
		}
	}
	if !ok || !strings.HasSuffix(payload, "\n\n") || json.Unmarshal([]byte(payload), &event) != nil ||
		event.Type != "response.failed" || event.Sequence != 8 || event.Response.ID != id ||
		event.Response.Object != "response" || event.Response.Status != "failed" ||
		event.Response.Error.Code != code || event.Response.Error.Message == "" {
		t.Fatalf("unexpected terminal event: %q", body)
	}
}

func TestStreamDisconnect(t *testing.T) {
	prefix := sseEvent(`{"type":"response.created","response":{"id":"resp_test"}}`) + firstDelta
	for _, tail := range []string{"", "event: response.completed\ndata: {\"type\":"} {
		rec := httptest.NewRecorder()
		result, end, _, failed := (&Proxy{}).copyStream(rec, strings.NewReader(prefix+tail))
		rest, ok := strings.CutPrefix(rec.Body.String(), prefix)
		if !ok || failed || result.success || end.outcome().scope != routeFailure {
			t.Fatalf("unexpected stream: %q, end=%v", rec.Body.String(), end)
		}
		checkFailure(t, rest, "upstream_disconnected", "resp_test")
	}
}

func TestStreamKeepsTerminalEvent(t *testing.T) {
	for _, tail := range []string{
		sseEvent("[DONE]"),
		sseEvent(`{"type":"response.failed"}`),
		sseEvent(`{"type":"response.incomplete"}`) + sseEvent("[DONE]"),
		"data: {\"type\":\r\ndata: \"response.completed\"}\r\n\r\n",
		"data: {\"type\":\"response.completed\"}",
	} {
		input := firstDelta + tail
		rec := httptest.NewRecorder()
		_, end, _, failed := (&Proxy{}).copyStream(rec, strings.NewReader(input))
		if failed || end == responseInterrupted || strings.TrimSpace(rec.Body.String()) != strings.TrimSpace(input) {
			t.Fatalf("unexpected stream: %q, end=%v", rec.Body.String(), end)
		}
	}
}

func TestStreamErrorDoesNotBecomeSuccessOrDuplicate(t *testing.T) {
	for _, event := range []string{
		sseEvent(`{"type":"error","message":"provider stopped"}`),
		sseEvent(`{"type":"response.error","error":{"code":"provider_error"}}`),
		sseEvent(`{"error":{"code":"provider_error"}}`),
	} {
		for _, suffix := range []string{"", sseEvent("[DONE]")} {
			input := firstDelta + event + suffix
			rec := httptest.NewRecorder()
			result, end, _, failed := (&Proxy{}).copyStream(rec, strings.NewReader(input))
			if failed || result.success || end != responseFailed || rec.Body.String() != input {
				t.Errorf("上游错误应只交付一次并记为失败，实际状态 %v，正文 %q", end, rec.Body.String())
			}
		}
	}
}

func TestStreamDisconnectAfterCompletion(t *testing.T) {
	input := firstDelta + sseEvent(`{"type":"response.completed","response":{"usage":{"total_tokens":7}}}`)
	rec := httptest.NewRecorder()
	reader := io.MultiReader(strings.NewReader(input), iotest.ErrReader(io.ErrUnexpectedEOF))
	result, end, _, failed := (&Proxy{}).copyStream(rec, reader)
	if failed || !result.success || end != responseCompleted || result.usage.Total() != 7 || rec.Body.String() != input {
		t.Fatalf("完整终止事件写回后断流，实际状态 %v，用量 %+v，正文 %q", end, result, rec.Body.String())
	}
}

// 应用收到终止事件后立即关闭连接。首轮主来源没有正文，备用来源接手，
// 第二轮用户读完首段后主动停止，第三轮仍能继续同一条讨论。
func TestHTTPStreamCloseAfterTerminalAndResume(t *testing.T) {
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	terminal := sseEvent(`{"type":"response.completed","response":{"usage":{"total_tokens":7}}}`)
	primary := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, sseEvent(`{"type":"response.created"}`))
	})
	var calls atomic.Int32
	backup := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, firstDelta)
		if calls.Add(1) != 2 {
			fmt.Fprint(w, terminal)
		}
		w.(http.Flusher).Flush()
		select {
		case <-r.Context().Done():
		case <-ctx.Done():
		}
	})
	env, hits, _ := newPreludeTestServer(t, 2*time.Second, primary, backup)
	user := env.quota.seedAccount(t, "stream-resume")
	session := "same-discussion"
	finished := make(chan struct{}, 1)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		authed := auth.WithPrincipal(r.Context(), auth.Principal{UserID: user})
		env.proxy.Responses(w, r.WithContext(authed), RequestOptions{SessionID: &session})
		finished <- struct{}{}
	}))
	defer srv.Close()
	for i, want := range []string{firstDelta + terminal, firstDelta, firstDelta + terminal} {
		req, err := http.NewRequestWithContext(ctx, http.MethodPost, srv.URL+"/v1/llm/responses", bytes.NewReader(chatBody(true)))
		if err != nil {
			t.Fatal(err)
		}
		resp, err := srv.Client().Do(req)
		if err != nil {
			t.Fatal(err)
		}
		buf := make([]byte, len(want))
		_, err = io.ReadFull(resp.Body, buf)
		resp.Body.Close()
		if err != nil || resp.StatusCode != http.StatusOK || string(buf) != want {
			t.Fatalf("第 %d 轮收到 HTTP %d，正文 %q，错误 %v", i+1, resp.StatusCode, buf, err)
		}
		select {
		case <-finished:
		case <-ctx.Done():
			t.Fatal("客户端关流后服务端没有结束尝试")
		}
	}
	records := env.log.routeUsage(t)
	if hits.Load() != 1 || calls.Load() != 3 || len(records) != 4 {
		t.Fatalf("后两次追问应直接沿用备用来源，主备调用 %d、%d，日志 %+v", hits.Load(), calls.Load(), records)
	}
	for i, want := range []string{"failed", "success", "canceled", "success"} {
		if usageString(t, records[i], "outcome") != want || usageInt(t, records[i], "cost_micro_yuan") != []int64{0, 7, 50, 7}[i] {
			t.Fatalf("第 %d 次尝试结算错误：%+v", i+1, records[i])
		}
	}
	if v := env.proxy.router.health.modelViews(mustModel(t, env))[1]; v.route.failures != 0 || v.source.failures != 0 {
		t.Fatalf("正常结束和主动停止都不应导致上游冷却：%+v", v)
	}
}

func TestHTTPStreamDrain(t *testing.T) {
	for _, mode := range []string{"shutdown", "completed", "disconnect", "before-output"} {
		t.Run(mode, func(t *testing.T) {
			ctx, cancel := context.WithCancel(t.Context())
			defer cancel()
			drain, interrupt := context.WithCancel(ctx)
			defer interrupt()
			ready := make(chan struct{})
			finish := make(chan struct{})
			upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				w.Header().Set("Content-Type", "text/event-stream")
				if mode != "before-output" {
					fmt.Fprint(w, firstDelta)
				}
				w.(http.Flusher).Flush()
				close(ready)
				select {
				case <-finish:
					if mode == "completed" {
						fmt.Fprint(w, sseEvent(`{"type":"response.completed"}`))
					}
				case <-r.Context().Done():
				case <-ctx.Done():
				}
			}))
			defer upstream.Close()
			env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
				putProvider(t, c, box, "p", upstream.URL, "test")
				putModel(t, c, ModelRecord{Name: "m", Kind: KindChat, Routes: []Route{{ProviderID: "p", UpstreamModel: "a"}}})
			})
			user := env.quota.seedAccount(t, "test")
			// 仅限制本轮 HTTP 请求和停机等待，准备测试库不占这 5 秒。
			timer := time.AfterFunc(5*time.Second, cancel)
			defer timer.Stop()
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				reqCtx := auth.WithPrincipal(WithStreamDrain(r.Context(), drain), auth.Principal{UserID: user})
				env.proxy.Responses(w, r.WithContext(reqCtx), RequestOptions{})
			}))
			defer srv.Close()
			req, err := http.NewRequestWithContext(ctx, "POST", srv.URL+"/v1/llm/responses", strings.NewReader(`{"model":"m","input":[],"stream":true}`))
			if err != nil {
				t.Fatal(err)
			}
			if mode == "before-output" {
				go func() {
					select {
					case <-ready:
						interrupt()
					case <-ctx.Done():
					}
				}()
			}
			res, err := srv.Client().Do(req)
			if err != nil {
				t.Fatal(err)
			}
			defer res.Body.Close()
			if mode == "before-output" {
				if res.StatusCode != 503 {
					t.Fatalf("status=%d", res.StatusCode)
				}
				return
			}
			rd := bufio.NewReader(res.Body)
			first := make([]byte, len(firstDelta))
			if _, err := io.ReadFull(rd, first); err != nil || string(first) != firstDelta {
				t.Fatalf("first event %q: %v", first, err)
			}
			stopped := make(chan error, 1)
			if mode != "disconnect" {
				srv.Config.RegisterOnShutdown(func() {
					if mode == "shutdown" {
						time.AfterFunc(30*time.Millisecond, interrupt)
					} else {
						close(finish)
					}
				})
				go func() { stopped <- srv.Config.Shutdown(ctx) }()
			} else {
				close(finish)
			}
			tail, err := io.ReadAll(rd)
			if err != nil {
				t.Fatal(err)
			}
			if mode != "disconnect" {
				if err := <-stopped; err != nil {
					t.Fatal(err)
				}
			}
			m, _ := env.proxy.router.current().model("m")
			health := env.proxy.router.health.modelViews(m)[0]
			switch mode {
			case "shutdown":
				checkFailure(t, string(tail), "server_shutdown", "")
				if health.route.failures != 0 || health.source.failures != 0 {
					t.Fatalf("shutdown affected health: %+v", health)
				}
			case "completed":
				if string(tail) != sseEvent(`{"type":"response.completed"}`) {
					t.Fatalf("unexpected tail %q", tail)
				}
			case "disconnect":
				checkFailure(t, string(tail), "upstream_disconnected", "")
				if health.route.failures != 1 {
					t.Fatalf("disconnect not recorded: %+v", health)
				}
			}
		})
	}
}
