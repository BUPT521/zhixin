package llmproxy

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
)

func newChatUnitProxy(t *testing.T, handler http.HandlerFunc, tweak func(*config.LLMConfig, *ModelRecord), quota Quota) *Proxy {
	t.Helper()
	srv := httptest.NewServer(handler)
	t.Cleanup(srv.Close)
	return newChatUnitProxyAt(t, srv.URL, tweak, quota)
}

func newChatUnitProxyAt(t *testing.T, endpoint string, tweak func(*config.LLMConfig, *ModelRecord), quota Quota) *Proxy {
	t.Helper()
	log := slog.New(slog.NewJSONHandler(io.Discard, nil))
	price := int64(100)
	model := ModelRecord{
		Name: "chat", Kind: KindChat, Enabled: true,
		Routes: []Route{{
			ProviderID: "p1", UpstreamModel: "m1", Enabled: true,
			SupportsTools: true, SupportsImages: true,
			InputPrice: &price, CachedInputPrice: &price, OutputPrice: &price,
		}},
	}
	cfg := baseConfig()
	cfg.MicroYuanPerPoint = 100
	cfg.StreamTotalTimeout = 0
	if tweak != nil {
		tweak(&cfg, &model)
	}
	cat := &failingReloadCatalog{
		providers: []ProviderRecord{{ID: "p1", BaseURL: endpoint, Enabled: true}},
		models:    []ModelRecord{model},
	}
	r := NewRouter(cat, nil, log)
	if err := r.Reload(t.Context()); err != nil {
		t.Fatal(err)
	}
	return NewRoutedHandler(cfg, r, quota, nil, time.UTC, log)
}

func callResponses(ctx context.Context, p *Proxy, body string, opts RequestOptions) *httptest.ResponseRecorder {
	r := httptest.NewRequest(http.MethodPost, "/v1/llm/responses", strings.NewReader(body))
	r.Header.Set("Content-Type", "application/json")
	r = r.WithContext(auth.WithPrincipal(ctx, auth.Principal{UserID: "u1"}))
	rec := httptest.NewRecorder()
	p.Responses(rec, r, opts)
	return rec
}

func TestResponsesValidationAndBudgetPaths(t *testing.T) {
	q := &stubPDFQuota{}
	p := newChatUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"id":"r1","object":"response","status":"completed","output":[],"usage":{"input_tokens":2,"output_tokens":3,"total_tokens":5}}`))
	}, nil, q)

	// 参数校验分支。
	for _, tc := range []struct {
		name string
		body string
	}{
		{"不支持的条目", `{"model":"chat","input":[{"type":"item_reference","id":"item"}]}`},
		{"未绑定的文件", `{"model":"chat","input":[{"role":"user","content":[{"type":"input_file","file_id":"file"}]}]}`},
		{"未绑定的图片", `{"model":"chat","input":[{"role":"user","content":[{"type":"input_image","file_id":"file"}]}]}`},
		{"外部图片", `{"model":"chat","input":[{"role":"user","content":[{"type":"input_image","image_url":"https://example.com/p.png"}]}]}`},
		{"工具结果格式", `{"model":"chat","input":[{"type":"function_call_output","call_id":"call","output":[{"type":"input_text","text":42}]}]}`},
		{"input非数组", `{"model":"chat","input":"hi"}`},
		{"instructions非字符串", `{"model":"chat","input":[],"instructions":123}`},
		{"tools非function", `{"model":"chat","input":[],"tools":[{"type":"code"}]}`},
		{"stream非布尔", `{"model":"chat","input":[],"stream":"yes"}`},
		{"max_output_tokens越界", `{"model":"chat","input":[],"max_output_tokens":1}`},
	} {
		if rec := callResponses(t.Context(), p, tc.body, RequestOptions{}); rec.Code != http.StatusBadRequest {
			t.Errorf("%s: 期望 400，得到 %d: %s", tc.name, rec.Code, rec.Body.String())
		}
	}

	// 本轮预算已耗尽直接回 504。
	zeroBudget := int64(0)
	if rec := callResponses(t.Context(), p, `{"model":"chat","input":[]}`, RequestOptions{RoundBudgetMs: &zeroBudget}); rec.Code != http.StatusGatewayTimeout {
		t.Fatalf("预算为 0 期望 504，得到 %d", rec.Code)
	}

	// 缺少能力路由回 502。
	pNoCap := newChatUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {}, func(_ *config.LLMConfig, m *ModelRecord) {
		m.Routes[0].SupportsImages = false
	}, q)
	if rec := callResponses(t.Context(), pNoCap, `{"model":"chat","input":[{"role":"user","content":[{"type":"input_image","image_url":"data:image/png;base64,AAAA"}]}]}`, RequestOptions{}); rec.Code != http.StatusBadGateway {
		t.Fatalf("缺少图片能力期望 502，得到 %d", rec.Code)
	}

	// 额度不足回 429，预留系统错误回 500，路由缺价回 503。
	q.reserveErr = &QuotaExceededError{Reason: QuotaReasonProvider}
	if rec := callResponses(t.Context(), p, `{"model":"chat","input":[]}`, RequestOptions{}); rec.Code != http.StatusTooManyRequests {
		t.Fatalf("额度不足期望 429，得到 %d", rec.Code)
	}
	q.reserveErr = errors.New("db err")
	if rec := callResponses(t.Context(), p, `{"model":"chat","input":[]}`, RequestOptions{}); rec.Code != http.StatusInternalServerError {
		t.Fatalf("预留出错期望 500，得到 %d", rec.Code)
	}
	q.reserveErr = nil
	pNoPrice := newChatUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {}, func(_ *config.LLMConfig, m *ModelRecord) {
		m.Routes[0].OutputPrice = nil
	}, q)
	if rec := callResponses(t.Context(), pNoPrice, `{"model":"chat","input":[]}`, RequestOptions{}); rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("缺价路由期望 503，得到 %d", rec.Code)
	}
}

func TestResponsesTimeoutsShutdownAndOversize(t *testing.T) {
	q := &stubPDFQuota{}

	// 非流式服务端超时回 504。
	pTimeout := newChatUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {
		select {
		case <-time.After(200 * time.Millisecond):
		case <-r.Context().Done():
		}
	}, func(cfg *config.LLMConfig, _ *ModelRecord) {
		cfg.StreamTotalTimeout = 20 * time.Millisecond
		cfg.HeaderTimeout = 200 * time.Millisecond
	}, q)
	if rec := callResponses(t.Context(), pTimeout, `{"model":"chat","input":[]}`, RequestOptions{}); rec.Code != http.StatusGatewayTimeout {
		t.Fatalf("服务端超时期望 504，得到 %d: %s", rec.Code, rec.Body.String())
	}

	// 流式服务停机中断回 503。
	drainCtx, drainCancel := context.WithCancel(t.Context())
	drainCancel()
	if rec := callResponses(WithStreamDrain(t.Context(), drainCtx), pTimeout, `{"model":"chat","input":[],"stream":true}`, RequestOptions{}); rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("停机中断期望 503，得到 %d: %s", rec.Code, rec.Body.String())
	}

	// 非流式响应超过 MaxResponseBytes 回 502。
	pBig := newChatUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"id":"r1","object":"response","status":"completed","output":[{"type":"message","content":"` + strings.Repeat("a", 200) + `"}]}`))
	}, func(cfg *config.LLMConfig, _ *ModelRecord) {
		cfg.MaxResponseBytes = 32
	}, q)
	if rec := callResponses(t.Context(), pBig, `{"model":"chat","input":[]}`, RequestOptions{}); rec.Code != http.StatusBadGateway || !strings.Contains(rec.Body.String(), "exceeds 32 bytes") {
		t.Fatalf("超大响应期望 502，得到 %d: %s", rec.Code, rec.Body.String())
	}

	// routingSessionKey 覆盖 prompt_cache_key 与首条用户数组消息。
	h := http.Header{}
	if k := routingSessionKey("u1", nil, h, json.RawMessage(`"cache-123"`), nil); k == "" {
		t.Fatal("应从 prompt_cache_key 生成会话键")
	}
	if k := routingSessionKey("u1", nil, h, nil, json.RawMessage(`[{"role":"user","content":[{"type":"input_text","text":"hi"}]}]`)); !strings.HasPrefix(k, "input:") {
		t.Fatalf("应从数组内容生成 input: 会话键，得到 %q", k)
	}
	if k := routingSessionKey("u1", nil, h, nil, json.RawMessage(`[{"role":"user","content":"   "}]`)); k != "" {
		t.Fatalf("空白用户消息应返回空键，得到 %q", k)
	}

	// 流式响应超过 MaxResponseBytes：已交付首字，代理主动停止并记日志。
	pStreamBig := newChatUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		_, _ = w.Write([]byte("data: {\"type\":\"response.output_text.delta\",\"delta\":\"" + strings.Repeat("x", 200) + "\"}\n\n"))
		_, _ = w.Write([]byte("data: {\"type\":\"response.output_text.delta\",\"delta\":\"" + strings.Repeat("y", 200) + "\"}\n\n"))
	}, func(cfg *config.LLMConfig, _ *ModelRecord) {
		cfg.MaxResponseBytes = 100
	}, q)
	if rec := callResponses(t.Context(), pStreamBig, `{"model":"chat","input":[],"stream":true}`, RequestOptions{}); rec.Code != http.StatusOK {
		t.Fatalf("流式超限在首字后停止应保持 200，得到 %d", rec.Code)
	}

	// 上游 429 透传 Retry-After，非重试 400 原样透传。
	p429 := newChatUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Retry-After", "7")
		w.WriteHeader(http.StatusTooManyRequests)
	}, nil, q)
	rec429 := callResponses(t.Context(), p429, `{"model":"chat","input":[]}`, RequestOptions{})
	if rec429.Code != http.StatusTooManyRequests || rec429.Header().Get("Retry-After") != "7" {
		t.Fatalf("上游 429 应透传 Retry-After=7: %d %q", rec429.Code, rec429.Header().Get("Retry-After"))
	}

	// 队列满时 push 在上下文取消后返回 false，pop 读到关闭错误。
	queue := newStreamEventQueue(4)
	if !queue.push(t.Context(), streamQueuedEvent{bytes: 4}) {
		t.Fatal("首条事件应入队")
	}
	cctx, cancel := context.WithCancel(t.Context())
	cancel()
	if queue.push(cctx, streamQueuedEvent{bytes: 4}) {
		t.Fatal("已取消 ctx 入队应返回 false")
	}
	queue.finish(errors.New("boom"))
	if _, ok, _, _ := queue.pop(); !ok {
		t.Fatal("应先弹出已有事件")
	}
	if _, ok, done, err := queue.pop(); ok || !done || err == nil {
		t.Fatalf("空关闭队列应返回 done 且带错误: ok=%v done=%v err=%v", ok, done, err)
	}
}
