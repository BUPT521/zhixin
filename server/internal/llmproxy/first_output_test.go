package llmproxy

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/testutil"
)

// TestRequestFailureClassifiesHeaderTimeout 核对等待响应头的超时在两个连接状态下
// 都按路由故障归类：超时时限是代理设的，连接没建起来也不证明整个来源不可用，不能
// 因此跳过同一来源的其他路由；只有是否已经到达来源按连接状态区分。
func TestRequestFailureClassifiesHeaderTimeout(t *testing.T) {
	for _, tc := range []struct {
		name      string
		connected bool
	}{
		{name: "connected", connected: true},
		{name: "not_connected", connected: false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			err := &firstOutputTimeoutError{timeout: time.Second, connected: tc.connected}
			outcome := requestFailure(context.Background(), err)
			if outcome.scope != routeFailure || outcome.reason != "首个有效输出超时" {
				t.Fatalf("应记为路由故障，得到 %+v", outcome)
			}
			if outcome.sourceReached != tc.connected {
				t.Fatalf("sourceReached 应随连接状态为 %v，得到 %v", tc.connected, outcome.sourceReached)
			}
			if reached := sourceWasReached(err); reached != tc.connected {
				t.Fatalf("sourceWasReached 应为 %v，得到 %v", tc.connected, reached)
			}
		})
	}

	// 真正的连接失败仍然是来源级故障，并按没有到达来源结算。
	connErr := sourceConnectionError{errors.New("dial failed")}
	if outcome := requestFailure(context.Background(), connErr); outcome.scope != sourceFailure || outcome.sourceReached {
		t.Fatalf("连接失败应按来源故障处理，得到 %+v", outcome)
	}
	if sourceWasReached(connErr) {
		t.Fatal("连接失败不应算到达来源")
	}
}

// TestEmbeddingsHeaderTimeoutUsesRouteFailure 核对嵌入请求等待响应头超时之后，路由
// 健康状态记的是“首个有效输出超时”，而不是笼统的“未收到模型响应”，也不再把整个
// 来源标记为不可用。
func TestEmbeddingsHeaderTimeoutUsesRouteFailure(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		time.Sleep(300 * time.Millisecond)
		w.Header().Set("Content-Type", "application/json")
		_, _ = fmt.Fprint(w, `{"object":"list","data":[{"object":"embedding","index":0,"embedding":[1,2]}],"usage":{"total_tokens":1}}`)
	}))
	defer upstream.Close()

	cfg := baseConfig()
	cfg.HeaderTimeout = 30 * time.Millisecond
	env := newTestServer(t, cfg, func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "sk-server")
		putModel(t, c, ModelRecord{Name: "zhixin-embed", Kind: KindEmbedding, Routes: []Route{{ProviderID: "up", UpstreamModel: "zhixin-embed"}}})
	})
	token := signIn(t, env.authSvc, "header-timeout@b.cn")

	var p testutil.Problem
	code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token,
		map[string]any{"model": "zhixin-embed", "input": "hello", "purpose": "document"}, &p)
	if code != http.StatusBadGateway {
		t.Fatalf("超时应回 502，得到 %d %+v", code, p)
	}

	m, ok := env.proxy.router.current().model("zhixin-embed")
	if !ok || len(m.Live) == 0 {
		t.Fatal("测试模型没有装配路由")
	}
	view := env.proxy.router.health.view(routeHealthKey(m, m.Live[0]))
	if view.lastError != "首个有效输出超时" {
		t.Fatalf("健康原因应为“首个有效输出超时”，得到 %q", view.lastError)
	}
	if view.failures != 1 {
		t.Fatalf("应记一次路由失败，得到 %d", view.failures)
	}
}

func TestResponsesReportsRoundExpiredBeforeGuardTimer(t *testing.T) {
	if !errors.Is(errRoundExpired, context.DeadlineExceeded) {
		t.Fatalf("errRoundExpired must unwrap to context.DeadlineExceeded")
	}
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	price := int64(100)
	cat := &failingReloadCatalog{
		providers: []ProviderRecord{{ID: "p1", BaseURL: "http://127.0.0.1:1", Protocol: ProviderProtocolOpenAI, Enabled: true}},
		models: []ModelRecord{{
			Name: "chat", Kind: KindChat, Enabled: true,
			Routes: []Route{{ProviderID: "p1", UpstreamModel: "m1", Enabled: true, InputPrice: &price, CachedInputPrice: &price, OutputPrice: &price}},
		}},
	}
	r := NewRouter(cat, nil, log)
	if err := r.Reload(t.Context()); err != nil {
		t.Fatal(err)
	}
	cfg := baseConfig()
	cfg.StreamTotalTimeout = 10 * time.Second
	cfg.FirstOutputTimeout = 10 * time.Second
	cfg.MicroYuanPerPoint = 100
	p := NewRoutedHandler(cfg, r, &stubPDFQuota{}, nil, time.UTC, log)

	base := time.Now()
	var calls atomic.Int32
	p.now = func() time.Time {
		if calls.Add(1) <= 4 {
			// roundDeadline, day, Responses initial check, and newStreamGuard all see 5s remaining (< StreamTotalTimeout).
			return base
		}
		// dispatch sees the round deadline already elapsed before guard's 5s timer fires.
		return base.Add(6 * time.Second)
	}

	budgetMs := int64(5000)
	req := httptest.NewRequest(http.MethodPost, "/v1/llm/responses",
		strings.NewReader(`{"model":"chat","input":[{"type":"message","role":"user","content":"hi"}],"stream":true}`))
	req.Header.Set("Content-Type", "application/json")
	req = req.WithContext(auth.WithPrincipal(req.Context(), auth.Principal{UserID: "u1"}))
	rec := httptest.NewRecorder()
	p.Responses(rec, req, RequestOptions{RoundBudgetMs: &budgetMs})

	if rec.Code != http.StatusGatewayTimeout {
		t.Fatalf("status = %d, want 504: %s", rec.Code, rec.Body.String())
	}
	if !strings.Contains(rec.Body.String(), "this round's time budget is used up") {
		t.Fatalf("expected round budget expiry message, got %s", rec.Body.String())
	}
}
