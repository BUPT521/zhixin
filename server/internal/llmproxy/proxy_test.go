package llmproxy

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/testutil"
	"github.com/BUPT521/zhixin/server/internal/testutil/authtest"
)

// testAPI 只接本包的路由；其余路由没有覆盖，被调用时会 panic。
type testAPI struct {
	testutil.Base
	p *Proxy
}

func (a testAPI) GetV1LlmModels(w http.ResponseWriter, r *http.Request) { a.p.Models(w, r) }
func (a testAPI) GetV1LlmQuota(w http.ResponseWriter, r *http.Request)  { a.p.QuotaStatus(w, r) }
func (a testAPI) PostV1LlmResponses(w http.ResponseWriter, r *http.Request, params api.PostV1LlmResponsesParams) {
	a.p.Responses(w, r, RequestOptions{RoundBudgetMs: params.XZhixinRoundBudgetMs, SessionID: params.XZhixinSessionId})
}
func (a testAPI) PostV1LlmEmbeddings(w http.ResponseWriter, r *http.Request, params api.PostV1LlmEmbeddingsParams) {
	a.p.Embeddings(w, r, params)
}
func (a testAPI) GetV1OpenModels(w http.ResponseWriter, r *http.Request) { a.p.Models(w, r) }
func (a testAPI) PostV1OpenResponses(w http.ResponseWriter, r *http.Request) {
	a.p.OpenResponses(w, r)
}
func (a testAPI) PostV1OpenEmbeddings(w http.ResponseWriter, r *http.Request) {
	a.p.OpenEmbeddings(w, r)
}

type testEnv struct {
	c       *testutil.Client
	authSvc *auth.Service
	quota   *TestStore
	catalog Catalog
	box     *config.Box
	proxy   *Proxy
	log     *usageLog
}

func baseConfig() config.LLMConfig {
	return config.LLMConfig{
		// 代理用例将一个最小单位显示为一分，便于核对小额用量。
		// 配置与整套 HTTP 装配用例另按正式账本精度验证。
		MicroYuanPerPoint: 1,
		DailyMicroYuan:    65536,

		MaxRequestBytes:    1 << 20,
		EmbeddingMaxInputs: 8,
		MaxAttempts:        3,
		HeaderTimeout:      2 * time.Second,
	}
}

// paidOpenQuota 在代理层用例里替真实存储放行开放门的预留：开放门只使用购买
// 积分，而这些用例的环境没有开通即刻收，由这个替身假装余额充足。结算仍交给真实
// 存储，开放门的用量因此照常落库。免费额度与积分余额的判定本身由
// internal/store/pg 的用例覆盖，这里只核对两扇门的行为差异。
type paidOpenQuota struct{ *TestStore }

func (q paidOpenQuota) Reserve(ctx context.Context, userID, day string, kind Kind, keyID string, want int64) (int64, error) {
	if keyID != "" {
		// 替身没有在数据库写预留，结算只记实际用量。
		return 0, nil
	}
	return q.TestStore.Reserve(ctx, userID, day, kind, keyID, want)
}

// 开放门替身未登记在途预留，结算时也不绑定该编号。真实的预留与回执在 pg 集成用例核对。
func (q paidOpenQuota) Settle(ctx context.Context, userID, day string, kind Kind, keyID string, reserved, actual int64, usage Usage, attempt SettleAttempt) error {
	if keyID != "" {
		ctx = context.Background()
	}
	return q.TestStore.Settle(ctx, userID, day, kind, keyID, reserved, actual, usage, attempt)
}

// newTestServer 装配本包处理器与鉴权中间件。cfg 里的 BaseURL 与 APIKey 构成
// 环境变量来源；setup 可以在第一次读路由之前往测试库 里写来源与模型。
func newTestServer(t *testing.T, cfg config.LLMConfig, setup func(Catalog, *config.Box)) *testEnv {
	return newTestServerWithOpenBalance(t, cfg, setup, true)
}

// newTestServerWithoutOpenBalance 与 newTestServer 相同，但开放门的预留照真实
// 存储判断：没有开通即刻收时开放门一律因余额不足被拒。
func newTestServerWithoutOpenBalance(t *testing.T, cfg config.LLMConfig, setup func(Catalog, *config.Box)) *testEnv {
	return newTestServerWithOpenBalance(t, cfg, setup, false)
}

func newTestServerWithOpenBalance(t *testing.T, cfg config.LLMConfig, setup func(Catalog, *config.Box), openBalance bool) *testEnv {
	t.Helper()
	quota := OpenTestStore(t)
	var backend TestBackend = quota
	if openBalance {
		backend = paidOpenQuota{TestStore: quota}
	}
	authSvc := auth.NewService(quota, time.Hour, 24*time.Hour)
	logs := &usageLog{}
	log := slog.New(slog.NewJSONHandler(logs, nil))
	catalog := quota
	box := config.Random()
	if setup != nil {
		setup(catalog, box)
	}
	router := NewRouter(catalog, box, log)
	// 测试里不随机：同一优先级保持配置顺序。
	router.shuffle = func([]liveRoute) {}
	if err := router.Reload(context.Background()); err != nil {
		t.Fatal(err)
	}
	proxy := NewRoutedHandler(cfg, router, backend, backend, time.UTC, log)
	c := testutil.NewClient(t, testutil.NewServer(
		testAPI{p: proxy},
		auth.Middleware(authSvc, log),
	))
	c.SetHeader("X-Zhixin-Workload", "query")
	return &testEnv{c: c, authSvc: authSvc, quota: quota, catalog: catalog, box: box, proxy: proxy, log: logs}
}

// signIn 注册一个测试账号并返回访问令牌。
func signIn(t *testing.T, svc *auth.Service, email string) string {
	t.Helper()
	return authtest.SignUp(t, svc, email).AccessToken
}

func putProvider(t *testing.T, c Catalog, box *config.Box, id, url, key string) {
	t.Helper()
	sealed, err := box.Seal(key, KeyAAD(id, url))
	if err != nil {
		t.Fatal(err)
	}
	if err := c.PutProvider(context.Background(), ProviderRecord{
		ID: id, Name: id, Protocol: ProviderProtocolOpenAI, BaseURL: url, APIKeySealed: sealed, KeyHint: keyHint(key), Enabled: true, UpdatedAt: time.Now(),
	}); err != nil {
		t.Fatal(err)
	}
}

func putModel(t *testing.T, c Catalog, m ModelRecord) {
	t.Helper()
	m.Enabled = true
	m.UpdatedAt = time.Now()
	for i := range m.Routes {
		m.Routes[i].Enabled = true
		if m.Routes[i].Weight == 0 {
			m.Routes[i].Weight = 1
		}
		if m.Routes[i].InputPrice == nil {
			p := microYuanScale
			m.Routes[i].InputPrice = &p
		}
		if m.Kind == KindChat {
			if m.Routes[i].CachedInputPrice == nil {
				p := microYuanScale
				m.Routes[i].CachedInputPrice = &p
			}
			if m.Routes[i].OutputPrice == nil {
				p := microYuanScale
				m.Routes[i].OutputPrice = &p
			}
		}
	}
	if err := c.PutModel(context.Background(), m); err != nil {
		t.Fatal(err)
	}
}

func TestHandlerLLMProxy(t *testing.T) {
	var gotAuth string
	var gotBody map[string]any
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotAuth = r.Header.Get("Authorization")
		_ = json.NewDecoder(r.Body).Decode(&gotBody)
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, "data: {\"type\":\"response.output_text.delta\",\"delta\":\"你\"}\n\n")
		w.(http.Flusher).Flush()
		fmt.Fprint(w, "data: {\"type\":\"response.completed\",\"response\":{\"usage\":{\"total_tokens\":120}}}\n\n")

	}))
	defer upstream.Close()

	// 一次请求按请求字节加默认输出上限预留，额度 8400 够第一次。
	cfg := baseConfig()
	cfg.DailyMicroYuan = 65536
	env := newTestServer(t, cfg, func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "sk-server")
		putModel(t, c, ModelRecord{Name: "deepseek-flash", Kind: KindChat, Routes: []Route{{ProviderID: "up", UpstreamModel: "deepseek-flash"}}})
	})
	c := env.c
	tokens := authtest.SignUp(t, env.authSvc, "a@b.cn")
	token := tokens.AccessToken

	var p testutil.Problem
	if code := c.JSON(http.MethodPost, "/v1/llm/responses", token, map[string]any{"model": "gpt-x"}, &p); code != http.StatusBadRequest || p.Code != string(httpx.CodeModelNotAllowed) {
		t.Fatalf("model check: %d %+v", code, p)
	}

	req := map[string]any{"model": "deepseek-flash", "stream": true, "input": []any{map[string]string{"role": "user", "content": "hi"}}}
	b, _ := json.Marshal(req)
	stream := testutil.ReadBody(t, c.Do(http.MethodPost, "/v1/llm/responses", token, bytes.NewReader(b), nil))
	if !strings.Contains(string(stream), "你") || !strings.Contains(string(stream), "response.completed") {
		t.Fatalf("stream: %q", stream)
	}
	if gotAuth != "Bearer sk-server" {
		t.Fatalf("upstream auth = %q; the client token must not be forwarded", gotAuth)
	}
	if gotBody["model"] != "deepseek-flash" || gotBody["stream"] != true {
		t.Fatalf("body not forwarded: %+v", gotBody)
	}

	// 测试使用一个最小单位作为展示单位，便于精确检查小额用量。
	var q struct {
		Used  int64 `json:"used_points"`
		Daily int64 `json:"free_points"`
	}
	if code := c.JSON(http.MethodGet, "/v1/llm/quota", token, nil, &q); code != http.StatusOK || q.Used != 51 || q.Daily != cfg.DailyMicroYuan {
		t.Fatalf("usage: %d %+v", code, q)
	}
	// 额度内再发一次应当通过。
	if code := c.JSON(http.MethodPost, "/v1/llm/responses", token, req, nil); code != http.StatusOK {
		t.Fatalf("额度内应通过，得到 %d", code)
	}
	// 额度调到不足一次预留之后，下一次请求按额度用完拒绝。
	env.quota.setDailyLimit(t, tokens.UserID, 100)
	if code := c.JSON(http.MethodPost, "/v1/llm/responses", token, req, &p); code != http.StatusTooManyRequests || p.Code != string(httpx.CodeQuotaExceeded) {
		t.Fatalf("quota: %d %+v", code, p)
	}
}

// TestHandlerResponsesForcesStoreOff 断言服务端转发给来源的 `store` 恒为
// false：客户端发 true、发 false 或不发这个字段，上游收到的都是 false。
// Responses 创建接口在缺少该字段时默认让上游保存响应，所以既不能删掉它，也不
// 能照抄客户端给出的值。
func TestHandlerResponsesForcesStoreOff(t *testing.T) {
	var gotBody map[string]any
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_ = json.NewDecoder(r.Body).Decode(&gotBody)
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"id":"resp_1","object":"response","status":"completed","output":[]}`)
	}))
	defer upstream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "sk-server")
		putModel(t, c, ModelRecord{Name: "deepseek-flash", Kind: KindChat, Routes: []Route{{ProviderID: "up", UpstreamModel: "deepseek-flash"}}})
	})
	tokens := authtest.SignUp(t, env.authSvc, "store@b.cn")
	token := tokens.AccessToken
	// 三次请求都要真正到达上游：额度放宽到不会在中途拒绝。
	env.quota.setDailyLimit(t, tokens.UserID, 1_000_000)

	for _, tc := range []struct {
		name string
		req  map[string]any
	}{
		{"客户端发 false", map[string]any{"model": "deepseek-flash", "input": []any{}, "store": false}},
		{"客户端发 true", map[string]any{"model": "deepseek-flash", "input": []any{}, "store": true}},
		{"客户端不发", map[string]any{"model": "deepseek-flash", "input": []any{}}},
	} {
		gotBody = nil
		req, err := json.Marshal(tc.req)
		if err != nil {
			t.Fatal(err)
		}
		// 只看状态码：testutil.Client.JSON 会把成功响应也解成 Problem。
		resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token, bytes.NewReader(req), map[string]string{"Content-Type": "application/json"})
		resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("%s：应放行，得到 %d", tc.name, resp.StatusCode)
		}
		store, present := gotBody["store"]
		if !present || store != false {
			t.Fatalf("%s：上游收到的 store 应为 false，得到 %v（存在 %v）", tc.name, store, present)
		}
		if gotBody["model"] != "deepseek-flash" {
			t.Fatalf("%s：模型名应换成来源侧名字，得到 %v", tc.name, gotBody["model"])
		}
	}
}

// TestHandlerResponsesDropsClientHints 断言第三方 Responses 客户端常见的缓存与
// 服务档位字段被接受、但不转发给来源。DeepSeek Harness 一类的工具每次请求都带
// `prompt_cache_key`，开启思考时再带 `include`，按白名单回 400 会让接入密钥在
// 这些工具里完全不可用（ADR-0063）；来源不认识这些字段时，转发出去只会让整次
// 请求按来源错误失败。
func TestHandlerResponsesDropsClientHints(t *testing.T) {
	var gotBody map[string]any
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_ = json.NewDecoder(r.Body).Decode(&gotBody)
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"id":"resp_1","object":"response","status":"completed","output":[]}`)
	}))
	defer upstream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "sk-server")
		putModel(t, c, ModelRecord{Name: "deepseek-flash", Kind: KindChat, Routes: []Route{{ProviderID: "up", UpstreamModel: "deepseek-flash"}}})
	})
	tokens := authtest.SignUp(t, env.authSvc, "hints@b.cn")
	env.quota.setDailyLimit(t, tokens.UserID, 1_000_000)

	req, err := json.Marshal(map[string]any{
		"model": "deepseek-flash", "input": []any{},
		"prompt_cache_key":       "session-1",
		"prompt_cache_retention": "in_memory",
		"prompt_cache_options":   map[string]any{},
		"service_tier":           "default",
		"include":                []any{"reasoning.encrypted_content"},
	})
	if err != nil {
		t.Fatal(err)
	}
	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", tokens.AccessToken, bytes.NewReader(req), map[string]string{"Content-Type": "application/json"})
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("客户端提示字段应放行，得到 %d", resp.StatusCode)
	}
	for _, name := range []string{"prompt_cache_key", "prompt_cache_retention", "prompt_cache_options", "service_tier", "include"} {
		if _, present := gotBody[name]; present {
			t.Fatalf("上游不该收到 %s：%+v", name, gotBody)
		}
	}
	if gotBody["model"] != "deepseek-flash" || gotBody["store"] != false {
		t.Fatalf("模型名与 store 应照常处理：%+v", gotBody)
	}
}

// TestHandlerResponsesLenientForAPIKeys 断言“内部严、外部松”：开放门用接入密钥
// 调用时，不认识的字段删掉、超出范围的输出上限截到 32768，整次请求照常转发；
// 应用门的访问令牌仍然按 ADR-0052 的字段与上限回 400（ADR-0156 决定 3）。
func TestHandlerResponsesLenientForAPIKeys(t *testing.T) {
	var gotBody map[string]any
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotBody = nil
		_ = json.NewDecoder(r.Body).Decode(&gotBody)
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"id":"resp_1","object":"response","status":"completed","output":[]}`)
	}))
	defer upstream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "sk-server")
		putModel(t, c, ModelRecord{Name: "deepseek-flash", Kind: KindChat, Routes: []Route{{ProviderID: "up", UpstreamModel: "deepseek-flash"}}})
	})
	tokens := authtest.SignUp(t, env.authSvc, "lenient@b.cn")
	env.quota.setDailyLimit(t, tokens.UserID, 1_000_000)
	principal, err := env.authSvc.Authenticate(context.Background(), tokens.AccessToken)
	if err != nil {
		t.Fatal(err)
	}
	_, apiKey, err := env.authSvc.CreateAPIKey(context.Background(), principal, "脚本")
	if err != nil {
		t.Fatal(err)
	}

	body := map[string]any{
		"model":             "deepseek-flash",
		"input":             []any{},
		"some_future_field": map[string]any{"x": 1},
		"max_output_tokens": 1000000,
	}
	// 访问令牌：未知字段直接拒绝，超出范围的上限也拒绝。
	if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", tokens.AccessToken, body, nil); code != http.StatusBadRequest {
		t.Fatalf("访问令牌带未知字段应回 400，得到 %d", code)
	}
	strict := map[string]any{"model": "deepseek-flash", "input": []any{}, "max_output_tokens": 1000000}
	if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", tokens.AccessToken, strict, nil); code != http.StatusBadRequest {
		t.Fatalf("访问令牌的上限超出范围应回 400，得到 %d", code)
	}
	// 接入密钥：未知字段删掉，上限截到边界，转发照常进行。
	if code := env.c.JSON(http.MethodPost, "/v1/open/responses", apiKey, body, nil); code != http.StatusOK {
		t.Fatalf("接入密钥应放行，得到 %d", code)
	}
	if _, present := gotBody["some_future_field"]; present {
		t.Fatalf("未知字段不该转发给来源：%+v", gotBody)
	}
	if gotBody["max_output_tokens"] != float64(maxOutputTokens) {
		t.Fatalf("上限应截到 %d，得到 %v", maxOutputTokens, gotBody["max_output_tokens"])
	}

	for _, tc := range []struct {
		name      string
		path      string
		token     string
		options   map[string]any
		wantLimit float64
	}{
		{name: "密钥省略可选字段", path: "/v1/open/responses", token: apiKey, wantLimit: 32768},
		{name: "密钥提供无效上限", path: "/v1/open/responses", token: apiKey, options: map[string]any{"max_output_tokens": "auto"}, wantLimit: 32768},
		{name: "访问令牌省略可选字段", path: "/v1/llm/responses", token: tokens.AccessToken, wantLimit: 4096},
	} {
		t.Run(tc.name, func(t *testing.T) {
			request := map[string]any{"model": "deepseek-flash", "input": []any{}}
			for name, value := range tc.options {
				request[name] = value
			}
			if code := env.c.JSON(http.MethodPost, tc.path, tc.token, request, nil); code != http.StatusOK {
				t.Fatalf("请求应成功，得到 %d", code)
			}
			if got := gotBody["max_output_tokens"]; got != tc.wantLimit {
				t.Fatalf("转发的输出上限为 %v，期望 %v", got, tc.wantLimit)
			}
		})
	}

	alias := map[string]any{
		"model": "deepseek-flash", "input": "含有\"引号\"的文本\n下一行",
		"max_tokens": 300, "max_completion_tokens": 400,
		"reasoning_effort": "xhigh", "thinking": map[string]any{"type": "disabled"},
		"response_format": map[string]any{"type": "json_object"},
		"text":            map[string]any{"verbosity": "low"},
		"title":           map[string]any{"enabled": true},
	}
	if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", tokens.AccessToken,
		map[string]any{"model": "deepseek-flash", "input": alias["input"]}, nil); code != http.StatusBadRequest {
		t.Fatalf("访问令牌应拒绝字符串输入，得到 %d", code)
	}
	if code := env.c.JSON(http.MethodPost, "/v1/open/responses", apiKey, alias, nil); code != http.StatusOK {
		t.Fatalf("接入密钥应转换第三方字段，得到 %d", code)
	}
	for _, name := range []string{"max_tokens", "max_completion_tokens", "reasoning_effort", "thinking", "response_format", "title"} {
		if _, present := gotBody[name]; present {
			t.Fatalf("不应转发客户端字段 %s：%+v", name, gotBody)
		}
	}
	if gotBody["max_output_tokens"] != float64(400) ||
		!reflect.DeepEqual(gotBody["input"], []any{map[string]any{"type": "message", "role": "user", "content": alias["input"]}}) ||
		!reflect.DeepEqual(gotBody["reasoning"], map[string]any{"effort": "none"}) ||
		!reflect.DeepEqual(gotBody["text"], map[string]any{"format": alias["response_format"], "verbosity": "low"}) {
		t.Fatalf("第三方字段转换不对：%+v", gotBody)
	}
	alias["max_output_tokens"] = nil
	alias["reasoning"] = map[string]any{"effort": "low", "summary": "auto"}
	alias["text"] = map[string]any{"format": map[string]any{"type": "text"}}
	if code := env.c.JSON(http.MethodPost, "/v1/open/responses", apiKey, alias, nil); code != http.StatusOK {
		t.Fatalf("同时带正式字段和别名应成功，得到 %d", code)
	}
	if gotBody["max_output_tokens"] != float64(32768) ||
		!reflect.DeepEqual(gotBody["reasoning"], alias["reasoning"]) ||
		!reflect.DeepEqual(gotBody["text"], alias["text"]) {
		t.Fatalf("同义字段应以正式字段为准：%+v", gotBody)
	}
}

type testRoundTripper func(*http.Request) (*http.Response, error)

func (f testRoundTripper) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestHandlerResponsesAdaptsRequestBySource(t *testing.T) {
	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		for id, endpoint := range map[string]string{
			"opencode": "https://opencode.ai/inference/go/v1",
			"command":  "https://api.commandcode.ai/provider/v1",
			"deepseek": "https://api.deepseek.com/v1",
			"other":    "https://api.commandcode.ai.example/opencode.ai/v1",
		} {
			putProvider(t, c, box, id, endpoint, "test-key")
			putModel(t, c, ModelRecord{Name: id, Kind: KindChat, Routes: []Route{{ProviderID: id, UpstreamModel: id}}})
		}
		putModel(t, c, ModelRecord{Name: "failover", Kind: KindChat, Routes: []Route{
			{ProviderID: "deepseek", UpstreamModel: "unavailable", Priority: 0},
			{ProviderID: "command", UpstreamModel: "command", Priority: 1},
		}})
	})
	token := signIn(t, env.authSvc, "affinity@b.cn")
	principal, err := env.authSvc.Authenticate(t.Context(), token)
	if err != nil {
		t.Fatal(err)
	}
	otherToken := signIn(t, env.authSvc, "other-affinity@b.cn")
	type observedRequest struct {
		header http.Header
		body   map[string]any
	}
	var observed []observedRequest
	env.proxy.client.Transport = testRoundTripper(func(r *http.Request) (*http.Response, error) {
		defer r.Body.Close()
		var body map[string]any
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			return nil, err
		}
		observed = append(observed, observedRequest{r.Header.Clone(), body})
		status, raw := http.StatusOK, `{"object":"response","status":"completed","output":[],"usage":{"total_tokens":5}}`
		if body["model"] == "unavailable" {
			status, raw = http.StatusServiceUnavailable, `{"error":{"message":"busy"}}`
		}
		return &http.Response{
			StatusCode: status,
			Header:     http.Header{"Content-Type": {"application/json"}},
			Body:       io.NopCloser(strings.NewReader(raw)),
		}, nil
	})
	call := func(credential, model, input, cacheKey string, headers map[string]string) {
		t.Helper()
		observed = nil
		body := fmt.Sprintf(`{"model":%q,"input":[{"role":"user","content":%q}],"prompt_cache_key":%s,"store":true,
			"reasoning":{"effort":"xhigh","summary":"auto"},"text":{"format":{"type":"json_object"},"verbosity":"low"},"parallel_tool_calls":true}`, model, input, cacheKey)
		resp := env.c.Do(http.MethodPost, "/v1/llm/responses", credential, strings.NewReader(body), headers)
		defer resp.Body.Close()
		if resp.StatusCode != http.StatusOK || len(observed) == 0 {
			t.Fatalf("%s 应成功转发，得到状态 %d、尝试 %d 次", model, resp.StatusCode, len(observed))
		}
	}
	check := func(i int, header string, key any) {
		t.Helper()
		got := observed[i]
		if got.header.Get("x-opencode-session") != header || got.body["prompt_cache_key"] != key || got.body["store"] != false {
			t.Fatalf("上游应收到会话头 %q、缓存键 %v、store=false，得到 %v、%v、%v",
				header, key, got.header.Get("x-opencode-session"), got.body["prompt_cache_key"], got.body["store"])
		}
		if got.header.Get("X-Zhixin-Session-Id") != "" || got.header.Get("X-DeepSeek-Harness-Session-Id") != "" {
			t.Fatal("上游不应收到客户端原始会话头")
		}
	}

	raw := "discussion-7"
	key := sessionKey(principal.UserID, &raw, maxSessionIDBytes)
	call(token, "opencode", "首条消息", `"discussion-7"`, nil)
	check(0, key, nil)
	call(token, "opencode", "压缩之后", `null`, map[string]string{"X-DeepSeek-Harness-Session-Id": raw})
	check(0, key, nil)
	call(token, "command", "压缩之后", `"fallback"`, map[string]string{"X-OpenCode-Session": raw})
	check(0, "", key)
	call(token, "command", "继续讨论", `"fallback"`, map[string]string{"X-Zhixin-Session-Id": raw, "X-OpenCode-Session": "other"})
	check(0, "", key)
	call(otherToken, "command", "另一个账号", `"discussion-7"`, nil)
	if got := observed[0].body["prompt_cache_key"]; got == nil || got == key || got == raw {
		t.Fatalf("账号之间的缓存键应隔离，得到 %v", got)
	}
	call(token, "other", "相似的地址", `"discussion-7"`, nil)
	check(0, "", nil)

	longSession := "ses_" + strings.Repeat("a", 64)
	call(token, "opencode", "OpenCode 会话", `null`, map[string]string{"X-Session-Affinity": longSession})
	check(0, sessionKey(principal.UserID, &longSession, maxClientSessionIDBytes), nil)
	call(token, "command", "回退到首条消息", `null`, nil)
	derivedKey := observed[0].body["prompt_cache_key"]
	if derivedKey == nil {
		t.Fatal("缺少标识时应从首条用户消息派生调度键")
	}
	call(token, "command", "回退到首条消息", `42`, map[string]string{"X-OpenCode-Session": strings.Repeat("x", maxClientSessionIDBytes+1)})
	check(0, "", derivedKey)

	call(token, "failover", "切换来源", `"discussion-7"`, nil)
	if len(observed) != 2 {
		t.Fatalf("应从 DeepSeek 官方切换到 Command Code，得到 %d 次尝试", len(observed))
	}
	check(0, "", nil)
	check(1, "", key)
	format := map[string]any{"type": "json_object"}
	if got := observed[0].body; !reflect.DeepEqual(got["reasoning"], map[string]any{"effort": "high"}) ||
		!reflect.DeepEqual(got["text"], map[string]any{"format": format}) || got["parallel_tool_calls"] != nil {
		t.Fatalf("DeepSeek 官方应收到支持的选项：%+v", got)
	}
	if got := observed[1].body; !reflect.DeepEqual(got["reasoning"], map[string]any{"effort": "xhigh", "summary": "auto"}) ||
		!reflect.DeepEqual(got["text"], map[string]any{"format": format, "verbosity": "low"}) || got["parallel_tool_calls"] != true {
		t.Fatalf("切换路由后应使用原始选项：%+v", got)
	}
}

func TestHandlerQuotaOverride(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, sseEvent(`{"type":"response.output_text.delta","delta":"答"}`))
		fmt.Fprint(w, "data: {\"type\":\"response.completed\",\"response\":{\"usage\":{\"total_tokens\":120}}}\n\n")

	}))
	defer upstream.Close()

	cfg := baseConfig()
	cfg.DailyMicroYuan = 65536
	env := newTestServer(t, cfg, func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "sk-server")
		putModel(t, c, ModelRecord{Name: "deepseek-flash", Kind: KindChat, Routes: []Route{{ProviderID: "up", UpstreamModel: "deepseek-flash"}}})
	})
	c, quota := env.c, env.quota
	tokens := authtest.SignUp(t, env.authSvc, "override@b.cn")
	token := tokens.AccessToken
	chat := map[string]any{
		"model": "deepseek-flash", "stream": true,
		"input": []any{map[string]any{"type": "message", "role": "user", "content": "hi"}},
	}

	// 默认额度够第一次请求：先按默认额度发一次，再降到不足一次预留，触发拒绝并
	// 记下拒绝时返回的额度。
	if code := c.JSON(http.MethodPost, "/v1/llm/responses", token, chat, nil); code != http.StatusOK {
		t.Fatalf("第一次请求应通过，得到 %d", code)
	}
	var p testutil.Problem
	quota.setDailyLimit(t, tokens.UserID, 100)
	if code := c.JSON(http.MethodPost, "/v1/llm/responses", token, chat, &p); code != http.StatusTooManyRequests || p.Code != string(httpx.CodeQuotaExceeded) {
		t.Fatalf("额度不足一次预留时应被拒：%d %+v", code, p)
	}

	// 调高这个账号之后，同样的用量不再被拒。
	quota.setDailyLimit(t, tokens.UserID, 20000)
	var q struct {
		Used       int64 `json:"used_points"`
		FreePoints int64 `json:"free_points"`
	}
	if code := c.JSON(http.MethodGet, "/v1/llm/quota", token, nil, &q); code != http.StatusOK || q.FreePoints != 20000 || q.Used != 51 {
		t.Fatalf("额度接口应返回调整后的值：%d %+v", code, q)
	}
	if code := c.JSON(http.MethodPost, "/v1/llm/responses", token, chat, nil); code != http.StatusOK {
		t.Fatalf("调整之后应通过，得到 %d", code)
	}

	// 调低之后立即生效，被拒时 extra 里带的是调整后的额度。
	quota.setDailyLimit(t, tokens.UserID, 100)
	if code := c.JSON(http.MethodPost, "/v1/llm/responses", token, chat, &p); code != http.StatusTooManyRequests {
		t.Fatalf("调低之后应被拒，得到 %d", code)
	}
	if got, _ := p.Extra["free_points"].(float64); got != 100 {
		t.Fatalf("被拒的额度应为调整后的 100，得到 %v", p.Extra)
	}
}

func TestHandlerLLMProxyWithoutSources(t *testing.T) {
	cfg := baseConfig()
	env := newTestServer(t, cfg, nil)
	token := signIn(t, env.authSvc, "a@b.cn")

	var p testutil.Problem
	if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", token, map[string]any{"model": "deepseek-flash"}, &p); code != http.StatusServiceUnavailable || p.Code != string(httpx.CodeUnavailable) {
		t.Fatalf("got %d %+v", code, p)
	}
	var list struct {
		Data []any `json:"data"`
	}
	if code := env.c.JSON(http.MethodGet, "/v1/llm/models", token, nil, &list); code != http.StatusOK || len(list.Data) != 0 {
		t.Fatalf("没有可用来源时模型列表应为空：%d %+v", code, list)
	}
}

// fakeSource 是一个可编程的上游：status 决定返回码，记录收到的模型名与 key。
type fakeSource struct {
	*httptest.Server
	calls  atomic.Int64
	status atomic.Int64
	mu     sync.Mutex
	models []string
	keys   []string
}

func newFakeSource(t *testing.T, tag string) *fakeSource {
	t.Helper()
	f := &fakeSource{}
	f.status.Store(http.StatusOK)
	f.Server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		f.calls.Add(1)
		var body struct {
			Model string `json:"model"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		f.mu.Lock()
		f.models = append(f.models, body.Model)
		f.keys = append(f.keys, r.Header.Get("Authorization"))
		f.mu.Unlock()
		status := int(f.status.Load())
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(status)
		if status != http.StatusOK {
			fmt.Fprintf(w, `{"error":{"message":"%s says %d"}}`, tag, status)
			return
		}
		fmt.Fprintf(w, `{"id":"resp_1","object":"response","output":[{"type":"message","content":[{"type":"output_text","text":"好"}]}],"usage":{"total_tokens":7},"tag":"%s"}`, tag)
	}))
	t.Cleanup(f.Close)
	return f
}

func TestChatFailsOverToNextSource(t *testing.T) {
	primary := newFakeSource(t, "primary")
	backup := newFakeSource(t, "backup")
	primary.status.Store(http.StatusServiceUnavailable)

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "primary", primary.URL, "sk-primary")
		putProvider(t, c, box, "backup", backup.URL, "sk-backup")
		putModel(t, c, ModelRecord{Name: "zhixin-chat", Kind: KindChat, Routes: []Route{
			{ProviderID: "primary", UpstreamModel: "deepseek-chat", Priority: 0},
			{ProviderID: "backup", UpstreamModel: "qwen-plus", Priority: 1},
		}})
	})
	tokens := authtest.SignUp(t, env.authSvc, "f@b.cn")
	token := tokens.AccessToken
	// 四次请求都按默认输出上限预留，额度要够整轮失败重试。
	env.quota.setDailyLimit(t, tokens.UserID, 200000)
	chat := map[string]any{"model": "zhixin-chat", "input": []any{}}

	for i := range 3 {
		var out struct {
			Tag string `json:"tag"`
		}
		if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", token, chat, &out); code != http.StatusOK || out.Tag != "backup" {
			t.Fatalf("第 %d 次应由备用来源回答：%d %+v", i+1, code, out)
		}
	}
	if primary.models[0] != "deepseek-chat" || backup.models[0] != "qwen-plus" {
		t.Fatalf("model 应换成来源侧名字：%v %v", primary.models, backup.models)
	}
	if primary.keys[0] != "Bearer sk-primary" || backup.keys[0] != "Bearer sk-backup" {
		t.Fatalf("各来源应收到自己的 key：%v %v", primary.keys, backup.keys)
	}
	// HTTP 503 可能是模型故障，连续三次后只冷却这条路由。
	model, _ := env.proxy.router.current().model("zhixin-chat")
	states := env.proxy.router.health.modelViews(model)
	if states[0].route.phase != healthCooling || states[0].source.phase != healthReady {
		t.Fatalf("主路由应单独进入冷却：%+v", states[0])
	}
	before := primary.calls.Load()
	env.c.JSON(http.MethodPost, "/v1/llm/responses", token, chat, nil)
	if primary.calls.Load() != before {
		t.Fatal("冷却中的来源不应先被尝试")
	}
	var used struct {
		Used int64 `json:"used_points"`
	}
	env.c.JSON(http.MethodGet, "/v1/llm/quota", token, nil, &used)
	if used.Used != 4*34 {
		t.Fatalf("503 与 400 没有产生用量，只应记 4 次成功回答合计 136 个积分单位：%+v", used)
	}
}

func TestChatPassesThroughClientErrorsWithoutFailover(t *testing.T) {
	primary := newFakeSource(t, "primary")
	backup := newFakeSource(t, "backup")
	primary.status.Store(http.StatusBadRequest)

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "primary", primary.URL, "sk-primary")
		putProvider(t, c, box, "backup", backup.URL, "sk-backup")
		putModel(t, c, ModelRecord{Name: "zhixin-chat", Kind: KindChat, Routes: []Route{
			{ProviderID: "primary", UpstreamModel: "a"}, {ProviderID: "backup", UpstreamModel: "b", Priority: 1},
		}})
	})
	token := signIn(t, env.authSvc, "g@b.cn")
	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token, strings.NewReader(`{"model":"zhixin-chat","input":[]}`), nil)
	body := testutil.ReadBody(t, resp)
	if resp.StatusCode != http.StatusBadRequest || strings.Contains(string(body), "primary says 400") {
		t.Fatalf("400 应保留状态并替换响应体：%d %s", resp.StatusCode, body)
	}
	if backup.calls.Load() != 0 {
		t.Fatal("请求本身有问题时不应换来源")
	}

	// 最后一个来源也失败时，把它的状态与响应体交给客户端。
	primary.status.Store(http.StatusTooManyRequests)
	backup.status.Store(http.StatusInternalServerError)
	resp = env.c.Do(http.MethodPost, "/v1/llm/responses", token, strings.NewReader(`{"model":"zhixin-chat","input":[]}`), nil)
	body = testutil.ReadBody(t, resp)
	if resp.StatusCode != http.StatusInternalServerError || strings.Contains(string(body), "backup says 500") {
		t.Fatalf("全部失败时应保留最后一个来源的状态：%d %s", resp.StatusCode, body)
	}
}

// 402 表示凭据背后的账户没有余额或额度：同一来源的其他路由会一起失败，所以
// 跳过这个来源的剩余候选并换下一条路由，不把 402 交给客户端（ADR-0075）。
func TestChatPaymentRequiredSkipsSourceRoutes(t *testing.T) {
	source := newFakeSource(t, "primary")
	backup := newFakeSource(t, "backup")
	source.status.Store(http.StatusPaymentRequired)

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "primary", source.URL, "sk-primary")
		putProvider(t, c, box, "backup", backup.URL, "sk-backup")
		putModel(t, c, ModelRecord{Name: "zhixin-chat", Kind: KindChat, Routes: []Route{
			{ProviderID: "primary", UpstreamModel: "a"},
			{ProviderID: "primary", UpstreamModel: "b"},
			{ProviderID: "backup", UpstreamModel: "c", Priority: 1},
		}})
	})
	token := signIn(t, env.authSvc, "pay@b.cn")
	var out struct {
		Tag string `json:"tag"`
	}
	if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", token, map[string]any{"model": "zhixin-chat", "input": []any{}}, &out); code != http.StatusOK || out.Tag != "backup" {
		t.Fatalf("402 应换到备用来源：%d %+v", code, out)
	}
	if got := source.calls.Load(); got != 1 {
		t.Fatalf("同一来源的其余候选应跳过，实际尝试了 %d 次", got)
	}
}

func TestChatErrorMediaTypePreservesSourceFailureAndRetryAfter(t *testing.T) {
	var primaryHits atomic.Int64
	primary := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		primaryHits.Add(1)
		w.Header().Set("Content-Type", "text/html")
		w.WriteHeader(http.StatusPaymentRequired)
	}))
	defer primary.Close()
	backup := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/problem+json")
		w.Header().Set("Retry-After", "9")
		w.WriteHeader(http.StatusTooManyRequests)
	}))
	defer backup.Close()
	cfg := baseConfig()
	cfg.MaxAttempts = 2
	env := newTestServer(t, cfg, func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "primary", primary.URL, "k1")
		putProvider(t, c, box, "backup", backup.URL, "k2")
		putModel(t, c, ModelRecord{Name: "m", Kind: KindChat, Routes: []Route{
			{ProviderID: "primary", UpstreamModel: "a"},
			{ProviderID: "primary", UpstreamModel: "b"},
			{ProviderID: "backup", UpstreamModel: "c", Priority: 1},
		}})
	})
	token := signIn(t, env.authSvc, "error-type@example.test")
	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token, bytes.NewReader(chatBody(false)), nil)
	problem := testutil.ReadProblem(t, resp)
	if primaryHits.Load() != 1 || resp.StatusCode != http.StatusTooManyRequests ||
		problem.Code != string(httpx.CodeRateLimited) || resp.Header.Get("Retry-After") != "9" {
		t.Fatalf("402 后应跳过同来源路由并保留备用来源的限流信息，实际尝试 %d 次，HTTP %d %v %+v",
			primaryHits.Load(), resp.StatusCode, resp.Header, problem)
	}
}

func TestHTTPFailureScopes(t *testing.T) {
	cases := []struct {
		status int
		scope  failureScope
		reason string
	}{
		{http.StatusUnauthorized, sourceFailure, "401 被拒的是共用凭据"},
		{http.StatusPaymentRequired, sourceFailure, "402 是账户欠费，同一来源都会失败"},
		{http.StatusTooManyRequests, routeFailure, "429 可能只与这条路由有关"},
		{http.StatusBadRequest, noHealthFailure, "400 说明请求本身有问题"},
	}
	for _, tc := range cases {
		if got := httpFailure(tc.status, "").scope; got != tc.scope {
			t.Fatalf("%d：%s，得到的故障范围是 %v", tc.status, tc.reason, got)
		}
	}
}

func TestChatUnreachableSourcesGive502(t *testing.T) {
	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "dead", "http://127.0.0.1:1", "sk-dead")
		putModel(t, c, ModelRecord{Name: "m", Kind: KindChat, Routes: []Route{{ProviderID: "dead", UpstreamModel: "x"}}})
	})
	token := signIn(t, env.authSvc, "h@b.cn")
	var p testutil.Problem
	if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", token, map[string]any{"model": "m", "input": []any{}}, &p); code != http.StatusBadGateway || p.Code != string(httpx.CodeUpstreamFailed) {
		t.Fatalf("got %d %+v", code, p)
	}
}

func TestChatConnectionFailureSkipsSiblingRoutes(t *testing.T) {
	backup := newFakeSource(t, "backup")
	const unavailable = "127.0.0.1:1"
	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "primary", "http://"+unavailable, "sk-primary")
		putProvider(t, c, box, "backup", backup.URL, "sk-backup")
		putModel(t, c, ModelRecord{Name: "m", Kind: KindChat, Routes: []Route{
			{ProviderID: "primary", UpstreamModel: "a", Priority: 0},
			{ProviderID: "primary", UpstreamModel: "b", Priority: 1},
			{ProviderID: "primary", UpstreamModel: "c", Priority: 2},
			{ProviderID: "backup", UpstreamModel: "d", Priority: 3},
		}})
	})
	// 某些网络环境会先接通已关闭的端口再断开。直接模拟拨号失败，
	// 以便区分连接失败与读取响应失败，备用来源仍走实际的 HTTP 请求。
	transport := env.proxy.client.Transport.(*http.Transport)
	dial := transport.DialContext
	var primaryCalls atomic.Int32
	transport.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
		if addr == unavailable {
			primaryCalls.Add(1)
			return nil, errors.New("模拟拨号失败")
		}
		return dial(ctx, network, addr)
	}
	token := signIn(t, env.authSvc, "connect@example.test")
	var out struct{ Tag string }
	if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", token, map[string]any{"model": "m", "input": []any{}}, &out); code != http.StatusOK || out.Tag != "backup" {
		t.Fatalf("连接失败后应跳过同来源路由并调用备用来源：%d %+v", code, out)
	}
	health := env.proxy.router.health.view(healthKey{provider: "primary"})
	if health.failures != 1 || primaryCalls.Load() != 1 {
		t.Fatalf("主来源只应尝试一次：拨号 %d，健康状态 %+v", primaryCalls.Load(), health)
	}
	env.proxy.cfg.MaxAttempts = 1
	if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", token, map[string]any{"model": "m", "input": []any{}}, nil); code != http.StatusBadGateway || primaryCalls.Load() != 2 || backup.calls.Load() != 1 {
		t.Fatalf("实际尝试用完后应停止切换：状态 %d，主来源共拨号 %d，备用调用 %d", code, primaryCalls.Load(), backup.calls.Load())
	}
}

func TestChatUpstreamRateLimitPassesRetryAfter(t *testing.T) {
	limited := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Retry-After", "7")
		w.WriteHeader(http.StatusTooManyRequests)
	}))
	defer limited.Close()
	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "limited", limited.URL, "sk-limited")
		putModel(t, c, ModelRecord{Name: "m", Kind: KindChat, Routes: []Route{
			{ProviderID: "limited", UpstreamModel: "a"},
		}})
	})
	token := signIn(t, env.authSvc, "busy@example.test")
	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token,
		strings.NewReader(`{"model":"m","input":[]}`), map[string]string{"Content-Type": "application/json"})
	defer resp.Body.Close()
	problem := testutil.ReadProblem(t, resp)
	if resp.StatusCode != http.StatusTooManyRequests || problem.Code != string(httpx.CodeRateLimited) {
		t.Fatalf("上游限流应转成 429 rate_limited：%d %+v", resp.StatusCode, problem)
	}
	if got := resp.Header.Get("Retry-After"); got != "7" {
		t.Fatalf("Retry-After 应原样转给客户端，得到 %q", got)
	}
}

func TestCandidatesOrder(t *testing.T) {
	a := &liveProvider{ProviderRecord: ProviderRecord{ID: "a", Enabled: true}}
	b := &liveProvider{ProviderRecord: ProviderRecord{ID: "b", Enabled: true}}
	c := &liveProvider{ProviderRecord: ProviderRecord{ID: "c", Enabled: true}}
	off := &liveProvider{ProviderRecord: ProviderRecord{ID: "off", Enabled: false}}
	broken := &liveProvider{ProviderRecord: ProviderRecord{ID: "broken", Enabled: true}, KeyBroken: true}
	m := &liveModel{ModelRecord: ModelRecord{Enabled: true}, Live: []liveRoute{
		{Route: Route{Priority: 5, Weight: 1, Enabled: true}, Provider: c},
		{Route: Route{Priority: 0, Weight: 1, Enabled: true}, Provider: off},
		{Route: Route{Priority: 0, Weight: 1, Enabled: true}, Provider: a},
		{Route: Route{Priority: 0, Weight: 1, Enabled: false}, Provider: b},
		{Route: Route{Priority: 1, Weight: 1, Enabled: true}, Provider: b},
		{Route: Route{Priority: 0, Weight: 1, Enabled: true}, Provider: broken},
	}}
	now := time.Now()
	r := &Router{health: newHealthBookWithoutJitter(func() time.Time { return now }), shuffle: func([]liveRoute) {}}
	ids := func(rs []liveRoute) string {
		var s []string
		for _, rt := range rs {
			s = append(s, rt.Provider.ID)
		}
		return strings.Join(s, ",")
	}
	if got := ids(r.candidates(m, "", capabilities{})); got != "a,b,c" {
		t.Fatalf("按优先级排列并跳过停用与 key 损坏的来源：%s", got)
	}
	for range coolAfterFailures {
		lease, ok := r.health.acquire(m, m.Live[2], false)
		if !ok {
			t.Fatal("冷却前应能尝试")
		}
		r.health.complete(lease, false, healthOutcome{reason: "无法连接", scope: sourceFailure})
	}
	if got := ids(r.candidates(m, "", capabilities{})); got != "b,c" {
		t.Fatalf("冷却中的来源应跳过：%s", got)
	}
	now = now.Add(coolBase)
	if got := ids(r.candidates(m, "", capabilities{})); got != "a,b,c" {
		t.Fatalf("冷却到期后按原优先级试探：%s", got)
	}
}

func TestWeightedShuffleFavoursHeavierRoutes(t *testing.T) {
	heavy := &liveProvider{ProviderRecord: ProviderRecord{ID: "heavy"}}
	light := &liveProvider{ProviderRecord: ProviderRecord{ID: "light"}}
	first := map[string]int{}
	for range 2000 {
		rs := []liveRoute{{Route: Route{Weight: 1}, Provider: light}, {Route: Route{Weight: 9}, Provider: heavy}}
		weightedShuffle(rs)
		first[rs[0].Provider.ID]++
	}
	// 权重 9:1，重的一条排第一的概率是 0.9；给足余量避免偶发失败。
	if first["heavy"] < 1600 || first["light"] < 80 {
		t.Fatalf("权重分流不符合预期：%v", first)
	}
}

func TestBrokenKeyMakesModelUnavailable(t *testing.T) {
	src := newFakeSource(t, "x")
	env := newTestServer(t, baseConfig(), func(c Catalog, _ *config.Box) {
		// 用另一把密钥加密：当前密钥解不开。
		putProvider(t, c, config.Random(), "p", src.URL, "sk-other")
		putModel(t, c, ModelRecord{Name: "m", Kind: KindChat, Routes: []Route{{ProviderID: "p", UpstreamModel: "x"}}})
	})
	token := signIn(t, env.authSvc, "k@b.cn")
	var p testutil.Problem
	if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", token, map[string]any{"model": "m", "input": []any{}}, &p); code != http.StatusBadRequest || p.Code != string(httpx.CodeModelNotAllowed) {
		t.Fatalf("key 无法解密时模型不可用：%d %+v", code, p)
	}
	if src.calls.Load() != 0 {
		t.Fatal("不应带着空 key 去请求来源")
	}
}

// embedSource 返回的向量第一个分量是来源编号，第二个分量是输入 text-N 里的
// N，便于核对合并顺序与来源。data 按倒序返回，核对服务端按 index 排序。
type embedSource struct {
	*httptest.Server
	calls   atomic.Int64
	batches [][]string
	mu      sync.Mutex
	failOn  int // 第几次调用返回 500，0 表示不失败
	dims    int
	noUsage bool
}

func newEmbedSource(t *testing.T, tag float64, dims int) *embedSource {
	t.Helper()
	e := &embedSource{dims: dims}
	e.Server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := e.calls.Add(1)
		var body struct {
			Model string   `json:"model"`
			Input []string `json:"input"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		e.mu.Lock()
		e.batches = append(e.batches, body.Input)
		e.mu.Unlock()
		if e.failOn != 0 && int(n) == e.failOn {
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
		var data []string
		for i := len(body.Input) - 1; i >= 0; i-- {
			vec := make([]string, e.dims)
			for d := range vec {
				vec[d] = "0"
			}
			vec[0] = fmt.Sprint(tag)
			vec[1] = body.Input[i][len("text-"):]
			data = append(data, fmt.Sprintf(`{"object":"embedding","index":%d,"embedding":[%s]}`, i, strings.Join(vec, ",")))
		}
		usage := fmt.Sprintf(`,"usage":{"prompt_tokens":%d,"total_tokens":%d}`, 3*len(body.Input), 3*len(body.Input))
		if e.noUsage {
			usage = ""
		}
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprintf(w, `{"object":"list","model":"%s","data":[%s]%s}`, body.Model, strings.Join(data, ","), usage)
	}))
	t.Cleanup(e.Close)
	return e
}

type embedOut struct {
	Model string `json:"model"`
	Data  []struct {
		Index     int       `json:"index"`
		Embedding []float64 `json:"embedding"`
	} `json:"data"`
	Usage struct {
		TotalTokens int64 `json:"total_tokens"`
	} `json:"usage"`
}

func inputs(n int) []string {
	out := make([]string, n)
	for i := range out {
		out[i] = fmt.Sprintf("text-%d", i)
	}
	return out
}

func TestEmbeddingsSplitAndMerge(t *testing.T) {
	src := newEmbedSource(t, 1, 4)
	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "sf", src.URL, "sk-sf")
		putModel(t, c, ModelRecord{Name: "zhixin-embed", Kind: KindEmbedding, Dimensions: 4, Routes: []Route{
			{ProviderID: "sf", UpstreamModel: "BAAI/bge-m3", MaxBatch: 2},
		}})
	})
	token := signIn(t, env.authSvc, "e@b.cn")

	var out embedOut
	if code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token, map[string]any{"model": "zhixin-embed", "input": inputs(5), "purpose": "document"}, &out); code != http.StatusOK {
		t.Fatalf("embeddings: %d", code)
	}
	if src.calls.Load() != 3 {
		t.Fatalf("5 条按每批 2 条应拆成 3 批，实际 %d", src.calls.Load())
	}
	if out.Model != "zhixin-embed" || len(out.Data) != 5 {
		t.Fatalf("响应：%+v", out)
	}
	for i, d := range out.Data {
		if d.Index != i || len(d.Embedding) != 4 {
			t.Fatalf("第 %d 条：%+v", i, d)
		}
	}
	// 第二个分量是输入的编号：来源按倒序返回，合并之后仍按原顺序排列。
	for i, d := range out.Data {
		if d.Embedding[1] != float64(i) {
			t.Fatalf("合并顺序不对：第 %d 条 %v", i, d.Embedding)
		}
	}
	if out.Usage.TotalTokens != 15 {
		t.Fatalf("用量应合计：%+v", out.Usage)
	}

	var q struct {
		Used    int64 `json:"used_points"`
		EmbUsed int64 `json:"embedding_used_points"`
	}
	env.c.JSON(http.MethodGet, "/v1/llm/quota", token, nil, &q)
	if q.Used != 2 || q.EmbUsed != 2 {
		t.Fatalf("嵌入用量应进入共享合计：%+v", q)
	}

	var list struct {
		Data []struct {
			ID         string `json:"id"`
			Kind       string `json:"kind"`
			Dimensions int    `json:"dimensions"`
		} `json:"data"`
	}
	env.c.JSON(http.MethodGet, "/v1/llm/models", token, nil, &list)
	if len(list.Data) != 1 || list.Data[0].Kind != "embedding" || list.Data[0].Dimensions != 4 {
		t.Fatalf("模型列表应带种类与维度：%+v", list)
	}

	// 单个字符串也接受。
	if code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token, map[string]any{"model": "zhixin-embed", "input": "text-9", "purpose": "document"}, &out); code != http.StatusOK || len(out.Data) != 1 {
		t.Fatalf("single input: %d %+v", code, out)
	}
	// 聊天接口不接受嵌入模型。
	var p testutil.Problem
	if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", token, map[string]any{"model": "zhixin-embed"}, &p); code != http.StatusBadRequest || p.Code != string(httpx.CodeModelNotAllowed) {
		t.Fatalf("嵌入模型不能用于聊天：%d %+v", code, p)
	}
}

func TestEmbeddingsFailoverRedoesWholeRequest(t *testing.T) {
	first := newEmbedSource(t, 1, 4)
	first.failOn = 2 // 第二批失败
	second := newEmbedSource(t, 2, 4)
	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "one", first.URL, "sk-1")
		putProvider(t, c, box, "two", second.URL, "sk-2")
		putModel(t, c, ModelRecord{Name: "emb", Kind: KindEmbedding, Routes: []Route{
			{ProviderID: "one", UpstreamModel: "bge-m3", MaxBatch: 2},
			{ProviderID: "two", UpstreamModel: "bge-m3", MaxBatch: 4, Priority: 1},
		}})
	})
	token := signIn(t, env.authSvc, "ef@b.cn")
	var out embedOut
	if code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token, map[string]any{"model": "emb", "input": inputs(4), "purpose": "document"}, &out); code != http.StatusOK {
		t.Fatalf("embeddings: %d", code)
	}
	for _, d := range out.Data {
		if d.Embedding[0] != 2 {
			t.Fatalf("一批失败后整次请求应改由第二个来源完成，不能混用：%+v", out.Data)
		}
	}
	if second.calls.Load() != 1 {
		t.Fatalf("第二个来源每批 4 条，应只调用一次：%d", second.calls.Load())
	}
}

func TestEmbeddingsSharedCredentialFailureLeavesAttemptForBackup(t *testing.T) {
	var rejected atomic.Int64
	primary := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		rejected.Add(1)
		w.WriteHeader(http.StatusUnauthorized)
	}))
	defer primary.Close()
	backup := newEmbedSource(t, 2, 4)
	cfg := baseConfig()
	cfg.MaxAttempts = 2
	env := newTestServer(t, cfg, func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "primary", primary.URL, "sk-1")
		putProvider(t, c, box, "backup", backup.URL, "sk-2")
		putModel(t, c, ModelRecord{Name: "emb", Kind: KindEmbedding, Dimensions: 4, Routes: []Route{
			{ProviderID: "primary", UpstreamModel: "first"},
			{ProviderID: "primary", UpstreamModel: "second", Priority: 1},
			{ProviderID: "backup", UpstreamModel: "backup", Priority: 2},
		}})
	})
	token := signIn(t, env.authSvc, "embed-retry@example.test")
	var out embedOut
	if code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token, map[string]any{"model": "emb", "input": inputs(1), "purpose": "document"}, &out); code != http.StatusOK || len(out.Data) != 1 || len(out.Data[0].Embedding) != 4 || out.Data[0].Embedding[0] != 2 {
		t.Fatalf("共享密钥被拒后应切换到备用来源：%d %+v", code, out)
	}
	if rejected.Load() != 1 || backup.calls.Load() != 1 {
		t.Fatalf("unexpected attempt count: primary %d, backup %d", rejected.Load(), backup.calls.Load())
	}
}

func TestEmbeddingsDimensionMismatchTriesNextSource(t *testing.T) {
	wrong := newEmbedSource(t, 1, 3)
	right := newEmbedSource(t, 2, 4)
	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "wrong", wrong.URL, "sk-1")
		putProvider(t, c, box, "right", right.URL, "sk-2")
		putModel(t, c, ModelRecord{Name: "emb", Kind: KindEmbedding, Dimensions: 4, Routes: []Route{
			{ProviderID: "wrong", UpstreamModel: "m"}, {ProviderID: "right", UpstreamModel: "m", Priority: 1},
		}})
	})
	token := signIn(t, env.authSvc, "ed@b.cn")
	var out embedOut
	if code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token, map[string]any{"model": "emb", "input": inputs(2), "purpose": "document"}, &out); code != http.StatusOK || out.Data[0].Embedding[0] != 2 {
		t.Fatalf("维度不符应换来源：%d %+v", code, out)
	}
	if h := env.proxy.router.health.view(healthKey{provider: "wrong", model: "emb", upstream: "m", kind: KindEmbedding}); h.failures != 1 || !strings.Contains(h.lastError, "dimensions") {
		t.Fatalf("维度不符应记为路由失败：%+v", h)
	}
}

func TestEmbeddingsInputValidation(t *testing.T) {
	src := newEmbedSource(t, 1, 4)
	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "p", src.URL, "sk")
		putModel(t, c, ModelRecord{Name: "emb", Kind: KindEmbedding, Routes: []Route{{ProviderID: "p", UpstreamModel: "m"}}})
	})
	token := signIn(t, env.authSvc, "ev@b.cn")
	for _, in := range []any{nil, "", []string{}, []string{"a", ""}, []int{1, 2}, inputs(9)} {
		var p testutil.Problem
		body := map[string]any{"model": "emb", "purpose": "document"}
		if in != nil {
			body["input"] = in
		}
		if code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token, body, &p); code != http.StatusBadRequest || p.Code != string(httpx.CodeInvalidRequest) {
			t.Fatalf("input %v: %d %+v", in, code, p)
		}
	}
	if src.calls.Load() != 0 {
		t.Fatal("不合法的输入不应转发")
	}
}

// TestEmbeddingsWithoutUsageBillsDeliveredInput 核对来源回了 2xx 却没有 usage 时结算记
// 0：估算的输入只进路由统计的估算列，既不扣账号额度，也不写进返回给客户端的
// usage（ADR-0084）。两条输入（text-1 与 text-22）估算共 9 个 Token，估算列记 9，
// Token 列仍是 0。
func TestEmbeddingsWithoutUsageBillsDeliveredInput(t *testing.T) {
	src := newEmbedSource(t, 1, 4)
	src.noUsage = true
	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "p", src.URL, "sk")
		putModel(t, c, ModelRecord{Name: "emb", Kind: KindEmbedding, Routes: []Route{{ProviderID: "p", UpstreamModel: "m"}}})
	})
	token := signIn(t, env.authSvc, "no-usage@b.cn")

	var out embedOut
	if code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token,
		map[string]any{"model": "emb", "input": []string{"text-1", "text-22"}, "purpose": "document"}, &out); code != http.StatusOK {
		t.Fatalf("embeddings: %d", code)
	}
	if out.Usage.TotalTokens != 0 {
		t.Fatalf("没有来源用量时响应里的 usage 应为 0：%+v", out.Usage)
	}
	var q struct {
		Used    int64 `json:"used_points"`
		EmbUsed int64 `json:"embedding_used_points"`
	}
	env.c.JSON(http.MethodGet, "/v1/llm/quota", token, nil, &q)
	if q.Used != 1 || q.EmbUsed != 1 {
		t.Fatalf("缺少供应商用量时依照成功返回的文本计量：%+v", q)
	}
	records := env.log.routeUsage(t)
	if len(records) != 1 {
		t.Fatalf("应有一条路由用量的日志，得到 %+v", records)
	}
	row := records[0]
	if usageInt(t, row, "tokens") != 0 || usageInt(t, row, "estimated_tokens") != 9 ||
		usageString(t, row, "outcome") != "success" {
		t.Fatalf("估算量应只进估算字段：%+v", row)
	}
}

// TestEmbeddingsDoNotBillFailures 核对连接失败、来源拒绝与响应读不出来都不按
// 输入估算扣额度：三条路径的批次都记 0，估算的 16 个 Token 只进统计的估算列。
func TestEmbeddingsDoNotBillFailures(t *testing.T) {
	closed := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {}))
	closedURL := closed.URL
	closed.Close()

	cases := []struct {
		name string
		url  string
	}{
		{"connection", closedURL},
		{"rejected", ""},
		{"truncated", ""},
	}
	rejected := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusBadGateway)
		fmt.Fprint(w, `{"error":{"message":"bad gateway"}}`)
	}))
	defer rejected.Close()
	truncated := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Content-Length", "4096")
		fmt.Fprint(w, `{"object":"list","data":[`)
	}))
	defer truncated.Close()
	cases[1].url, cases[2].url = rejected.URL, truncated.URL

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
				putProvider(t, c, box, "p", tc.url, "sk")
				putModel(t, c, ModelRecord{Name: "emb", Kind: KindEmbedding, Routes: []Route{{ProviderID: "p", UpstreamModel: "m"}}})
			})
			token := signIn(t, env.authSvc, tc.name+"@b.cn")

			var p testutil.Problem
			if code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token,
				map[string]any{"model": "emb", "input": inputs(4), "purpose": "document"}, &p); code != http.StatusBadGateway {
				t.Fatalf("三批都失败时应回 502：%d %+v", code, p)
			}
			var q struct {
				Used    int64 `json:"used_points"`
				EmbUsed int64 `json:"embedding_used_points"`
			}
			env.c.JSON(http.MethodGet, "/v1/llm/quota", token, nil, &q)
			if q.Used != 0 || q.EmbUsed != 0 {
				t.Fatalf("失败不应扣额度：%+v", q)
			}
			records := env.log.routeUsage(t)
			if len(records) != 1 {
				t.Fatalf("应有一条路由用量的日志，得到 %+v", records)
			}
			row := records[0]
			if usageInt(t, row, "tokens") != 0 || usageInt(t, row, "estimated_tokens") != 16 ||
				usageString(t, row, "outcome") != "failed" {
				t.Fatalf("估算量应只进估算字段：%+v", row)
			}
		})
	}
}

func TestEmbeddingUsesSharedQuotaAndPrice(t *testing.T) {
	src := newEmbedSource(t, 1, 4)
	cfg := baseConfig()
	cfg.DailyMicroYuan = 11
	env := newTestServer(t, cfg, func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "p", src.URL, "sk")
		putModel(t, c, ModelRecord{Name: "emb", Kind: KindEmbedding, Routes: []Route{
			{ProviderID: "p", UpstreamModel: "m", InputPrice: ptr64(250_000)},
		}})
	})
	tokens := authtest.SignUp(t, env.authSvc, "eq@b.cn")
	token := tokens.AccessToken
	if err := env.quota.Settle(context.Background(), tokens.UserID, env.proxy.day(), KindChat, "", 0, 10, Usage{}, attemptOf(false)); err != nil {
		t.Fatal(err)
	}
	body := map[string]any{"model": "emb", "input": inputs(2), "purpose": "document"}
	if code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token, body, nil); code != http.StatusOK {
		t.Fatalf("first: %d", code)
	}
	var quota api.LLMQuota
	if code := env.c.JSON(http.MethodGet, "/v1/llm/quota", token, nil, &quota); code != http.StatusOK ||
		quota.UsedPoints != 11 || quota.EmbeddingUsedPoints != 1 || quota.ChatUsedPoints != 10 || quota.FreePoints != 11 {
		t.Fatalf("共享合计应为聊天 10 加嵌入 1 个积分单位，得到 %d %+v", code, quota)
	}
	var p testutil.Problem
	if code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token, body, &p); code != http.StatusTooManyRequests || p.Extra["kind"] != "embedding" {
		t.Fatalf("共享额度用完应 429：%d %+v", code, p)
	}
	env.quota.setDailyLimit(t, tokens.UserID, 1000)
	if code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token, body, nil); code != http.StatusOK {
		t.Fatalf("调高共享额度后应通过：%d", code)
	}
}

func TestArrayLen(t *testing.T) {
	for in, want := range map[string]int{`[]`: 0, `[ ]`: 0, `[1]`: 1, `[0.1,-2e-3, 3]`: 3, `"AAAA"`: -1} {
		if got := arrayLen(json.RawMessage(in)); got != want {
			t.Fatalf("%s: got %d want %d", in, got, want)
		}
	}
}

func TestStreamEstimatesWithoutUsage(t *testing.T) {
	var gotPath string
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotPath = r.URL.Path
		var body map[string]any
		_ = json.NewDecoder(r.Body).Decode(&body)
		if _, ok := body["stream_options"]; ok {
			t.Errorf("Responses 没有 stream_options，不应转发：%+v", body)
		}
		if body["max_output_tokens"] == nil {
			t.Errorf("没给输出上限时应由服务端补上：%+v", body)
		}
		w.Header().Set("Content-Type", "text/event-stream")
		// 不带 usage：服务端应按字节估算。
		fmt.Fprint(w, "data: {\"type\":\"response.output_text.delta\",\"delta\":\"一二三四五六七八九十\"}\n\n")
		fmt.Fprint(w, "data: {\"type\":\"response.completed\",\"response\":{}}\n\n")
	}))
	defer upstream.Close()
	cfg := baseConfig()
	env := newTestServer(t, cfg, func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "sk")
		putModel(t, c, ModelRecord{Name: "m", Kind: KindChat, Routes: []Route{{ProviderID: "up", UpstreamModel: "m"}}})
	})
	token := signIn(t, env.authSvc, "su@b.cn")
	req := map[string]any{"model": "m", "stream": true, "input": []any{}}
	b, _ := json.Marshal(req)
	body := testutil.ReadBody(t, env.c.Do(http.MethodPost, "/v1/llm/responses", token, bytes.NewReader(b), nil))
	if !strings.Contains(string(body), "response.completed") {
		t.Fatalf("结束事件应原样转发：%s", body)
	}
	if gotPath != "/responses" {
		t.Fatalf("应转发到来源的 /responses：%s", gotPath)
	}
}

func TestRejectedServerKeyIsNotPassedThrough(t *testing.T) {
	src := newFakeSource(t, "org-secret")
	src.status.Store(http.StatusUnauthorized)
	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "p", src.URL, "sk")
		putModel(t, c, ModelRecord{Name: "m", Kind: KindChat, Routes: []Route{{ProviderID: "p", UpstreamModel: "x"}}})
	})
	token := signIn(t, env.authSvc, "kr@b.cn")
	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token, strings.NewReader(`{"model":"m","input":[]}`), nil)
	body := testutil.ReadBody(t, resp)
	if resp.StatusCode != http.StatusBadGateway || strings.Contains(string(body), "org-secret") {
		t.Fatalf("key 被拒应返回 502 且不转发提供方的错误体：%d %s", resp.StatusCode, body)
	}
}

func TestEmbeddingsRejectConflictingDimensions(t *testing.T) {
	src := newEmbedSource(t, 1, 4)
	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "p", src.URL, "sk")
		putModel(t, c, ModelRecord{Name: "emb", Kind: KindEmbedding, Dimensions: 4, Routes: []Route{{ProviderID: "p", UpstreamModel: "m"}}})
	})
	token := signIn(t, env.authSvc, "dm@b.cn")
	var p testutil.Problem
	if code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token, map[string]any{"model": "emb", "input": "text-1", "purpose": "document", "dimensions": 3}, &p); code != http.StatusBadRequest {
		t.Fatalf("与配置不一致的 dimensions 应 400：%d %+v", code, p)
	}
	if src.calls.Load() != 0 {
		t.Fatal("不应转发")
	}
	if code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token, map[string]any{"model": "emb", "input": "text-1", "purpose": "document", "dimensions": 4}, nil); code != http.StatusOK {
		t.Fatalf("一致的 dimensions 可以通过：%d", code)
	}
}

func TestParseEmbedChunkIndexRules(t *testing.T) {
	cases := map[string]bool{
		`{"data":[{"embedding":[1]},{"embedding":[2]}]}`:                         true,  // 全部省略
		`{"data":[{"index":0,"embedding":[1]},{"index":0,"embedding":[2]}]}`:     true,  // 全部为 0
		`{"data":[{"index":1,"embedding":[2]},{"index":0,"embedding":[1]}]}`:     true,  // 乱序但完整
		`{"data":[{"index":1,"embedding":[2]},{"index":1,"embedding":[1]}]}`:     false, // 重复
		`{"data":[{"index":0,"embedding":[1]},{"index":5,"embedding":[2]}]}`:     false, // 越界
		`{"data":[{"index":0,"embedding":[1]},{"index":1,"embedding":null}]}`:    false, // 缺向量
		`{"data":[{"index":0,"embedding":[1,2]},{"index":1,"embedding":[1,2]}]}`: false, // 维度不符
	}
	for body, ok := range cases {
		_, err := parseEmbedChunk([]byte(body), 2, 1)
		if (err == nil) != ok {
			t.Fatalf("%s: ok=%v err=%v", body, ok, err)
		}
	}
}

func newHardeningTestServer(t *testing.T, cfg config.LLMConfig, upstreamURL string) (*testutil.Client, *auth.Service, *TestStore, *Proxy) {
	t.Helper()
	quota := OpenTestStore(t)
	authSvc := auth.NewService(quota, time.Hour, 24*time.Hour)
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	catalog := quota
	ctx := context.Background()
	if err := catalog.PutProvider(ctx, ProviderRecord{UpdatedAt: time.Now(), ID: "up", Name: "up", BaseURL: upstreamURL, Enabled: true}); err != nil {
		t.Fatal(err)
	}
	putModel(t, catalog, ModelRecord{Name: "deepseek-flash", Kind: KindChat, Routes: []Route{{ProviderID: "up", UpstreamModel: "deepseek-flash"}}})
	router := NewRouter(catalog, nil, log)
	if err := router.Reload(ctx); err != nil {
		t.Fatal(err)
	}
	proxy := NewRoutedHandler(cfg, router, quota, quota, time.UTC, log)
	return testutil.NewClient(t, testutil.NewServer(
		testAPI{p: proxy},
		auth.Middleware(authSvc, log),
	)), authSvc, quota, proxy
}

// signIn 注册一个测试账号并返回访问令牌。
type failingReader struct{}

func (failingReader) Read([]byte) (int, error) { return 0, errors.New("请求体不应被读取") }

// TestHandlerConcurrencyLimit 核对同一账号的第 n+1 个在途请求在读取请求体之前
// 被 429 挡下，名额归还之后同一个账号恢复可用。
func TestHandlerConcurrencyLimit(t *testing.T) {
	entered := make(chan struct{})
	release := make(chan struct{})
	var releaseOnce sync.Once
	releaseAll := func() { releaseOnce.Do(func() { close(release) }) }
	defer releaseAll()

	var forwarded atomic.Int32
	var once sync.Once
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		forwarded.Add(1)
		once.Do(func() { close(entered) })
		<-release
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"id":"r","object":"response","output":[],"usage":{"total_tokens":5}}`)
	}))
	defer upstream.Close()

	c, authSvc, _, proxy := newHardeningTestServer(t, config.LLMConfig{
		DailyMicroYuan:  65536,
		MaxRequestBytes: 1 << 20,
	}, upstream.URL)
	proxy.SetConcurrencyLimit(1)
	token := signIn(t, authSvc, "concurrent@b.cn")
	req := map[string]any{"model": "deepseek-flash", "input": []any{map[string]any{"type": "message", "role": "user", "content": "hi"}}}
	body, err := json.Marshal(req)
	if err != nil {
		t.Fatal(err)
	}

	first := make(chan *http.Response, 1)
	go func() {
		first <- c.Do(http.MethodPost, "/v1/llm/responses", token, bytes.NewReader(body), map[string]string{"Content-Type": "application/json"})
	}()
	<-entered

	resp := c.Do(http.MethodPost, "/v1/llm/responses", token, failingReader{}, nil)
	problem := testutil.ReadProblem(t, resp)
	if resp.StatusCode != http.StatusTooManyRequests || problem.Code != string(httpx.CodeRateLimited) {
		t.Fatalf("第 2 个在途请求应回 429，得到 %d %+v", resp.StatusCode, problem)
	}
	if got := resp.Header.Get("Retry-After"); got != "1" {
		t.Fatalf("429 应带 Retry-After: 1，得到 %q", got)
	}
	if forwarded.Load() != 1 {
		t.Fatalf("被挡下的请求不应转发上游，上游收到 %d 次", forwarded.Load())
	}

	releaseAll()
	resp1 := <-first
	defer resp1.Body.Close()
	if resp1.StatusCode != http.StatusOK {
		t.Fatalf("放行之后首个请求应成功，得到 %d", resp1.StatusCode)
	}

	// 名额归还之后同一个账号可以继续请求，计数没有残留。
	if code := c.JSON(http.MethodPost, "/v1/llm/responses", token, req, nil); code != http.StatusOK {
		t.Fatalf("名额归还后应恢复可用，得到 %d", code)
	}
}

// TestHandlerInstanceMemoryBudget 核对实例级字节预算：请求体两倍大小超过预算时在
// 读取之前回 429；请求体进门之后非流式响应占不到响应预算时同样回 429，实例内存
// 因此不再由并发数决定（ADR-0036）。
func TestHandlerInstanceMemoryBudget(t *testing.T) {
	var forwarded atomic.Int32
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		forwarded.Add(1)
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"id":"r","object":"response","output":[],"usage":{"total_tokens":5}}`)
	}))
	defer upstream.Close()

	c, authSvc, _, _ := newHardeningTestServer(t, config.LLMConfig{
		DailyMicroYuan:   65536,
		MaxRequestBytes:  1 << 20,
		MaxResponseBytes: 1 << 20,
		MaxInstanceBytes: 4096,
	}, upstream.URL)
	token := signIn(t, authSvc, "budget@b.cn")

	// 正文约 3 KiB，两倍已经超过 4096 字节的预算。
	big, err := json.Marshal(map[string]any{"model": "deepseek-flash", "input": []any{map[string]any{"type": "message", "role": "user", "content": strings.Repeat("x", 3000)}}})
	if err != nil {
		t.Fatal(err)
	}
	resp := c.Do(http.MethodPost, "/v1/llm/responses", token, bytes.NewReader(big), map[string]string{"Content-Type": "application/json"})
	problem := testutil.ReadProblem(t, resp)
	if resp.StatusCode != http.StatusTooManyRequests || problem.Code != string(httpx.CodeRateLimited) {
		t.Fatalf("超过实例预算应回 429，得到 %d %+v", resp.StatusCode, problem)
	}
	if forwarded.Load() != 0 {
		t.Fatalf("被挡下的请求不应转发，上游收到 %d 次", forwarded.Load())
	}

	// 小请求能进门，但非流式响应上限大于剩余预算，占不到时不写出任何内容。
	small := map[string]any{"model": "deepseek-flash", "input": []any{map[string]any{"type": "message", "role": "user", "content": "hi"}}}
	var p testutil.Problem
	if code := c.JSON(http.MethodPost, "/v1/llm/responses", token, small, &p); code != http.StatusTooManyRequests || p.Code != string(httpx.CodeRateLimited) {
		t.Fatalf("响应预算不足应回 429，得到 %d %+v", code, p)
	}
	if forwarded.Load() != 1 {
		t.Fatalf("响应预算不足时上游已经被调用一次，得到 %d", forwarded.Load())
	}
}

// TestHandlerRequiresVerifiedContact 核对没有任何一种已验证登录方式的账号在读取
// 请求体之前被挡下：契约里的 403 contact_unverified 不转发上游，确认之后同一个
// 账号可以继续使用。没有注入检查时按已认证处理。
func TestHandlerRequiresVerifiedContact(t *testing.T) {
	var forwarded atomic.Int32
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		forwarded.Add(1)
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"id":"r","object":"response","output":[],"usage":{"total_tokens":10}}`)
	}))
	defer upstream.Close()

	c, authSvc, _, proxy := newHardeningTestServer(t, config.LLMConfig{
		DailyMicroYuan:         65536,
		MaxRequestBytes:        1 << 20,
		RequireVerifiedContact: true,
	}, upstream.URL)
	token := signIn(t, authSvc, "unverified@b.cn")
	req := map[string]any{"model": "deepseek-flash", "input": []any{map[string]any{"type": "message", "role": "user", "content": "hi"}}}

	verified := false
	calls := 0
	proxy.SetContactVerifier(func(_ context.Context, userID string) (bool, error) {
		calls++
		return verified, nil
	})

	var p testutil.Problem
	if code := c.JSON(http.MethodPost, "/v1/llm/responses", token, req, &p); code != http.StatusForbidden || p.Code != string(httpx.CodeContactUnverified) {
		t.Fatalf("没有已验证登录方式应回 403 contact_unverified，得到 %d %+v", code, p)
	}
	if forwarded.Load() != 0 {
		t.Fatalf("没有已验证登录方式的请求不应转发上游，上游收到 %d 次", forwarded.Load())
	}
	if calls != 1 {
		t.Fatalf("每次聊天请求应检查一次登录方式确认状态，得到 %d 次", calls)
	}

	verified = true
	if code := c.JSON(http.MethodPost, "/v1/llm/responses", token, req, nil); code != http.StatusOK {
		t.Fatalf("确认登录方式之后应转发，得到 %d", code)
	}
	if forwarded.Load() != 1 {
		t.Fatalf("确认登录方式之后应转发一次，上游收到 %d 次", forwarded.Load())
	}

	// 没有注入检查时按已认证处理。
	proxy.SetContactVerifier(nil)
	if code := c.JSON(http.MethodPost, "/v1/llm/responses", token, req, nil); code != http.StatusOK {
		t.Fatalf("未注入检查时应按已认证处理，得到 %d", code)
	}
	if forwarded.Load() != 2 {
		t.Fatalf("未注入检查时应继续转发，上游收到 %d 次", forwarded.Load())
	}
}

// 用户计量只由有效交付决定，失败尝试不改变已结算用量。
func TestHandlerSettlesActualUsage(t *testing.T) {
	var calls atomic.Int32
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		if calls.Add(1) == 1 {
			fmt.Fprint(w, `{"id":"r","object":"response","output":[{"type":"message","content":[{"type":"output_text","text":"好"}]}],"usage":{"total_tokens":300}}`)
			return
		}
		// 第二次请求模拟提供方故障：既没有回答，也没有 usage。
		w.WriteHeader(http.StatusInternalServerError)
		fmt.Fprint(w, `{"error":{"message":"boom"}}`)
	}))
	defer upstream.Close()

	c, authSvc, _, _ := newHardeningTestServer(t, config.LLMConfig{
		DailyMicroYuan:  65536,
		MaxRequestBytes: 1 << 20,
	}, upstream.URL)
	token := signIn(t, authSvc, "settle@b.cn")
	chat := map[string]any{"model": "deepseek-flash", "input": []any{map[string]any{"type": "message", "role": "user", "content": "hi"}}}

	if code := c.JSON(http.MethodPost, "/v1/llm/responses", token, chat, nil); code != http.StatusOK {
		t.Fatalf("第一次请求应通过，得到 %d", code)
	}
	var q struct {
		Used int64 `json:"used_points"`
	}
	if code := c.JSON(http.MethodGet, "/v1/llm/quota", token, nil, &q); code != http.StatusOK || q.Used != 51 {
		t.Fatalf("应按有效输入输出 51 个积分单位结算，得到 %d %+v", code, q)
	}

	if code := c.JSON(http.MethodPost, "/v1/llm/responses", token, chat, nil); code != http.StatusInternalServerError {
		t.Fatalf("上游错误应原样返回，得到 %d", code)
	}
	if code := c.JSON(http.MethodGet, "/v1/llm/quota", token, nil, &q); code != http.StatusOK || q.Used != 51 {
		t.Fatalf("上游 502 没有产生用量时不应扣额度，得到 %d %+v", code, q)
	}
}

// TestHandlerQuotaExceededBudget 核对账号额度与实例预算用尽时都回 429
// quota_exceeded：剩余额度不足以覆盖整次预留时拒绝转发；
// 被拒的 extra 保留账号字段，并带上实例用量与预算。
func TestHandlerQuotaExceededBudget(t *testing.T) {
	t.Run("账号额度", func(t *testing.T) {
		upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Type", "application/json")
			fmt.Fprint(w, `{"id":"r","object":"response","output":[{"type":"message","content":[{"type":"output_text","text":"好"}]}],"usage":{"total_tokens":300}}`)
		}))
		defer upstream.Close()

		c, authSvc, _, _ := newHardeningTestServer(t, config.LLMConfig{
			DailyMicroYuan:  10,
			MaxRequestBytes: 1 << 20,
		}, upstream.URL)
		token := signIn(t, authSvc, "budget@b.cn")
		chat := map[string]any{"model": "deepseek-flash", "input": []any{map[string]any{"type": "message", "role": "user", "content": "hi"}}}

		var p testutil.Problem
		if code := c.JSON(http.MethodPost, "/v1/llm/responses", token, chat, &p); code != http.StatusTooManyRequests || p.Code != string(httpx.CodeQuotaExceeded) {
			t.Fatalf("额度用完应回 429 quota_exceeded，得到 %d %+v", code, p)
		}
		if got, _ := p.Extra["used_points"].(float64); got != 0 {
			t.Fatalf("未转发的请求不应消耗额度，得到 %v", p.Extra)
		}
		if got, _ := p.Extra["free_points"].(float64); got != 10 {
			t.Fatalf("extra 应带账号额度 10，得到 %v", p.Extra)
		}
	})

	t.Run("实例预算", func(t *testing.T) {
		upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Type", "application/json")
			fmt.Fprint(w, `{"id":"r","object":"response","output":[],"usage":{"total_tokens":20}}`)
		}))
		defer upstream.Close()

		c, authSvc, _, _ := newHardeningTestServer(t, config.LLMConfig{
			DailyMicroYuan:         65536,
			ProviderDailyMicroYuan: 20,
			MaxRequestBytes:        1 << 20,
		}, upstream.URL)
		token := signIn(t, authSvc, "instance@b.cn")
		chat := map[string]any{"model": "deepseek-flash", "input": []any{map[string]any{"type": "message", "role": "user", "content": "hi"}}}

		var p testutil.Problem
		if code := c.JSON(http.MethodPost, "/v1/llm/responses", token, chat, &p); code != http.StatusTooManyRequests || p.Code != string(httpx.CodeQuotaExceeded) {
			t.Fatalf("上游成本预算用完应回 429 quota_exceeded，得到 %d %+v", code, p)
		}
		if p.Extra["reason"] != string(QuotaReasonProvider) {
			t.Fatalf("extra 应说明是上游成本预算用完，得到 %v", p.Extra)
		}
		if _, ok := p.Extra["instance_daily_micro_yuan"]; ok {
			t.Fatalf("实例预算是运维口径，不写进给用户的响应：%v", p.Extra)
		}
	})
}

// TestHandlerRejectsOversizedResponse 核对非流式响应超过上限时回 502
// upstream_failed：此时响应头还没写，客户端拿到的是代理自己的 problem，而不是
// 上游的半截内容。
func TestHandlerRejectsOversizedResponse(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprintf(w, `{"id":"r","object":"response","output":[],"usage":{"total_tokens":10},"padding":%q}`, strings.Repeat("x", 128))
	}))
	defer upstream.Close()

	c, authSvc, _, _ := newHardeningTestServer(t, config.LLMConfig{
		DailyMicroYuan:   65536,
		MaxRequestBytes:  1 << 20,
		MaxResponseBytes: 64,
	}, upstream.URL)
	token := signIn(t, authSvc, "oversize@b.cn")
	chat := map[string]any{"model": "deepseek-flash", "input": []any{map[string]any{"type": "message", "role": "user", "content": "hi"}}}

	var p testutil.Problem
	if code := c.JSON(http.MethodPost, "/v1/llm/responses", token, chat, &p); code != http.StatusBadGateway || p.Code != string(httpx.CodeUpstreamFailed) {
		t.Fatalf("超限响应应回 502 upstream_failed，得到 %d %+v", code, p)
	}
	if !strings.Contains(p.Detail, "exceeds") {
		t.Fatalf("detail 应说明响应过大，得到 %q", p.Detail)
	}
}

// TestHandlerStreamIdleTimeout 核对流式响应两次数据之间超过空闲时限时中断上游
// 请求并结束响应：已经收到的数据照常交给客户端，连接不会一直挂着。
func TestHandlerStreamIdleTimeout(t *testing.T) {
	canceled := make(chan struct{})
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, "data: {\"type\":\"response.output_text.delta\",\"delta\":\"你\"}\n\n")
		w.(http.Flusher).Flush()
		select {
		case <-r.Context().Done():
			close(canceled)
		case <-time.After(5 * time.Second):
			// 代理没有按时中断上游，交给用例在断言处失败。
		}
	}))
	defer upstream.Close()

	c, authSvc, _, _ := newHardeningTestServer(t, config.LLMConfig{
		DailyMicroYuan:    65536,
		MaxRequestBytes:   1 << 20,
		StreamIdleTimeout: 100 * time.Millisecond,
	}, upstream.URL)
	token := signIn(t, authSvc, "idle@b.cn")
	chat := map[string]any{
		"model": "deepseek-flash", "stream": true,
		"input": []any{map[string]any{"type": "message", "role": "user", "content": "hi"}},
	}

	start := time.Now()
	body := testutil.ReadBody(t, c.Do(http.MethodPost, "/v1/llm/responses", token, bytes.NewReader(mustJSON(t, chat)), nil))
	if elapsed := time.Since(start); elapsed > 3*time.Second {
		t.Fatalf("空闲超时应在时限附近结束响应，实际用了 %v", elapsed)
	}
	if !strings.Contains(string(body), "你") {
		t.Fatalf("超时之前收到的数据应照常转给客户端，得到 %q", body)
	}
	if strings.Contains(string(body), "[DONE]") {
		t.Fatalf("上游没有结束，响应里不应出现结束标记，得到 %q", body)
	}
	select {
	case <-canceled:
	case <-time.After(3 * time.Second):
		t.Fatal("空闲超时应中断上游请求")
	}
}

// TestHandlerStreamTotalTimeout 核对流式响应的总时限：上游一直有数据也会在总
// 时限到达时中断，空闲时限不参与这个判断。
func TestHandlerStreamTotalTimeout(t *testing.T) {
	canceled := make(chan struct{})
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		flusher := w.(http.Flusher)
		ticker := time.NewTicker(10 * time.Millisecond)
		defer ticker.Stop()
		for {
			select {
			case <-r.Context().Done():
				close(canceled)
				return
			case <-ticker.C:
				fmt.Fprint(w, "data: {\"type\":\"response.output_text.delta\",\"delta\":\"a\"}\n\n")
				flusher.Flush()
			}
		}
	}))
	defer upstream.Close()

	c, authSvc, _, _ := newHardeningTestServer(t, config.LLMConfig{
		DailyMicroYuan:     65536,
		MaxRequestBytes:    1 << 20,
		StreamIdleTimeout:  5 * time.Second,
		StreamTotalTimeout: 150 * time.Millisecond,
	}, upstream.URL)
	token := signIn(t, authSvc, "total@b.cn")
	chat := map[string]any{
		"model": "deepseek-flash", "stream": true,
		"input": []any{map[string]any{"type": "message", "role": "user", "content": "hi"}},
	}

	start := time.Now()
	body := testutil.ReadBody(t, c.Do(http.MethodPost, "/v1/llm/responses", token, bytes.NewReader(mustJSON(t, chat)), nil))
	if elapsed := time.Since(start); elapsed > 3*time.Second {
		t.Fatalf("总时限应在时限附近结束响应，实际用了 %v", elapsed)
	}
	if len(body) == 0 {
		t.Fatal("总时限之前收到的数据应照常转给客户端")
	}
	if strings.Contains(string(body), "[DONE]") {
		t.Fatalf("上游没有结束，响应里不应出现结束标记，得到 %q", body)
	}
	select {
	case <-canceled:
	case <-time.After(3 * time.Second):
		t.Fatal("总时限超时应中断上游请求")
	}
}

// mustJSON 把测试请求编码成转发用字节，编码失败直接结束用例。
func mustJSON(t *testing.T, v any) []byte {
	t.Helper()
	b, err := json.Marshal(v)
	if err != nil {
		t.Fatalf("marshal: %v", err)
	}
	return b
}
