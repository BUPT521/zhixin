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

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/config"
)

func newProbeAdmin(t *testing.T, providers []ProviderRecord, models []ModelRecord, box *config.Box) (*Admin, *failingReloadCatalog) {
	t.Helper()
	log := slog.New(slog.NewJSONHandler(io.Discard, nil))
	cat := &failingReloadCatalog{providers: providers, models: models}
	r := NewRouter(cat, box, log)
	if err := r.Reload(t.Context()); err != nil {
		t.Fatal(err)
	}
	cfg := baseConfig()
	cfg.MicroYuanPerPoint = 100
	p := NewRoutedHandler(cfg, r, failingQuotaProxy{}, nil, time.UTC, log)
	return NewAdmin(p, cat, box, 1<<20), cat
}

func TestAdminTestProviderAndDashScope(t *testing.T) {
	var mode string
	var gotAuth string
	var gotPath string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotAuth = r.Header.Get("Authorization")
		gotPath = r.URL.Path
		switch mode {
		case "models-ok":
			_, _ = w.Write([]byte(`{"data":[{"id":"b"},{"id":""},{"id":"a"}]}`))
		case "models-bad-json":
			_, _ = w.Write([]byte(`{`))
		case "status-401":
			w.WriteHeader(http.StatusUnauthorized)
		case "ds-ok":
			_, _ = w.Write([]byte(`{"embeddings":[{"index":0,"embedding":[1,2]}],"usage":{"total_tokens":2}}`))
		case "ds-bad":
			_, _ = w.Write([]byte(`{"embeddings":[]}`))
		case "ds-500":
			w.WriteHeader(http.StatusInternalServerError)
		}
	}))
	defer srv.Close()

	box := config.Random()
	sealed, err := box.Seal("sk-probe", KeyAAD("p1", srv.URL))
	if err != nil {
		t.Fatal(err)
	}
	admin, cat := newProbeAdmin(t, []ProviderRecord{
		{ID: "p1", BaseURL: srv.URL, APIKeySealed: sealed, Protocol: ProviderProtocolOpenAI, Enabled: true},
		{ID: "pbroken", BaseURL: srv.URL, APIKeySealed: "corrupt-cipher", Protocol: ProviderProtocolOpenAI, Enabled: true},
		{ID: "pds", BaseURL: srv.URL, APIKeySealed: "", Protocol: ProviderProtocolDashScope, Enabled: true},
		{ID: "pds-empty", BaseURL: srv.URL, APIKeySealed: "", Protocol: ProviderProtocolDashScope, Enabled: true},
		{ID: "pdown", BaseURL: "http://127.0.0.1:1", Protocol: ProviderProtocolOpenAI, Enabled: true},
	}, []ModelRecord{
		{
			Name: "emb-ds", Kind: KindEmbedding, Dimensions: 2, Enabled: true,
			Routes: []Route{{ProviderID: "pds", UpstreamModel: "text-embedding-v4", Enabled: true}},
		},
	}, box)

	call := func(id string) *httptest.ResponseRecorder {
		rec := httptest.NewRecorder()
		admin.TestProvider(rec, httptest.NewRequest(http.MethodPost, "/admin/v1/providers/"+id+"/test", nil), id)
		return rec
	}

	// Reload 失败返回 500；来源不存在返回 404。
	cat.providersErr = errors.New("db down")
	if rec := call("p1"); rec.Code != http.StatusInternalServerError {
		t.Fatalf("Reload 失败期望 500，得到 %d", rec.Code)
	}
	cat.providersErr = nil
	if rec := call("missing"); rec.Code != http.StatusNotFound {
		t.Fatalf("不存在的来源期望 404，得到 %d", rec.Code)
	}

	// 密钥无法解密返回 ok=false 与错误说明。
	probe := adminResponse[api.AdminProbe](t, call("pbroken"), http.StatusOK)
	if probe.Ok || probe.Error == nil || !strings.Contains(*probe.Error, "ZHIXIN_SECRET_KEY") {
		t.Fatalf("损坏密钥结果不符: %+v", probe)
	}

	// OpenAI 兼容 /models 成功并排序、过滤空 id、携带 Authorization。
	mode = "models-ok"
	probe = adminResponse[api.AdminProbe](t, call("p1"), http.StatusOK)
	if !probe.Ok || gotPath != "/models" || gotAuth != "Bearer sk-probe" {
		t.Fatalf("TestProvider 成功不符: probe=%+v path=%q auth=%q", probe, gotPath, gotAuth)
	}
	if probe.Models == nil || len(*probe.Models) != 2 || (*probe.Models)[0] != "a" || (*probe.Models)[1] != "b" {
		t.Fatalf("模型列表应过滤空项并排序，得到 %+v", probe.Models)
	}

	// OpenAI 兼容 HTTP 错误、非法 JSON 与连接失败。
	mode = "status-401"
	probe = adminResponse[api.AdminProbe](t, call("p1"), http.StatusOK)
	if probe.Ok || probe.Status == nil || *probe.Status != 401 || probe.Error == nil {
		t.Fatalf("401 结果不符: %+v", probe)
	}
	mode = "models-bad-json"
	probe = adminResponse[api.AdminProbe](t, call("p1"), http.StatusOK)
	if probe.Ok || probe.Error == nil || !strings.Contains(*probe.Error, "模型列表") {
		t.Fatalf("非法模型列表结果不符: %+v", probe)
	}
	probe = adminResponse[api.AdminProbe](t, call("pdown"), http.StatusOK)
	if probe.Ok || probe.Error == nil || !strings.Contains(*probe.Error, "无法连接") {
		t.Fatalf("连接失败结果不符: %+v", probe)
	}

	// DashScope：无嵌入路由、成功、HTTP 错误、无效响应。
	probe = adminResponse[api.AdminProbe](t, call("pds-empty"), http.StatusOK)
	if probe.Ok || probe.Error == nil || !strings.Contains(*probe.Error, "embedding route") {
		t.Fatalf("无嵌入路由结果不符: %+v", probe)
	}
	mode = "ds-ok"
	probe = adminResponse[api.AdminProbe](t, call("pds"), http.StatusOK)
	if !probe.Ok || gotPath != dashScopeEmbeddingPath {
		t.Fatalf("DashScope 成功不符: probe=%+v path=%q", probe, gotPath)
	}
	mode = "ds-500"
	probe = adminResponse[api.AdminProbe](t, call("pds"), http.StatusOK)
	if probe.Ok || probe.Status == nil || *probe.Status != 500 {
		t.Fatalf("DashScope 500 结果不符: %+v", probe)
	}
	mode = "ds-bad"
	probe = adminResponse[api.AdminProbe](t, call("pds"), http.StatusOK)
	if probe.Ok || probe.Error == nil || !strings.Contains(*probe.Error, "嵌入响应") {
		t.Fatalf("DashScope 无效响应结果不符: %+v", probe)
	}
}

func TestAdminTestModelAndHelpers(t *testing.T) {
	// probeFailure 与 stringPointer。
	if got := probeFailure(nil, "empty"); got != "empty" {
		t.Fatalf("空 trace 期望 empty，得到 %q", got)
	}
	if got := probeFailure([]api.AdminProbeAttempt{{}}, "empty"); got != "没有来源返回可用的响应" {
		t.Fatalf("无 error 期望默认文案，得到 %q", got)
	}
	msg := "boom"
	if got := probeFailure([]api.AdminProbeAttempt{{Error: &msg}}, "empty"); got != "boom" {
		t.Fatalf("期望 boom，得到 %q", got)
	}
	pCopy := stringPointer(msg)
	msg = "changed"
	if *pCopy != "boom" {
		t.Fatalf("stringPointer 应保留副本，得到 %q", *pCopy)
	}

	var mode string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch mode {
		case "chat-ok":
			_, _ = w.Write([]byte(`{"id":"r1","object":"response","status":"completed","output":[],"usage":{"input_tokens":1,"output_tokens":1,"total_tokens":2}}`))
		case "chat-500":
			w.WriteHeader(http.StatusInternalServerError)
		case "emb-ok":
			_, _ = w.Write([]byte(`{"data":[{"index":0,"embedding":[1,2]}],"usage":{"prompt_tokens":2,"total_tokens":2}}`))
		case "emb-400":
			w.WriteHeader(http.StatusBadRequest)
		case "emb-bad":
			_, _ = w.Write([]byte(`{"data":[]}`))
		}
	}))
	defer srv.Close()

	price := int64(100)
	admin, cat := newProbeAdmin(t, []ProviderRecord{
		{ID: "p1", BaseURL: srv.URL, Protocol: ProviderProtocolOpenAI, Enabled: true},
	}, []ModelRecord{
		{
			Name: "chat", Kind: KindChat, Enabled: true,
			Routes: []Route{{ProviderID: "p1", UpstreamModel: "m-chat", Enabled: true, InputPrice: &price, CachedInputPrice: &price, OutputPrice: &price}},
		},
		{
			Name: "emb", Kind: KindEmbedding, Dimensions: 2, Enabled: true,
			Routes: []Route{{ProviderID: "p1", UpstreamModel: "m-emb", Enabled: true, InputPrice: &price}},
		},
		{
			Name: "disabled", Kind: KindChat, Enabled: false,
			Routes: []Route{{ProviderID: "p1", UpstreamModel: "m-off", Enabled: true}},
		},
	}, nil)

	call := func(name string, params api.PostAdminV1ModelsNameTestParams) *httptest.ResponseRecorder {
		rec := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodPost, "/admin/v1/models/"+name+"/test", nil).WithContext(context.Background())
		admin.TestModel(rec, req, name, params)
		return rec
	}

	// 参数校验、Reload 失败、模型与路由不存在。
	if rec := call("chat", api.PostAdminV1ModelsNameTestParams{ProviderId: strPtr("p1")}); rec.Code != http.StatusBadRequest {
		t.Fatalf("仅传 provider_id 期望 400，得到 %d", rec.Code)
	}
	cat.modelsErr = errors.New("db down")
	if rec := call("chat", api.PostAdminV1ModelsNameTestParams{}); rec.Code != http.StatusInternalServerError {
		t.Fatalf("Reload 失败期望 500，得到 %d", rec.Code)
	}
	cat.modelsErr = nil
	if rec := call("missing", api.PostAdminV1ModelsNameTestParams{}); rec.Code != http.StatusNotFound {
		t.Fatalf("模型不存在期望 404，得到 %d", rec.Code)
	}
	if rec := call("chat", api.PostAdminV1ModelsNameTestParams{ProviderId: strPtr("p1"), UpstreamModel: strPtr("none")}); rec.Code != http.StatusNotFound {
		t.Fatalf("指定路由不存在期望 404，得到 %d", rec.Code)
	}

	// 无可用路由返回 ok=false。
	probe := adminResponse[api.AdminProbe](t, call("disabled", api.PostAdminV1ModelsNameTestParams{}), http.StatusOK)
	if probe.Ok || probe.Error == nil {
		t.Fatalf("禁用模型期望失败说明: %+v", probe)
	}

	// 聊天模型：成功与失败。
	mode = "chat-ok"
	probe = adminResponse[api.AdminProbe](t, call("chat", api.PostAdminV1ModelsNameTestParams{ProviderId: strPtr("p1"), UpstreamModel: strPtr("m-chat")}), http.StatusOK)
	if !probe.Ok || probe.Status == nil || *probe.Status != 200 || probe.ProviderId == nil || *probe.ProviderId != "p1" {
		t.Fatalf("聊天探测成功不符: %+v", probe)
	}
	mode = "chat-500"
	probe = adminResponse[api.AdminProbe](t, call("chat", api.PostAdminV1ModelsNameTestParams{}), http.StatusOK)
	if probe.Ok || probe.Status == nil || *probe.Status != 500 || probe.Error == nil {
		t.Fatalf("聊天探测 500 不符: %+v", probe)
	}

	// 嵌入模型：成功（带 dimensions）、透传 400、无效响应。
	mode = "emb-ok"
	probe = adminResponse[api.AdminProbe](t, call("emb", api.PostAdminV1ModelsNameTestParams{}), http.StatusOK)
	if !probe.Ok || probe.Dimensions == nil || *probe.Dimensions != 2 {
		t.Fatalf("嵌入探测成功不符: %+v", probe)
	}
	mode = "emb-400"
	probe = adminResponse[api.AdminProbe](t, call("emb", api.PostAdminV1ModelsNameTestParams{}), http.StatusOK)
	if probe.Ok || probe.Status == nil || *probe.Status != 400 || probe.Error == nil || *probe.Error != "HTTP 400" {
		t.Fatalf("嵌入探测 400 不符: %+v", probe)
	}
	mode = "emb-bad"
	probe = adminResponse[api.AdminProbe](t, call("emb", api.PostAdminV1ModelsNameTestParams{}), http.StatusOK)
	if probe.Ok || probe.Error == nil {
		t.Fatalf("嵌入探测无效响应不符: %+v", probe)
	}
	// 确认探测 JSON 字段可正常解码（避免未使用导入警告）。
	var raw map[string]any
	if err := json.Unmarshal(call("emb", api.PostAdminV1ModelsNameTestParams{}).Body.Bytes(), &raw); err != nil {
		t.Fatalf("响应应为合法 JSON: %v", err)
	}
}

func TestAdminTestModelReleasesMemoryBudget(t *testing.T) {
	mode := "chat-ok"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch mode {
		case "chat-ok":
			_, _ = w.Write([]byte(`{"id":"r1","object":"response","status":"completed","output":[],"usage":{"input_tokens":1,"output_tokens":1,"total_tokens":2}}`))
		case "chat-incomplete":
			_, _ = w.Write([]byte(`{"id":"r2","object":"response","status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},"output":[],"usage":{"input_tokens":1,"output_tokens":1,"total_tokens":2}}`))
		}
	}))
	defer srv.Close()

	price := int64(100)
	admin, _ := newProbeAdmin(t, []ProviderRecord{
		{ID: "p1", BaseURL: srv.URL, Protocol: ProviderProtocolOpenAI, Enabled: true},
	}, []ModelRecord{
		{
			Name: "chat", Kind: KindChat, Enabled: true,
			Routes: []Route{{ProviderID: "p1", UpstreamModel: "m-chat", Enabled: true, InputPrice: &price, CachedInputPrice: &price, OutputPrice: &price}},
		},
	}, nil)
	admin.proxy.mem = newByteBudget(admin.proxy.cfg.MaxResponseBytes)

	call := func() api.AdminProbe {
		rec := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodPost, "/admin/v1/models/chat/test", nil).WithContext(context.Background())
		admin.TestModel(rec, req, "chat", api.PostAdminV1ModelsNameTestParams{})
		return adminResponse[api.AdminProbe](t, rec, http.StatusOK)
	}

	if probe := call(); !probe.Ok {
		t.Fatalf("首次探测应成功: %+v", probe)
	}
	if inUse := admin.proxy.mem.inUse(); inUse != 0 {
		t.Fatalf("成功探测后不应泄漏内存预算，剩余 %d", inUse)
	}
	mode = "chat-incomplete"
	if probe := call(); probe.Ok {
		t.Fatalf("未完成探测应返回 ok=false: %+v", probe)
	}
	if inUse := admin.proxy.mem.inUse(); inUse != 0 {
		t.Fatalf("未完成探测后不应泄漏内存预算，剩余 %d", inUse)
	}
	mode = "chat-ok"
	if probe := call(); !probe.Ok {
		t.Fatalf("连续第三次探测应仍可获得内存预算: %+v", probe)
	}
}
