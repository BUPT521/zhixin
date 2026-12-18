package llmproxy

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/testutil"
)

// TestEmbeddingsResponseTooLargeDoesNotFailOver 守住嵌入响应超过服务端上限时的处置：
// 正文大小由模型与上限决定，换来源没有收益，因此不重试、不把路由记成故障，客户端
// 收到带具体字节数的 502。
func TestEmbeddingsResponseTooLargeDoesNotFailOver(t *testing.T) {
	var primaryCalls, backupCalls atomic.Int32
	primary := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		primaryCalls.Add(1)
		w.Header().Set("Content-Type", "application/json")
		numbers := strings.Repeat("1,", 400) + "1"
		_, _ = fmt.Fprintf(w, `{"object":"list","data":[{"object":"embedding","index":0,"embedding":[%s]}],"usage":{"total_tokens":1}}`, numbers)
	}))
	defer primary.Close()
	backup := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		backupCalls.Add(1)
		w.Header().Set("Content-Type", "application/json")
		_, _ = fmt.Fprint(w, `{"object":"list","data":[{"object":"embedding","index":0,"embedding":[1,2]}],"usage":{"total_tokens":1}}`)
	}))
	defer backup.Close()

	cfg := baseConfig()
	cfg.MaxResponseBytes = 500
	env := newTestServer(t, cfg, func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "primary", primary.URL, "sk-primary")
		putProvider(t, c, box, "backup", backup.URL, "sk-backup")
		putModel(t, c, ModelRecord{Name: "zhixin-embed", Kind: KindEmbedding, Routes: []Route{
			{ProviderID: "primary", UpstreamModel: "zhixin-embed"},
			{ProviderID: "backup", UpstreamModel: "zhixin-embed"},
		}})
	})
	token := signIn(t, env.authSvc, "embed-limit@b.cn")

	var p testutil.Problem
	code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token,
		map[string]any{"model": "zhixin-embed", "input": "hello", "purpose": "document"}, &p)
	if code != http.StatusBadGateway {
		t.Fatalf("超过上限应回 502，得到 %d %+v", code, p)
	}
	if !strings.Contains(p.Detail, "500 bytes") {
		t.Fatalf("错误说明应带上限字节数，得到 %q", p.Detail)
	}
	if primaryCalls.Load() != 1 || backupCalls.Load() != 0 {
		t.Fatalf("超过上限不应换来源：primary=%d backup=%d", primaryCalls.Load(), backupCalls.Load())
	}

	m, ok := env.proxy.router.current().model("zhixin-embed")
	if !ok || len(m.Live) == 0 {
		t.Fatal("测试模型没有装配路由")
	}
	view := env.proxy.router.health.view(routeHealthKey(m, m.Live[0]))
	if view.failures != 0 || view.lastError != "" {
		t.Fatalf("服务端上限不应记成来源故障，得到 %+v", view.healthState)
	}
}

// TestEmbeddingsMergedResponseTooLargeDoesNotFailOver 单独守住合并之后的正文超限：
// 每一批都在上限之内，合并时加上模型名之后才超，同样不换来源、不记路由故障。
func TestEmbeddingsMergedResponseTooLargeDoesNotFailOver(t *testing.T) {
	chunkBody := `{"object":"list","data":[` +
		`{"object":"embedding","index":0,"embedding":[1,2]},` +
		`{"object":"embedding","index":1,"embedding":[3,4]}],` +
		`"usage":{"prompt_tokens":2,"total_tokens":2}}`
	var calls atomic.Int32
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		w.Header().Set("Content-Type", "application/json")
		_, _ = fmt.Fprint(w, chunkBody)
	}))
	defer upstream.Close()

	cfg := baseConfig()
	// 批正文正好读得进来，合并后的正文加上 model 字段之后才超过这个数。
	cfg.MaxResponseBytes = int64(len(chunkBody) + 10)
	env := newTestServer(t, cfg, func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "sk-server")
		putModel(t, c, ModelRecord{Name: "zhixin-embed", Kind: KindEmbedding, Routes: []Route{
			{ProviderID: "up", UpstreamModel: "zhixin-embed"},
		}})
	})
	token := signIn(t, env.authSvc, "embed-merge-limit@b.cn")

	var p testutil.Problem
	code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token,
		map[string]any{"model": "zhixin-embed", "input": []string{"a", "b"}, "purpose": "document"}, &p)
	if code != http.StatusBadGateway {
		t.Fatalf("合并正文超过上限应回 502，得到 %d %+v", code, p)
	}
	if calls.Load() != 1 {
		t.Fatalf("合并超限不应重试，来源被调用 %d 次", calls.Load())
	}
	m, _ := env.proxy.router.current().model("zhixin-embed")
	view := env.proxy.router.health.view(routeHealthKey(m, m.Live[0]))
	if view.failures != 0 || view.lastError != "" {
		t.Fatalf("服务端上限不应记成来源故障，得到 %+v", view.healthState)
	}
}
