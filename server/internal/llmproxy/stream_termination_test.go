package llmproxy

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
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

func TestHTTPStreamDrain(t *testing.T) {
	for _, mode := range []string{"shutdown", "completed", "disconnect", "before-output"} {
		t.Run(mode, func(t *testing.T) {
			ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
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
