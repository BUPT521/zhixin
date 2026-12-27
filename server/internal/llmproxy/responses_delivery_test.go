package llmproxy

import (
	"context"
	"io"
	"math"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
)

func TestRoundBudgetClampsBeforeConvertingToDuration(t *testing.T) {
	now := time.Unix(1, 0)
	p := &Proxy{cfg: config.LLMConfig{RoundBudgetMax: 5 * time.Second}, now: func() time.Time { return now }}
	for ms, want := range map[int64]time.Duration{math.MaxInt64: 5 * time.Second, -1: 0, 123: 123 * time.Millisecond} {
		if got := p.roundDeadline(&ms).Sub(now); got != want {
			t.Errorf("budget %d ms: got %v, want %v", ms, got, want)
		}
	}
}

func TestStreamTimeoutBeforeDelivery(t *testing.T) {
	for _, tc := range []struct {
		name, want string
		headers    bool
		budget     *int64
	}{
		{"server before headers", "server time limit", false, nil},
		{"server before text", "server time limit", true, nil},
		{"round before text", "this round's time budget", true, ptr64(100)},
	} {
		t.Run(tc.name, func(t *testing.T) {
			q := &deliveryQuota{}
			p := newChatUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {
				_, _ = io.Copy(io.Discard, r.Body)
				if tc.headers {
					w.Header().Set("Content-Type", "text/event-stream")
					io.WriteString(w, sseEvent(`{"type":"response.created"}`))
					w.(http.Flusher).Flush()
				}
				select {
				case <-r.Context().Done():
				case <-time.After(2 * time.Second):
				}
			}, func(cfg *config.LLMConfig, _ *ModelRecord) {
				cfg.StreamTotalTimeout = 100 * time.Millisecond
				if tc.budget != nil {
					cfg.StreamTotalTimeout = time.Second
				}
				cfg.FirstOutputTimeout = time.Second
			}, q)
			rec := callResponses(t.Context(), p, `{"model":"chat","input":[],"stream":true}`, RequestOptions{RoundBudgetMs: tc.budget})
			if rec.Code != http.StatusGatewayTimeout || !strings.Contains(rec.Body.String(), tc.want) {
				t.Fatalf("status=%d, body=%s", rec.Code, rec.Body.String())
			}
			if q.receipt.AttemptID == "" || q.settled != 0 {
				t.Fatalf("未交付时应释放预留，实际结算 %d，回执 %+v", q.settled, q.receipt)
			}
		})
	}
}

type shortEventWriter struct{ *httptest.ResponseRecorder }

func (w shortEventWriter) Write(b []byte) (int, error) {
	if strings.Contains(string(b), "response.completed") {
		return w.ResponseRecorder.Write(b[:len(b)-1])
	}
	return w.ResponseRecorder.Write(b)
}

func TestStreamWriteRequiresWholeTerminalEvent(t *testing.T) {
	q := &deliveryQuota{}
	p := newChatUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		io.WriteString(w, firstDelta+sseEvent(`{"type":"response.completed","response":{"usage":{"input_tokens":100,"output_tokens":7}}}`))
	}, func(_ *config.LLMConfig, model *ModelRecord) {
		price := ptr64(1_000_000)
		model.Routes[0].InputPrice = price
		model.Routes[0].OutputPrice = price
	}, q)
	req := httptest.NewRequestWithContext(auth.WithPrincipal(t.Context(), auth.Principal{UserID: "synthetic"}), http.MethodPost, "/v1/llm/responses", strings.NewReader(`{"model":"chat","input":[],"stream":true}`))
	rec := shortEventWriter{httptest.NewRecorder()}
	p.Responses(rec, req, RequestOptions{})
	if rec.Code != http.StatusOK || q.settled != 0 || q.receipt.Outcome != "interrupted" || q.receipt.CostStatus != "reported" || q.receipt.ProviderActual != 107 {
		t.Fatalf("短写后只应保留上游费用，实际结算 %d，回执 %+v", q.settled, q.receipt)
	}
	model, _ := p.router.current().model("chat")
	if v := p.router.health.modelViews(model)[0]; v.route.failures != 0 || v.source.failures != 0 {
		t.Fatalf("下游写入失败不应影响来源健康 %+v", v)
	}
}

func TestStreamStopOnlyBillsDeliveredText(t *testing.T) {
	q := &deliveryQuota{}
	p := newChatUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		io.WriteString(w, firstDelta+sseEvent(`{"type":"response.output_text.delta","delta":"尚未交付"}`)+sseEvent(`{"type":"response.completed"}`))
	}, nil, q)
	ctx, cancel := context.WithCancel(auth.WithPrincipal(t.Context(), auth.Principal{UserID: "synthetic"}))
	defer cancel()
	req := httptest.NewRequestWithContext(ctx, http.MethodPost, "/v1/llm/responses", strings.NewReader(`{"model":"chat","input":[],"stream":true}`))
	rec := cancelOnWrite{httptest.NewRecorder(), cancel}
	p.Responses(rec, req, RequestOptions{})
	if rec.Body.String() != firstDelta || q.settled != 34 || q.receipt.Outcome != "canceled" {
		t.Fatalf("仅首段交付，实际正文 %q、结算 %d、回执 %+v", rec.Body.String(), q.settled, q.receipt)
	}
}

func TestStreamPacingAfterUpstreamEOF(t *testing.T) {
	q := &deliveryQuota{}
	// 48 字的首段使下段等待 200 ms。上游早已写完，队列中等待下发的事件不能被空闲计时器取消。
	reply := sseEvent(`{"type":"response.output_text.delta","delta":"`+strings.Repeat("字", 48)+`"}`) + firstDelta + sseEvent(`{"type":"response.completed"}`)
	p := newChatUnitProxy(t, func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		io.WriteString(w, reply)
	}, func(cfg *config.LLMConfig, _ *ModelRecord) {
		cfg.StreamIdleTimeout = 80 * time.Millisecond
	}, q)
	rec := callResponses(t.Context(), p, `{"model":"chat","input":[],"stream":true}`, RequestOptions{})
	if rec.Body.String() != reply || q.settled != 130 || q.receipt.Outcome != "success" {
		t.Fatalf("上游结束后应完整交付，实际正文 %q、结算 %d、回执 %+v", rec.Body.String(), q.settled, q.receipt)
	}
}

type brokenFlushWriter struct{ *httptest.ResponseRecorder }

func (brokenFlushWriter) FlushError() error { return io.ErrClosedPipe }

// 供应商凭证只决定采购记录。缺报、字段损坏或最后写回失败各有独立结果。
func TestWholeReplySettlement(t *testing.T) {
	const answer = `{"object":"response","status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"答"}]}]`
	const reported = `,"usage":{"input_tokens":100,"output_tokens":7}`
	for _, tc := range []struct {
		name, usage, outcome, cost string
		failure                    string
		units                      int64
	}{
		{"reported", reported, "success", "reported", "", 34},
		{"missing", "", "success", "estimated", "", 34},
		{"malformed usage", `,"usage":{"input_tokens":"unknown"}`, "success", "estimated", "", 34},
		{"downstream closed", reported, "canceled", "reported", "write", 0},
		{"buffer flush failed", reported, "canceled", "reported", "flush", 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			q := &deliveryQuota{}
			upstream := answer + tc.usage + "}"
			p := newChatUnitProxy(t, func(w http.ResponseWriter, _ *http.Request) {
				w.Header().Set("Content-Type", "application/json")
				io.WriteString(w, upstream)
			}, func(cfg *config.LLMConfig, _ *ModelRecord) {
				cfg.MaxResponseBytes = 1024
				cfg.MaxInstanceBytes = 2048
			}, q)
			ctx := auth.WithPrincipal(t.Context(), auth.Principal{UserID: "synthetic"})
			req := httptest.NewRequestWithContext(ctx, http.MethodPost, "/v1/llm/responses", strings.NewReader(`{"model":"chat","input":[]}`))
			rec := httptest.NewRecorder()
			var writer http.ResponseWriter = rec
			switch tc.failure {
			case "flush":
				writer = brokenFlushWriter{rec}
			case "write":
				writer = brokenResponseWriter{rec}
			}
			p.Responses(writer, req, RequestOptions{})
			if rec.Code != http.StatusOK || tc.failure != "write" && rec.Body.String() != upstream ||
				q.settled != tc.units || q.receipt.Outcome != tc.outcome || q.receipt.CostStatus != tc.cost {
				t.Fatalf("状态 %d，实际正文 %s、结算 %d、回执 %+v", rec.Code, rec.Body, q.settled, q.receipt)
			}
			if used := p.mem.inUse(); used != 0 {
				t.Fatalf("响应结束后还有 %d 字节未释放", used)
			}
		})
	}
}

func TestCanceledBeforeJSONWrite(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	rec := httptest.NewRecorder()
	var attempts int
	plan := attemptPlan{pendingDelivery: func(delivered bool) {
		attempts++
		if delivered {
			t.Fatal("写回前已取消的请求不能确认交付")
		}
	}}
	plan.writeJSON(ctx, rec, http.StatusOK, []byte("{}"))
	plan.finishDelivery(false)
	if attempts != 1 || rec.Body.Len() != 0 || rec.Flushed {
		t.Fatalf("预留应只释放一次且无响应，实际结算 %d 次、正文 %q、刷新 %t", attempts, rec.Body, rec.Flushed)
	}
}
