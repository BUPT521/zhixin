package llmproxy

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"golang.org/x/time/rate"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/testutil"
	"github.com/BUPT521/zhixin/server/internal/testutil/authtest"
)

// newOpenGateAccount 注册一个账号并签发一把模型代理密钥，返回访问令牌与密钥。
func newOpenGateAccount(t *testing.T, env *testEnv, email string) (token, apiKey string) {
	t.Helper()
	tokens := authtest.SignUp(t, env.authSvc, email)
	principal, err := env.authSvc.Authenticate(context.Background(), tokens.AccessToken)
	if err != nil {
		t.Fatal(err)
	}
	_, key, err := env.authSvc.CreateAPIKey(context.Background(), principal, "脚本")
	if err != nil {
		t.Fatal(err)
	}
	return tokens.AccessToken, key
}

// TestOpenGateForwardsStreamAtFullSpeed 核对两扇门的流式节奏：应用门的正文增量按
// stream_pacer 摊开，开放门原速转发（ADR-0116、ADR-0156 决定 3）。上游一次读出
// 六个二十字的增量，摊开额度会把应用门的这段下发压到两百毫秒的上限，开放门
// 不应出现这段等待。
func TestOpenGateForwardsStreamAtFullSpeed(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		for range 6 {
			fmt.Fprintf(w, "data: {\"type\":\"response.output_text.delta\",\"delta\":%q}\n\n", bytes.Repeat([]byte("字"), 20))
		}
		fmt.Fprint(w, "data: {\"type\":\"response.completed\",\"response\":{\"usage\":{\"total_tokens\":120}}}\n\n")
	}))
	defer upstream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "sk-server")
		putModel(t, c, ModelRecord{Name: "chat", Kind: KindChat, Routes: []Route{{ProviderID: "up", UpstreamModel: "chat"}}})
	})
	token, apiKey := newOpenGateAccount(t, env, "pace@b.cn")
	body := func() io.Reader {
		raw, _ := json.Marshal(map[string]any{"model": "chat", "input": []any{}, "stream": true})
		return bytes.NewReader(raw)
	}

	// 两次请求的鉴权、数据库和调度耗时各不相同。固定代理时钟让六个增量
	// 属于同一次突发。每段 20 字按每秒 240 字计算，第三次等待耗尽 200 ms
	// 的预算。这里核对两扇门各自的等待次数，等待时长由 TestStreamTiming 核对。
	now := time.Now()
	env.proxy.now = func() time.Time { return now }
	var logs bytes.Buffer
	env.proxy.log = slog.New(slog.NewJSONHandler(&logs, nil))
	for _, tc := range []struct {
		path, credential string
		wantWaits        int
	}{
		{"/v1/llm/responses", token, 3},
		{"/v1/open/responses", apiKey, 0},
	} {
		logs.Reset()
		resp := env.c.Do(http.MethodPost, tc.path, tc.credential, body(), nil)
		data := testutil.ReadBody(t, resp)
		if resp.StatusCode != http.StatusOK || bytes.Count(data, []byte("字")) != 120 || !bytes.Contains(data, []byte("response.completed")) {
			t.Fatalf("%s: %d %s", tc.path, resp.StatusCode, data)
		}
		rows := readStreamStats(t, logs.Bytes())
		if len(rows) != 1 || rows[0].Result != "completed" || rows[0].Runes != 120 || rows[0].Waits.Count != tc.wantWaits {
			t.Fatalf("%s 应等待 %d 次，实际统计：%+v", tc.path, tc.wantWaits, rows)
		}
	}
}

// TestOpenGateRateLimitIsIndependent 核对开放门的独立限流：按键的令牌桶用完之后
// 只有这一把密钥被挡住，应用门与另一把密钥都不受影响（ADR-0156 决定 3）。
func TestOpenGateRateLimitIsIndependent(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"id":"r","object":"response","output":[],"usage":{"total_tokens":1}}`)
	}))
	defer upstream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "sk-server")
		putModel(t, c, ModelRecord{Name: "chat", Kind: KindChat, Routes: []Route{{ProviderID: "up", UpstreamModel: "chat"}}})
	})
	token, apiKey := newOpenGateAccount(t, env, "ratelimit@b.cn")
	other := authtest.SignUp(t, env.authSvc, "ratelimit-other@b.cn")
	otherPrincipal, err := env.authSvc.Authenticate(context.Background(), other.AccessToken)
	if err != nil {
		t.Fatal(err)
	}
	_, otherKey, err := env.authSvc.CreateAPIKey(context.Background(), otherPrincipal, "另一把")
	if err != nil {
		t.Fatal(err)
	}
	// 每个键只留一个令牌，补充速度忽略不计。
	env.proxy.SetOpenLimiter(httpx.New(rate.Limit(0.0001), 1, time.Minute))

	chat := map[string]any{"model": "chat", "input": []any{}}
	if code := env.c.JSON(http.MethodPost, "/v1/open/responses", apiKey, chat, nil); code != http.StatusOK {
		t.Fatalf("first open request: %d", code)
	}
	var p testutil.Problem
	if code := env.c.JSON(http.MethodPost, "/v1/open/responses", apiKey, chat, &p); code != http.StatusTooManyRequests || p.Code != string(httpx.CodeRateLimited) {
		t.Fatalf("用尽令牌的密钥应 429 rate_limited，得到 %d %+v", code, p)
	}
	if code := env.c.JSON(http.MethodGet, "/v1/open/models", apiKey, nil, nil); code != http.StatusTooManyRequests {
		t.Fatalf("open model list bypassed exhausted limiter: %d", code)
	}
	// 另一把密钥有自己的桶；应用门不受开放门的桶影响。
	if code := env.c.JSON(http.MethodPost, "/v1/open/responses", otherKey, chat, nil); code != http.StatusOK {
		t.Fatalf("另一把密钥不应受影响，得到 %d", code)
	}
	if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", token, chat, nil); code != http.StatusOK {
		t.Fatalf("应用门不应受开放门限流影响，得到 %d", code)
	}
}

// TestOpenGateEmbeddingsAcceptStandardShape 核对开放门的嵌入按标准 OpenAI 形状
// 处理：purpose 可省略、未知字段丢弃；应用门的嵌入仍然要求 purpose（ADR-0156
// 决定 3）。
func TestOpenGateEmbeddingsAcceptStandardShape(t *testing.T) {
	var gotBody map[string]any
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotBody = nil
		_ = json.NewDecoder(r.Body).Decode(&gotBody)
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"data":[{"index":0,"embedding":[0.1,0.2]}],"usage":{"prompt_tokens":2,"total_tokens":2}}`)
	}))
	defer upstream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "sk-server")
		putModel(t, c, ModelRecord{Name: "emb", Kind: KindEmbedding, Routes: []Route{{ProviderID: "up", UpstreamModel: "emb"}}})
	})
	token, apiKey := newOpenGateAccount(t, env, "open-embed@b.cn")

	// 开放门：省略 purpose、多带一个 user 字段，照常转发。
	var out api.EmbeddingList
	if code := env.c.JSON(http.MethodPost, "/v1/open/embeddings", apiKey,
		map[string]any{"model": "emb", "input": "文本", "user": "someone"}, &out); code != http.StatusOK {
		t.Fatalf("开放门嵌入应接受标准形状，得到 %d", code)
	}
	if len(out.Data) != 1 {
		t.Fatalf("应返回一条向量：%+v", out)
	}
	if _, present := gotBody["purpose"]; present {
		t.Fatalf("purpose 不应转发给 OpenAI 兼容来源：%+v", gotBody)
	}
	if _, present := gotBody["user"]; present {
		t.Fatalf("未识别的字段应丢弃：%+v", gotBody)
	}

	// 应用门仍然要求 purpose。
	var p testutil.Problem
	if code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token,
		map[string]any{"model": "emb", "input": "文本"}, &p); code != http.StatusBadRequest || p.Code != string(httpx.CodeInvalidRequest) {
		t.Fatalf("应用门嵌入缺少 purpose 应回 400，得到 %d %+v", code, p)
	}
}
