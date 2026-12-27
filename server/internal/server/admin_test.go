package server

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
)

const testAdminToken = "admin-token-0123456789abcdef0123456789"

// fakeProvider 同时提供 /models、/responses 与 /embeddings，记录收到的
// key 与模型名。
func fakeProvider(t *testing.T) (*httptest.Server, func() string) {
	t.Helper()
	var mu sync.Mutex
	var lastRequest string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		lastRequest = r.Method + " " + r.URL.Path + " " + r.Header.Get("Authorization")
		mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/v1/models":
			fmt.Fprint(w, `{"object":"list","data":[{"id":"qwen-plus"},{"id":"text-embedding-v4"}]}`)
		case "/v1/responses":
			fmt.Fprint(w, `{"id":"r","object":"response","output":[],"usage":{"total_tokens":3}}`)
		case "/v1/embeddings":
			var body struct {
				Input []string `json:"input"`
			}
			_ = json.NewDecoder(r.Body).Decode(&body)
			var data []string
			for i := range body.Input {
				data = append(data, fmt.Sprintf(`{"index":%d,"embedding":[0.1,0.2,0.3]}`, i))
			}
			fmt.Fprintf(w, `{"data":[%s],"usage":{"prompt_tokens":4,"total_tokens":4}}`, strings.Join(data, ","))
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	t.Cleanup(srv.Close)
	return srv, func() string {
		mu.Lock()
		defer mu.Unlock()
		return lastRequest
	}
}

func TestAdminDisabledWithoutToken(t *testing.T) {
	h := newHarness(t, nil)
	for _, path := range []string{"/admin", "/admin/", "/admin/app.js", "/admin/icons.js", "/admin/key-usage.js", "/admin/mark.png", "/admin/v1/session", "/admin/v1/catalog", "/admin/v1/providers", "/admin/v1/key-usage?days=invalid"} {
		resp := h.do("GET", path, testAdminToken, nil, nil)
		resp.Body.Close()
		if resp.StatusCode != http.StatusNotFound {
			t.Fatalf("%s: 没有配置管理令牌时应 404，得到 %d", path, resp.StatusCode)
		}
	}
}

type countedCatalog struct {
	llmproxy.Catalog
	reads atomic.Int32
	fail  atomic.Bool
}

func (c *countedCatalog) LoadCatalog(ctx context.Context) ([]llmproxy.ProviderRecord, []llmproxy.ModelRecord, error) {
	c.reads.Add(1)
	if c.fail.Load() {
		return nil, nil, fmt.Errorf("catalog unavailable")
	}
	return c.Catalog.LoadCatalog(ctx)
}

func TestAdminSessionAndCatalog(t *testing.T) {
	catalog := &countedCatalog{}
	h := newHarnessWithStores(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken}, func(st *Stores) {
		catalog.Catalog, st.Catalog = st.Catalog, catalog
	})
	for _, path := range []string{"/admin/v1/session", "/admin/v1/catalog"} {
		if code := h.json("GET", path, "", nil, nil); code != http.StatusUnauthorized {
			t.Fatalf("%s without a token: %d", path, code)
		}
	}
	var empty api.AdminCatalog
	if code := h.json("GET", "/admin/v1/catalog", testAdminToken, nil, &empty); code != 200 || empty.Models == nil || empty.Providers == nil {
		t.Fatalf("empty catalog: %d %+v", code, empty)
	}
	upstream, last := fakeProvider(t)
	h.configureModel(upstream.URL+"/v1", "sample")
	catalog.reads.Store(0)
	res := h.do("GET", "/admin/v1/catalog", testAdminToken, nil, nil)
	defer res.Body.Close()
	body, err := io.ReadAll(res.Body)
	if err != nil || res.StatusCode != 200 || strings.Contains(string(body), "test-key") || res.Header.Get("Cache-Control") != "no-store" {
		t.Fatalf("catalog status=%d read error=%v, check redaction and cache policy", res.StatusCode, err)
	}
	var data api.AdminCatalog
	if err := json.Unmarshal(body, &data); err != nil || len(data.Models) != 1 || len(data.Models[0].Routes) != 1 ||
		len(data.Providers) != 1 || data.Providers[0].Id != data.Models[0].Routes[0].ProviderId || !data.Providers[0].HasKey {
		t.Fatalf("catalog must return one model and its configured source, error=%v", err)
	}
	if catalog.reads.Load() != 1 || last() != "" {
		t.Fatal("reading the catalog should load it once without probing an upstream")
	}
	catalog.fail.Store(true)
	if code := h.json("GET", "/admin/v1/catalog", testAdminToken, nil, nil); code != http.StatusInternalServerError {
		t.Fatalf("failed reload returned %d", code)
	}
	if code := h.json("GET", "/admin/v1/session", testAdminToken, nil, nil); code != http.StatusNoContent || catalog.reads.Load() != 2 {
		t.Fatalf("token verification must not depend on catalog availability: %d", code)
	}
}

func TestAdminModelCapabilityFlags(t *testing.T) {
	h := newHarness(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken})
	admin := func(method, path string, in, out any, want int) {
		t.Helper()
		if code := h.json(method, path, testAdminToken, in, out); code != want {
			t.Fatalf("%s %s: got %d, want %d", method, path, code, want)
		}
	}
	admin("POST", "/admin/v1/providers", map[string]string{
		"id": "caps", "base_url": "https://caps.example/v1", "api_key": "sk-caps",
	}, nil, http.StatusCreated)

	route := func(extra map[string]any) map[string]any {
		out := map[string]any{
			"provider_id": "caps", "upstream_model": "chat",
			"input_price": 1000000, "cached_input_price": 1000000, "output_price": 1000000,
		}
		for k, v := range extra {
			out[k] = v
		}
		return out
	}
	admin("POST", "/admin/v1/models", map[string]any{
		"name": "caps-chat", "kind": "chat",
		"routes": []map[string]any{route(map[string]any{"supports_tools": false, "supports_images": false})},
	}, nil, http.StatusCreated)

	readFlags := func() (bool, bool) {
		t.Helper()
		var list api.AdminModelList
		admin("GET", "/admin/v1/models", nil, &list, http.StatusOK)
		for _, m := range list.Data {
			if m.Name != "caps-chat" {
				continue
			}
			if len(m.Routes) != 1 {
				t.Fatalf("routes: %+v", m.Routes)
			}
			return m.Routes[0].SupportsTools, m.Routes[0].SupportsImages
		}
		t.Fatal("没有读到 caps-chat")
		return false, false
	}

	if tools, images := readFlags(); tools || images {
		t.Fatalf("能力标记应照写入值保存，得到 tools=%v images=%v", tools, images)
	}

	// 未明确声明的能力应关闭。
	admin("PUT", "/admin/v1/models/caps-chat", map[string]any{
		"kind": "chat", "routes": []map[string]any{route(nil)},
	}, nil, http.StatusOK)
	if tools, images := readFlags(); tools || images {
		t.Fatalf("未声明的能力应关闭，得到 tools=%v images=%v", tools, images)
	}

	// 只启用工具能力。
	admin("PUT", "/admin/v1/models/caps-chat", map[string]any{
		"kind": "chat", "routes": []map[string]any{route(map[string]any{"supports_tools": true})},
	}, nil, http.StatusOK)
	if tools, images := readFlags(); !tools || images {
		t.Fatalf("应只启用工具能力，得到 tools=%v images=%v", tools, images)
	}
}

func TestAdminModelRoutePricesAndUsageCost(t *testing.T) {
	up, _ := fakeProvider(t)
	h := newHarness(t, map[string]string{
		"ZHIXIN_ADMIN_TOKEN":                  testAdminToken,
		"ZHIXIN_LLM_REQUIRE_VERIFIED_CONTACT": "0",
	})
	admin := func(method, path string, in, out any, want int) {
		t.Helper()
		if code := h.json(method, path, testAdminToken, in, out); code != want {
			t.Fatalf("%s %s: got %d, want %d", method, path, code, want)
		}
	}
	admin("POST", "/admin/v1/providers", map[string]string{
		"id": "up", "base_url": up.URL + "/v1", "api_key": "sk-up",
	}, nil, http.StatusCreated)

	// 聊天路由半填单价、嵌入路由填输出单价、负数或超限单价都应返回 400。
	admin("POST", "/admin/v1/models", map[string]any{
		"name": "bad-partial", "kind": "chat",
		"routes": []map[string]any{{"provider_id": "up", "upstream_model": "qwen-plus", "input_price": 200000}},
	}, nil, http.StatusBadRequest)
	admin("POST", "/admin/v1/models", map[string]any{
		"name": "bad-embed", "kind": "embedding",
		"routes": []map[string]any{{"provider_id": "up", "upstream_model": "text-embedding-v4", "input_price": 500000, "output_price": 0}},
	}, nil, http.StatusBadRequest)
	admin("POST", "/admin/v1/models", map[string]any{
		"name": "bad-range", "kind": "embedding",
		"routes": []map[string]any{{"provider_id": "up", "upstream_model": "text-embedding-v4", "input_price": 1_000_000_001}},
	}, nil, http.StatusBadRequest)

	var created api.AdminModel
	admin("POST", "/admin/v1/models", map[string]any{
		"name": "priced-chat", "kind": "chat",
		"routes": []map[string]any{{
			"provider_id": "up", "upstream_model": "qwen-plus",
			"input_price": 200000, "cached_input_price": 4000, "output_price": 800000,
		}},
	}, &created, http.StatusCreated)
	if len(created.Routes) != 1 || created.Routes[0].InputPrice == nil || *created.Routes[0].InputPrice != 200000 ||
		created.Routes[0].CachedInputPrice == nil || *created.Routes[0].CachedInputPrice != 4000 ||
		created.Routes[0].OutputPrice == nil || *created.Routes[0].OutputPrice != 800000 {
		t.Fatalf("saved chat prices = %+v", created.Routes)
	}
	admin("POST", "/admin/v1/models", map[string]any{
		"name": "priced-embed", "kind": "embedding",
		"routes": []map[string]any{{"provider_id": "up", "upstream_model": "text-embedding-v4", "input_price": 500000}},
	}, nil, http.StatusCreated)

	user := h.signUp("priced-user@example.test")
	if code := h.json("POST", "/v1/llm/embeddings", user, map[string]any{
		"model": "priced-embed", "input": []string{"hello"}, "purpose": "document",
	}, nil); code != http.StatusOK {
		t.Fatalf("embeddings status = %d", code)
	}
	// 上游支出为 2 微元，用户按 hello 计一个最小积分单位。
	var keyReport api.AdminKeyUsageReport
	admin("GET", "/admin/v1/key-usage?days=1", nil, &keyReport, http.StatusOK)
	if len(keyReport.Keys) != 1 || keyReport.Keys[0].Embedding.CostMicroYuan != 1 {
		t.Fatalf("key usage embedding cost = %+v", keyReport.Keys)
	}
}

func TestAdminProbesAndKeyUsage(t *testing.T) {
	var rejectProbe atomic.Bool
	primary := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if rejectProbe.Load() {
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		var in struct{ Stream bool }
		_ = json.NewDecoder(r.Body).Decode(&in)
		if in.Stream {
			w.Header().Set("Content-Type", "text/html")
			fmt.Fprint(w, "<html>Service temporarily unavailable</html>")
			return
		}
		fmt.Fprint(w, `{"id":"r","object":"response","output":[],"usage":{"total_tokens":2}}`)
	}))
	defer primary.Close()
	backup := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/embeddings" {
			var in struct{ Input []string }
			_ = json.NewDecoder(r.Body).Decode(&in)
			if len(in.Input) != 1 {
				t.Error("expected each embedding chunk to contain one input")
			}
			if len(in.Input) == 1 && in.Input[0] == "one" {
				fmt.Fprint(w, `{"data":[{"index":0,"embedding":[0.1]}],"usage":{"total_tokens":7}}`)
			} else {
				fmt.Fprint(w, `{"data":[{"index":0,"embedding":[0.2]}]}`)
			}
			return
		}
		var in struct{ Stream bool }
		_ = json.NewDecoder(r.Body).Decode(&in)
		if in.Stream {
			w.Header().Set("Content-Type", "text/event-stream")
			fmt.Fprint(w, "data: {\"type\":\"response.output_text.delta\",\"delta\":\"答\"}\n\n")
			fmt.Fprint(w, "data: {\"type\":\"response.completed\",\"response\":{\"usage\":{\"total_tokens\":6}}}\n\n")
			return
		}
		fmt.Fprint(w, `{"id":"r","object":"response","output":[],"usage":{"total_tokens":9}}`)
	}))
	defer backup.Close()
	h := newHarness(t, map[string]string{
		"ZHIXIN_ADMIN_TOKEN": testAdminToken, "ZHIXIN_LLM_REQUIRE_VERIFIED_CONTACT": "0",
		"ZHIXIN_TIMEZONE": "Asia/Shanghai",
	})
	admin := func(method, path string, in, out any, want int) {
		t.Helper()
		if code := h.json(method, path, testAdminToken, in, out); code != want {
			t.Fatalf("%s %s: got %d, want %d", method, path, code, want)
		}
	}
	var keyReport api.AdminKeyUsageReport
	admin("GET", "/admin/v1/key-usage", nil, &keyReport, http.StatusOK)
	if len(keyReport.Keys) != 0 || keyReport.Timezone != "Asia/Shanghai" || keyReport.MicroYuanPerPoint <= 0 {
		t.Fatalf("empty key report: %+v", keyReport)
	}
	admin("GET", "/admin/v1/key-usage?days=0", nil, nil, http.StatusBadRequest)
	admin("GET", "/admin/v1/key-usage?days=31", nil, nil, http.StatusBadRequest)
	user := h.signUp("route-stats@example.test")
	if code := h.json("GET", "/admin/v1/key-usage?days=invalid", user, nil, nil); code != http.StatusUnauthorized {
		t.Fatalf("invalid query with account token: %d", code)
	}
	for id, baseURL := range map[string]string{"primary": primary.URL, "backup": backup.URL} {
		admin("POST", "/admin/v1/providers", map[string]string{"id": id, "base_url": baseURL}, nil, http.StatusCreated)
	}
	const backupModel = "org/second+fast"
	admin("POST", "/admin/v1/models", map[string]any{
		"name": "chat-test", "kind": "chat", "routes": []map[string]any{
			{
				"provider_id": "primary", "upstream_model": "first",
				"input_price": 1000000, "cached_input_price": 1000000, "output_price": 1000000,
			},
			{
				"provider_id": "backup", "upstream_model": backupModel, "verified_version": "first", "priority": 1,
				"input_price": 1000000, "cached_input_price": 1000000, "output_price": 1000000,
			},
		},
	}, nil, http.StatusCreated)
	admin("POST", "/admin/v1/models", map[string]any{
		"name": "embed-test", "kind": "embedding", "routes": []map[string]any{{
			"provider_id": "backup", "upstream_model": "embed", "max_batch": 1, "input_price": 1000000,
		}},
	}, nil, http.StatusCreated)
	for _, call := range []struct {
		path string
		body map[string]any
	}{
		{"/v1/llm/responses", map[string]any{"model": "chat-test", "input": []any{}}},
		{"/v1/llm/embeddings", map[string]any{"model": "embed-test", "input": []string{"one", "two"}, "purpose": "document"}},
	} {
		if code := h.json("POST", call.path, user, call.body, nil); code != http.StatusOK {
			t.Fatalf("%s: %d", call.path, code)
		}
	}
	stream := h.do("POST", "/v1/llm/responses", user,
		strings.NewReader(`{"model":"chat-test","input":[],"stream":true}`), map[string]string{"Content-Type": "application/json"})
	sse, err := io.ReadAll(stream.Body)
	stream.Body.Close()
	if err != nil || stream.StatusCode != http.StatusOK || !strings.Contains(string(sse), "response.completed") {
		t.Fatalf("stream fallback: %d %q %v", stream.StatusCode, sse, err)
	}
	var probe api.AdminProbe
	// 探测按给定路由走：这里显式指定 backup。路由次序与权重随机，不指定时会
	// 先试可能失败的 primary，结果不确定。
	admin("POST", "/admin/v1/models/chat-test/test?provider_id=backup&upstream_model="+url.QueryEscape(backupModel), nil, &probe, http.StatusOK)
	if !probe.Ok || probe.ProviderId == nil || *probe.ProviderId != "backup" {
		t.Fatalf("probe did not reach the backup route: %+v", probe)
	}
	const probePath = "/admin/v1/models/chat-test/test"
	admin("POST", probePath+"?provider_id=primary", nil, nil, http.StatusBadRequest)
	admin("POST", probePath+"?provider_id=", nil, nil, http.StatusBadRequest)
	admin("POST", probePath+"?provider_id=backup&upstream_model=missing", nil, nil, http.StatusNotFound)
	// 之后两次定向探测各自看自己的结果。
	probe = api.AdminProbe{}
	// 探针现在走 Responses 的整段请求，primary 的整段响应是正常 JSON，所以
	// 这一条仍然成功；指定的路由本身出现在结果里。
	admin("POST", probePath+"?provider_id=primary&upstream_model=first", nil, &probe, http.StatusOK)
	if !probe.Ok || probe.ProviderId == nil || *probe.ProviderId != "primary" {
		t.Fatalf("targeted probe should stay on the given route: %+v", probe)
	}
	probe = api.AdminProbe{}
	admin("POST", probePath+"?provider_id=backup&upstream_model="+url.QueryEscape(backupModel), nil, &probe, http.StatusOK)
	if !probe.Ok || probe.UpstreamModel == nil || *probe.UpstreamModel != backupModel {
		t.Fatalf("targeted probe did not reach the selected model: %+v", probe)
	}
	rejectProbe.Store(true)
	probe = api.AdminProbe{}
	admin("POST", probePath, nil, &probe, http.StatusOK)
	if !probe.Ok || probe.Attempts == nil || len(*probe.Attempts) != 2 {
		t.Fatalf("expected two probe attempts: %+v", probe)
	}
	first, fallback := (*probe.Attempts)[0], (*probe.Attempts)[1]
	if first.ProviderId != "primary" || first.Ok || first.Error == nil || *first.Error != "HTTP 503" ||
		fallback.ProviderId != "backup" || fallback.UpstreamModel != backupModel || !fallback.Ok {
		t.Fatalf("wrong probe sequence: %+v", *probe.Attempts)
	}
	for range 2 {
		admin("POST", probePath, nil, nil, http.StatusOK)
	}
	var health api.AdminModelList
	admin("GET", "/admin/v1/models", nil, &health, http.StatusOK)
	chat := health.Data[0]
	if chat.Name != "chat-test" || !chat.Available || chat.Routes[0].State != api.AdminRouteStateCooling ||
		chat.Routes[0].Health.State != api.AdminHealthStateCooling || chat.Routes[1].State != api.AdminRouteStateReady {
		t.Fatalf("route cooldown should leave the backup available: %+v", chat)
	}
	rejectProbe.Store(false)
	probe = api.AdminProbe{}
	admin("POST", probePath+"?provider_id=primary&upstream_model=first", nil, &probe, http.StatusOK)
	if !probe.Ok || probe.Attempts == nil || len(*probe.Attempts) != 1 || !(*probe.Attempts)[0].RecoveryProbe {
		t.Fatalf("targeted probe should be able to recover a cooling route: %+v", probe)
	}
	// 按密钥的对账视图把同一个账号的对话与嵌入分开列出。这两次调用都用访问令牌，
	// api_key_id 因此是空字符串，页面显示“访问令牌”。
	admin("GET", "/admin/v1/key-usage?days=1", nil, &keyReport, http.StatusOK)
	if len(keyReport.Keys) != 1 || keyReport.MicroYuanPerPoint != 2000 {
		t.Fatalf("key usage: %+v", keyReport)
	}
	keyRow := keyReport.Keys[0]
	if keyRow.KeyId != "" || keyRow.UserId == "" || keyRow.Name != "" ||
		keyRow.Chat.CostMicroYuan != 34 || keyRow.Embedding.CostMicroYuan != 1 ||
		keyRow.Chat.ReservedMicroYuan != 0 ||
		len(keyRow.Daily) != 1 {
		t.Fatalf("key usage row: %+v", keyRow)
	}
	admin("PUT", "/admin/v1/providers/backup", map[string]any{"base_url": backup.URL, "enabled": false}, nil, http.StatusOK)
	probe = api.AdminProbe{}
	admin("POST", probePath+"?provider_id=backup&upstream_model="+url.QueryEscape(backupModel), nil, &probe, http.StatusOK)
	if probe.Ok || probe.Error == nil {
		t.Fatalf("disabled route was probed: %+v", probe)
	}
	var models api.AdminModelList
	admin("GET", "/admin/v1/models", nil, &models, http.StatusOK)
	for _, model := range models.Data {
		if model.Name == "embed-test" && (model.Available || model.Routes[0].State != api.AdminRouteStateProviderDisabled) {
			t.Fatalf("disabled provider shown as available: %+v", model)
		}
	}
}

func TestAdminTokenAndPage(t *testing.T) {
	h := newHarness(t, map[string]string{
		"ZHIXIN_ADMIN_TOKEN": testAdminToken,
		"ZHIXIN_ADMIN_RATE":  "0.001",
		"ZHIXIN_ADMIN_BURST": "2",
	})

	resp := h.do("GET", "/admin/", "", nil, nil)
	page, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(page), "管理后台") {
		t.Fatalf("页面不需要令牌即可打开：%d", resp.StatusCode)
	}
	if csp := resp.Header.Get("Content-Security-Policy"); !strings.Contains(csp, "script-src 'self'") {
		t.Fatalf("页面应带 CSP：%q", csp)
	}
	if resp.Header.Get("Cache-Control") != "no-store" || resp.Header.Get("X-Frame-Options") != "DENY" {
		t.Fatalf("后台响应应禁止缓存与嵌入：%v", resp.Header)
	}
	mark := h.do("GET", "/admin/mark.png", "", nil, nil)
	mark.Body.Close()
	if mark.StatusCode != http.StatusOK || mark.Header.Get("Content-Type") != "image/png" {
		t.Fatalf("后台标志应作为 PNG 提供：%d %v", mark.StatusCode, mark.Header)
	}

	// 账号的访问令牌不能当管理令牌用。
	user := h.signUp("admin-probe@b.cn")
	if code := h.json("GET", "/admin/v1/providers", user, nil, nil); code != http.StatusUnauthorized {
		t.Fatalf("账号令牌应被拒：%d", code)
	}
	if code := h.json("GET", "/admin/v1/providers", testAdminToken, nil, nil); code != http.StatusOK {
		t.Fatalf("管理令牌应通过：%d", code)
	}
	// 失败次数用完之后按来源地址限流（第一次失败已经用掉一个）。
	h.json("GET", "/admin/v1/providers", "wrong", nil, nil)
	resp = h.do("GET", "/admin/v1/providers", "wrong", nil, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusTooManyRequests || resp.Header.Get("Retry-After") == "" {
		t.Fatalf("连续失败应限流：%d", resp.StatusCode)
	}
}

func TestAdminConfiguresRoutesEndToEnd(t *testing.T) {
	provider, lastRequest := fakeProvider(t)
	// 面值设为 1 微元一分，额度接口按积分报的用量与结算的成本微元相同，便于逐微元核对。
	h := newHarness(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken,
		"ZHIXIN_LLM_DAILY_FREE_POINTS": "80000"})
	admin := func(method, path string, in, out any) int {
		t.Helper()
		return h.json(method, path, testAdminToken, in, out)
	}

	// 新实例没有来源，托管接口也没有模型可用。
	var providers struct {
		Data []map[string]any `json:"data"`
	}
	admin("GET", "/admin/v1/providers", nil, &providers)
	if len(providers.Data) != 0 {
		t.Fatalf("新实例不应有来源：%+v", providers.Data)
	}

	// 新建来源：key 不出现在任何响应里。
	resp := h.do("POST", "/admin/v1/providers", testAdminToken,
		strings.NewReader(`{"id":"bailian","name":"百炼","base_url":"`+provider.URL+`/v1/","api_key":"sk-bailian-secret-1234"}`),
		map[string]string{"Content-Type": "application/json"})
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated || strings.Contains(string(body), "secret") {
		t.Fatalf("保存来源：%d %s", resp.StatusCode, body)
	}
	var saved map[string]any
	_ = json.Unmarshal(body, &saved)
	if saved["base_url"] != provider.URL+"/v1" || saved["key_hint"] != "1234" || saved["has_key"] != true {
		t.Fatalf("地址应去掉末尾斜杠、只给末四位：%+v", saved)
	}
	for _, bad := range []map[string]any{
		{"id": "bad", "base_url": "ftp://x"}, {"id": "bad", "base_url": "https://x.cn/v1?k=1"},
		{"id": "bad", "base_url": "https://x.cn", "api_key": "a b"}, {"id": "bad", "base_url": "https://x.cn", "extra": 1},
	} {
		if code := admin("POST", "/admin/v1/providers", bad, nil); code != http.StatusBadRequest {
			t.Fatalf("%v 应被拒：%d", bad, code)
		}
	}
	if code := admin("POST", "/admin/v1/providers", map[string]any{"id": "Bad_ID", "base_url": "https://x.cn"}, nil); code != http.StatusBadRequest {
		t.Fatalf("大写编号应被拒：%d", code)
	}
	// 重复编号不能覆盖已有来源。
	if code := h.json("POST", "/admin/v1/providers", testAdminToken,
		map[string]any{"id": "bailian", "base_url": provider.URL + "/v1"}, nil); code != http.StatusConflict {
		t.Fatalf("重复编号应 409：%d", code)
	}
	if code := admin("PUT", "/admin/v1/providers/absent", map[string]any{"base_url": "https://x.cn"}, nil); code != http.StatusNotFound {
		t.Fatalf("修改不存在的来源应 404：%d", code)
	}
	if code := admin("POST", "/admin/v1/models", map[string]any{
		"kind": "chat", "routes": []map[string]any{{"provider_id": "bailian", "upstream_model": "x"}},
	}, nil); code != http.StatusBadRequest {
		t.Fatalf("新建模型缺少名称应 400：%d", code)
	}

	// 测试来源：用来源自己的 key 请求 /models。
	var probe struct {
		OK     bool     `json:"ok"`
		Models []string `json:"models"`
	}
	if code := admin("POST", "/admin/v1/providers/bailian/test", nil, &probe); code != http.StatusOK || !probe.OK || len(probe.Models) != 2 {
		t.Fatalf("测试来源：%d %+v", code, probe)
	}
	if last := lastRequest(); last != "GET /v1/models Bearer sk-bailian-secret-1234" {
		t.Fatalf("测试应带来源自己的 key：%q", last)
	}

	// 配置一个聊天模型与一个嵌入模型。
	if code := admin("POST", "/admin/v1/models", map[string]any{
		"name": "zhixin-chat", "kind": "chat", "routes": []map[string]any{{
			"provider_id": "bailian", "upstream_model": "qwen-plus",
			"input_price": 1000000, "cached_input_price": 1000000, "output_price": 1000000,
		}},
	}, nil); code != http.StatusCreated {
		t.Fatalf("put chat model: %d", code)
	}
	var model map[string]any
	if code := admin("POST", "/admin/v1/models", map[string]any{
		"name": "zhixin-embed", "kind": "embedding", "dimensions": 3,
		"routes": []map[string]any{{
			"provider_id": "bailian", "upstream_model": "text-embedding-v4",
			"max_batch": 10, "weight": 2, "input_price": 2500000,
		}},
	}, &model); code != http.StatusCreated || model["dimensions"] != float64(3) {
		t.Fatalf("put embedding model: %d %+v", code, model)
	}
	// 新增表单误填已有名称时不能静默覆盖。
	if code := h.json("POST", "/admin/v1/models", testAdminToken,
		map[string]any{"name": "zhixin-chat", "kind": "chat", "routes": []map[string]any{{
			"provider_id": "bailian", "upstream_model": "other",
			"input_price": 1000000, "cached_input_price": 1000000, "output_price": 1000000,
		}}}, nil); code != http.StatusConflict {
		t.Fatalf("重复模型名应 409：%d", code)
	}
	// 修改不存在的模型返回 404。
	if code := admin("PUT", "/admin/v1/models/absent", map[string]any{
		"kind": "chat", "routes": []map[string]any{{
			"provider_id": "bailian", "upstream_model": "x",
			"input_price": 1000000, "cached_input_price": 1000000, "output_price": 1000000,
		}},
	}, nil); code != http.StatusNotFound {
		t.Fatalf("修改不存在的模型应 404：%d", code)
	}
	for _, bad := range []map[string]any{
		{"name": "bad-model", "kind": "chat", "dimensions": 3, "routes": []map[string]any{{"provider_id": "bailian", "upstream_model": "x", "input_price": 1000000, "cached_input_price": 1000000, "output_price": 1000000}}},
		{"name": "bad-model", "kind": "chat", "routes": []map[string]any{}},
		{"name": "bad-model", "kind": "chat", "routes": []map[string]any{{"provider_id": "nobody", "upstream_model": "x", "input_price": 1000000, "cached_input_price": 1000000, "output_price": 1000000}}},
		{"name": "bad-model", "kind": "chat", "routes": []map[string]any{{"provider_id": "bailian", "upstream_model": "x", "weight": 0, "input_price": 1000000, "cached_input_price": 1000000, "output_price": 1000000}}},
		{"name": "bad-model", "kind": "chat", "routes": []map[string]any{{"provider_id": "bailian", "upstream_model": "x"}}},
		{"name": "bad-model", "kind": "embedding", "routes": []map[string]any{{"provider_id": "bailian", "upstream_model": "x"}}},
		{"name": "bad-model", "kind": "rerank", "routes": []map[string]any{{"provider_id": "bailian", "upstream_model": "x"}}},
	} {
		if code := admin("POST", "/admin/v1/models", bad, nil); code != http.StatusBadRequest {
			t.Fatalf("%v 应被拒：%d", bad, code)
		}
	}

	// 客户端立即看到新模型，并按路由调用。
	user, userID := h.seedAccount("route-user@b.cn", false)
	if code := h.json("POST", "/v1/llm/embeddings", user, nil, nil); code != http.StatusForbidden {
		t.Fatalf("未验证邮箱时应拒绝嵌入请求：%d", code)
	}
	h.markContactVerified(userID)
	var list struct {
		Data []struct {
			ID   string `json:"id"`
			Kind string `json:"kind"`
		} `json:"data"`
	}
	h.json("GET", "/v1/llm/models", user, nil, &list)
	kinds := map[string]string{}
	for _, m := range list.Data {
		kinds[m.ID] = m.Kind
	}
	if kinds["zhixin-chat"] != "chat" || kinds["zhixin-embed"] != "embedding" || len(kinds) != 2 {
		t.Fatalf("模型列表应只含后台配置的模型：%+v", list.Data)
	}
	var reply map[string]any
	if code := h.json("POST", "/v1/llm/responses", user, map[string]any{"model": "zhixin-chat", "input": []any{}}, &reply); code != http.StatusOK {
		t.Fatalf("chat via admin route: %d", code)
	}
	var emb struct {
		Data []struct {
			Embedding []float64 `json:"embedding"`
		} `json:"data"`
	}
	if code := h.json("POST", "/v1/llm/embeddings", user, map[string]any{"model": "zhixin-embed", "input": []string{"a", "b"}, "purpose": "document"}, &emb); code != http.StatusOK || len(emb.Data) != 2 {
		t.Fatalf("embeddings via admin route: %d %+v", code, emb)
	}
	var quota struct {
		Used    int64 `json:"used_points"`
		EmbUsed int64 `json:"embedding_used_points"`
	}
	h.json("GET", "/v1/llm/quota", user, nil, &quota)
	if quota.Used != 1 || quota.EmbUsed != 0 {
		t.Fatalf("合计向上取整，分项保留一位小数：%+v", quota)
	}

	// 测试模型：嵌入模型报告维度。
	var mprobe struct {
		OK         bool   `json:"ok"`
		ProviderID string `json:"provider_id"`
		Dimensions int    `json:"dimensions"`
	}
	if code := admin("POST", "/admin/v1/models/zhixin-embed/test", nil, &mprobe); code != http.StatusOK || !mprobe.OK || mprobe.ProviderID != "bailian" || mprobe.Dimensions != 3 {
		t.Fatalf("测试嵌入模型：%d %+v", code, mprobe)
	}
	if code := admin("POST", "/admin/v1/models/zhixin-chat/test", nil, &mprobe); code != http.StatusOK || !mprobe.OK {
		t.Fatalf("测试聊天模型：%d %+v", code, mprobe)
	}

	// 换主机而不重新填 key 会被拒，key 不能被引到别的地址。
	if code := admin("PUT", "/admin/v1/providers/bailian", map[string]any{"base_url": "https://evil.example/v1"}, nil); code != http.StatusBadRequest {
		t.Fatalf("换主机应要求重新填写 key：%d", code)
	}

	// 省略 api_key 保留原值；停用来源之后模型从客户端列表消失。
	if code := admin("PUT", "/admin/v1/providers/bailian", map[string]any{"base_url": provider.URL + "/v1", "enabled": false}, &saved); code != http.StatusOK || saved["key_hint"] != "1234" {
		t.Fatalf("省略 key 应保留：%d %+v", code, saved)
	}
	h.json("GET", "/v1/llm/models", user, nil, &list)
	if len(list.Data) != 0 {
		t.Fatalf("停用来源之后它的模型不可用：%+v", list.Data)
	}

	// 被路由引用的来源不能删除；先删模型再删来源。
	var p struct {
		Extra map[string]any `json:"extra"`
	}
	if code := admin("DELETE", "/admin/v1/providers/bailian", nil, &p); code != http.StatusConflict || len(p.Extra["models"].([]any)) != 2 {
		t.Fatalf("被引用的来源应 409 并列出模型：%d %+v", code, p)
	}
	if code := admin("DELETE", "/admin/v1/models/nope", nil, nil); code != http.StatusNotFound {
		t.Fatalf("不存在的模型应回 404：%d", code)
	}
	for _, name := range []string{"zhixin-chat", "zhixin-embed"} {
		if code := admin("DELETE", "/admin/v1/models/"+name, nil, nil); code != http.StatusNoContent {
			t.Fatalf("delete %s: %d", name, code)
		}
	}
	if code := admin("DELETE", "/admin/v1/providers/bailian", nil, nil); code != http.StatusNoContent {
		t.Fatalf("delete provider: %d", code)
	}
	if code := admin("DELETE", "/admin/v1/providers/bailian", nil, nil); code != http.StatusNotFound {
		t.Fatalf("重复删除应 404：%d", code)
	}
}

func TestAdminKeyUsageFiltersByExactAccount(t *testing.T) {
	h := newHarness(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken})
	today := time.Now().In(h.cfg.Location).Format(time.DateOnly)
	for _, id := range []string{"account", "account-other"} {
		if err := h.stores.Auth.CreateAccount(t.Context(), auth.User{ID: id, PasswordHash: "test"}, auth.Identity{ID: id + "-mail", UserID: id, Kind: auth.KindEmail, Identifier: id + "@example.test"}); err != nil {
			t.Fatal(err)
		}
		if err := h.stores.Quota.Settle(t.Context(), id, today, llmproxy.KindChat, "", 0, 42, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
			t.Fatal(err)
		}
	}
	var report api.AdminKeyUsageReport
	if status := h.json("GET", "/admin/v1/key-usage?days=1&user_id=account", testAdminToken, nil, &report); status != http.StatusOK {
		t.Fatalf("key usage status: %d", status)
	}
	if len(report.Keys) != 1 || report.Keys[0].UserId != "account" || report.Keys[0].Chat.CostMicroYuan != 42 {
		t.Fatalf("expected usage for the exact account only: %+v", report.Keys)
	}
	if report.FromDay.String() != today || report.ToDay.String() != today {
		t.Fatalf("expected the report date to be %s: %s to %s", today, report.FromDay, report.ToDay)
	}
}

func TestAdminCatalogExpectedVersion(t *testing.T) {
	h := newHarness(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken})
	call := func(method, path string, in, out any, want int) {
		t.Helper()
		if code := h.json(method, "/admin/v1/"+path, testAdminToken, in, out); code != want {
			t.Fatalf("%s %s: got %d, want %d", method, path, code, want)
		}
	}
	version := func(at *time.Time) string {
		t.Helper()
		if at == nil {
			t.Fatal("missing updated_at")
		}
		return "?expected_at=" + url.QueryEscape(at.Format(time.RFC3339Nano))
	}
	var p api.AdminProvider
	body := map[string]string{"id": "primary", "base_url": "https://primary.example.test/v1"}
	call("POST", "providers", body, &p, 201)
	source := "providers/primary" + version(p.UpdatedAt)
	body["name"] = "当前版本"
	call("PUT", source, body, &p, 200)
	body["name"] = "旧编辑"
	call("PUT", source, body, nil, 409)
	call("DELETE", source, nil, nil, 409)
	call("DELETE", "providers/primary?expected_at=bad", nil, nil, 400)

	var m api.AdminModel
	model := map[string]any{
		"name": "chat", "kind": "chat", "routes": []map[string]any{{
			"provider_id": "primary", "upstream_model": "chat", "input_price": 1000000, "cached_input_price": 0, "output_price": 1000000,
		}},
	}
	call("POST", "models", model, &m, 201)
	path := "models/chat" + version(m.UpdatedAt)
	model["enabled"] = false
	call("PUT", path, model, &m, 200)
	model["enabled"] = true
	call("PUT", path, model, nil, 409)
	call("DELETE", path, nil, nil, 409)
	var current api.AdminCatalog
	call("GET", "catalog", nil, &current, 200)
	if len(current.Models) != 1 || current.Models[0].Enabled || len(current.Providers) != 1 || current.Providers[0].Name != "当前版本" {
		t.Fatal("stale page overwrote current configuration")
	}
	call("DELETE", "models/chat"+version(m.UpdatedAt), nil, nil, 204)
	call("PUT", path, model, nil, 409)
	call("DELETE", "providers/primary"+version(p.UpdatedAt), nil, nil, 204)
}
