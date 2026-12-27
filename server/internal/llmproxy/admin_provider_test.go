package llmproxy

import (
	"context"
	"errors"
	"net/http"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// adminFindProvider 在列表里按编号找一条来源；列表顺序由存储决定，不按位置断言。
func adminFindProvider(t *testing.T, list api.AdminProviderList, id string) api.AdminProvider {
	t.Helper()
	for _, p := range list.Data {
		if p.Id == id {
			return p
		}
	}
	t.Fatalf("来源列表里没有 %q：%+v", id, list.Data)
	return api.AdminProvider{}
}

func TestAdminCreateProviderSavesKeyHintAndDefaults(t *testing.T) {
	env := newAdminTestServer(t, baseConfig(), nil)
	rec := adminCall(t, api.AdminProviderInput{
		Id:      strPtr("openai-main"),
		BaseUrl: "https://api.example.com/v1/",
		Name:    strPtr("  主来源  "),
		Note:    strPtr(" 搬到新机房 "),
		ApiKey:  strPtr("sk-abcdefghij"),
	}, env.admin.CreateProvider)
	created := adminResponse[api.AdminProvider](t, rec, http.StatusCreated)
	if created.Id != "openai-main" || created.Name != "主来源" || created.Note != "搬到新机房" {
		t.Fatalf("名称与备注应去掉首尾空白：%+v", created)
	}
	if created.BaseUrl != "https://api.example.com/v1" {
		t.Fatalf("地址末尾的斜杠应去掉：%q", created.BaseUrl)
	}
	if created.Protocol != api.Openai || !created.Enabled {
		t.Fatalf("新建来源默认启用、协议为 openai：%+v", created)
	}
	if !created.HasKey || created.KeyHint == nil || *created.KeyHint != "ghij" {
		t.Fatalf("key 应只回末四位：%+v", created)
	}
	if created.UpdatedAt == nil {
		t.Fatalf("新建来源应带上更新时间：%+v", created)
	}

	stored, err := env.catalog.Provider(context.Background(), "openai-main")
	if err != nil {
		t.Fatal(err)
	}
	if stored.APIKeySealed == "" || stored.APIKeySealed == "sk-abcdefghij" || stored.KeyHint != "ghij" {
		t.Fatalf("库里应只存密文与末四位：%+v", stored)
	}
	key, err := env.box.Open(stored.APIKeySealed, KeyAAD(stored.ID, stored.BaseURL))
	if err != nil || key != "sk-abcdefghij" {
		t.Fatalf("密文应能用来源编号与地址解开：%q, %v", key, err)
	}

	// 列表反映保存结果，并带出新来源。
	list := adminResponse[api.AdminProviderList](t, adminCall(t, nil, env.admin.ListProviders), http.StatusOK)
	got := adminFindProvider(t, list, "openai-main")
	if got.BaseUrl != created.BaseUrl || !got.HasKey || got.Health.State != api.AdminHealthStateOk {
		t.Fatalf("列表里的来源与新建结果不一致：%+v", got)
	}
	if got.Health.ConsecutiveFailures != 0 || got.Health.LastError != nil {
		t.Fatalf("没有失败记录时健康状态应为零值：%+v", got.Health)
	}

	// 编号重复时返回 409，不覆盖已有来源。
	conflict := adminProblem(t, adminCall(t, api.AdminProviderInput{Id: strPtr("openai-main"), BaseUrl: "https://other.example.com/v1"}, env.admin.CreateProvider),
		http.StatusConflict, httpx.CodeConflict)
	if conflict.Detail == nil {
		t.Fatalf("冲突响应应给出说明：%+v", conflict)
	}
	stored, err = env.catalog.Provider(context.Background(), "openai-main")
	if err != nil || stored.BaseURL != "https://api.example.com/v1" {
		t.Fatalf("重复编号不应改动已有来源：%+v, %v", stored, err)
	}
}

func TestAdminCreateProviderWithoutKey(t *testing.T) {
	env := newAdminTestServer(t, baseConfig(), nil)
	rec := adminCall(t, api.AdminProviderInput{Id: strPtr("plain"), BaseUrl: "http://127.0.0.1:8080", Enabled: boolPtr(false)}, env.admin.CreateProvider)
	created := adminResponse[api.AdminProvider](t, rec, http.StatusCreated)
	if created.HasKey || created.KeyHint != nil {
		t.Fatalf("没有填 key 时不应报出 key 信息：%+v", created)
	}
	if created.Enabled {
		t.Fatalf("请求里 enabled=false 应当保存：%+v", created)
	}
	if created.Name != "plain" {
		t.Fatalf("省略名称时用编号：%+v", created)
	}
}

func TestAdminCreateProviderValidation(t *testing.T) {
	env := newAdminTestServer(t, baseConfig(), nil)
	longName, longNote := strings.Repeat("名", 65), strings.Repeat("注", 201)
	for _, tc := range []struct {
		name   string
		input  any
		status int
	}{
		{"编号大写", api.AdminProviderInput{Id: strPtr("Upper"), BaseUrl: "https://api.example.com/v1"}, http.StatusBadRequest},
		{"编号以连字符开头", api.AdminProviderInput{Id: strPtr("-lead"), BaseUrl: "https://api.example.com/v1"}, http.StatusBadRequest},
		{"缺少编号", api.AdminProviderInput{BaseUrl: "https://api.example.com/v1"}, http.StatusBadRequest},
		{"地址没有协议", api.AdminProviderInput{Id: strPtr("p"), BaseUrl: "api.example.com/v1"}, http.StatusBadRequest},
		{"地址协议不是 http", api.AdminProviderInput{Id: strPtr("p"), BaseUrl: "ftp://api.example.com/v1"}, http.StatusBadRequest},
		{"地址带用户名", api.AdminProviderInput{Id: strPtr("p"), BaseUrl: "https://user@api.example.com/v1"}, http.StatusBadRequest},
		{"地址带查询串", api.AdminProviderInput{Id: strPtr("p"), BaseUrl: "https://api.example.com/v1?x=1"}, http.StatusBadRequest},
		{"地址带片段", api.AdminProviderInput{Id: strPtr("p"), BaseUrl: "https://api.example.com/v1#frag"}, http.StatusBadRequest},
		{"地址为空", api.AdminProviderInput{Id: strPtr("p"), BaseUrl: " "}, http.StatusBadRequest},
		{"协议不支持", api.AdminProviderInput{Id: strPtr("p"), BaseUrl: "https://api.example.com/v1", Protocol: apiProtocolPtr("grpc")}, http.StatusBadRequest},
		{"key 带空格", api.AdminProviderInput{Id: strPtr("p"), BaseUrl: "https://api.example.com/v1", ApiKey: strPtr("sk-a b")}, http.StatusBadRequest},
		{"key 带换行", api.AdminProviderInput{Id: strPtr("p"), BaseUrl: "https://api.example.com/v1", ApiKey: strPtr("sk-a\nb")}, http.StatusBadRequest},
		{"key 含控制符", api.AdminProviderInput{Id: strPtr("p"), BaseUrl: "https://api.example.com/v1", ApiKey: strPtr("a\x00b")}, http.StatusBadRequest},
		{"key 过长", api.AdminProviderInput{Id: strPtr("p"), BaseUrl: "https://api.example.com/v1", ApiKey: strPtr(strings.Repeat("a", 513))}, http.StatusBadRequest},
		{"名称过长", api.AdminProviderInput{Id: strPtr("p"), BaseUrl: "https://api.example.com/v1", Name: &longName}, http.StatusBadRequest},
		{"备注过长", api.AdminProviderInput{Id: strPtr("p"), BaseUrl: "https://api.example.com/v1", Note: &longNote}, http.StatusBadRequest},
		{"请求体有未知字段", map[string]any{"id": "p", "base_url": "https://api.example.com/v1", "bogus": 1}, http.StatusBadRequest},
	} {
		t.Run(tc.name, func(t *testing.T) {
			adminProblem(t, adminCall(t, tc.input, env.admin.CreateProvider), tc.status, httpx.CodeInvalidRequest)
		})
	}

	t.Run("没有密钥箱时不能保存 key", func(t *testing.T) {
		noBox := NewAdmin(env.proxy, env.catalog, nil, 1<<20)
		rec := adminCall(t, api.AdminProviderInput{Id: strPtr("p"), BaseUrl: "https://api.example.com/v1", ApiKey: strPtr("sk-x")}, noBox.CreateProvider)
		adminProblem(t, rec, http.StatusServiceUnavailable, httpx.CodeUnavailable)
	})
}

func TestAdminProviderBaseURL(t *testing.T) {
	env := newAdminTestServer(t, baseConfig(), nil)
	const host = "https://api.example.com"
	for _, base := range []string{
		"https://:443", host + ":", host + ":0", host + ":65536",
		host + "/v1?", host + "/v1#", host + "/a b", host + "/a\\b",
		host + strings.Repeat("/", 513-len(host)),
		host + "/v1/models", host + "/v1/responses/", host + "/v1/embeddings",
		host + "/proxy/v1/chat/completions", host + "/api/v1" + dashScopeEmbeddingPath,
	} {
		t.Run(base, func(t *testing.T) {
			in := api.AdminProviderInput{Id: strPtr("gateway"), BaseUrl: base}
			adminProblem(t, adminCall(t, in, env.admin.CreateProvider), http.StatusBadRequest, httpx.CodeInvalidRequest)
		})
	}
	const gateway = "http://[::1]:8080/custom/models"
	in := api.AdminProviderInput{Id: strPtr("gateway"), BaseUrl: gateway + "/", ApiKey: strPtr(strings.Repeat("x", 508) + "测试字符")}
	got := adminResponse[api.AdminProvider](t, adminCall(t, in, env.admin.CreateProvider), http.StatusCreated)
	if got.BaseUrl != gateway || got.KeyHint == nil || *got.KeyHint != "测试字符" {
		t.Fatalf("自定义网关路径与密钥末四位应完整保留：%+v", got)
	}
}

func apiProtocolPtr(p ProviderProtocol) *api.ProviderProtocol {
	v := api.ProviderProtocol(p)
	return &v
}

func TestAdminUpdateProvider(t *testing.T) {
	env := newAdminTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", "https://api.example.com/v1", "sk-first-key")
	})
	rec := adminCall(t, api.AdminProviderInput{
		BaseUrl: "https://api.example.com/v1",
		Name:    strPtr("改名后"),
		Note:    strPtr("note"),
		Enabled: boolPtr(false),
	}, func(w http.ResponseWriter, r *http.Request) { env.admin.PutProvider(w, r, "up", nil) })
	updated := adminResponse[api.AdminProvider](t, rec, http.StatusOK)
	if updated.Name != "改名后" || updated.Note != "note" || updated.Enabled {
		t.Fatalf("修改来源应保存名称、备注与启用状态：%+v", updated)
	}
	// 没有传 api_key 时保留原 key，末四位不变。
	if !updated.HasKey || updated.KeyHint == nil || *updated.KeyHint != "-key" {
		t.Fatalf("省略 api_key 时应保留原 key：%+v", updated)
	}

	// 编号与路径不一致、路径编号非法、来源不存在。
	adminProblem(t, adminCall(t, api.AdminProviderInput{Id: strPtr("other"), BaseUrl: "https://api.example.com/v1"},
		func(w http.ResponseWriter, r *http.Request) { env.admin.PutProvider(w, r, "up", nil) }), http.StatusBadRequest, httpx.CodeInvalidRequest)
	adminProblem(t, adminCall(t, api.AdminProviderInput{BaseUrl: "https://api.example.com/v1"},
		func(w http.ResponseWriter, r *http.Request) { env.admin.PutProvider(w, r, "UP", nil) }), http.StatusBadRequest, httpx.CodeInvalidRequest)
	adminProblem(t, adminCall(t, api.AdminProviderInput{BaseUrl: "https://api.example.com/v1"},
		func(w http.ResponseWriter, r *http.Request) { env.admin.PutProvider(w, r, "missing", nil) }), http.StatusNotFound, httpx.CodeNotFound)

	// 换了地址却没重新填 key：密文绑定了旧地址，解不开，要求重填。
	adminProblem(t, adminCall(t, api.AdminProviderInput{BaseUrl: "https://new.example.com/v1"},
		func(w http.ResponseWriter, r *http.Request) { env.admin.PutProvider(w, r, "up", nil) }), http.StatusBadRequest, httpx.CodeInvalidRequest)

	// 换地址并重新填 key 之后，密文应当按新地址封装。
	rec = adminCall(t, api.AdminProviderInput{BaseUrl: "https://new.example.com/v1", ApiKey: strPtr("sk-second-key")},
		func(w http.ResponseWriter, r *http.Request) { env.admin.PutProvider(w, r, "up", nil) })
	moved := adminResponse[api.AdminProvider](t, rec, http.StatusOK)
	if moved.BaseUrl != "https://new.example.com/v1" || moved.KeyHint == nil || *moved.KeyHint != "-key" {
		t.Fatalf("换地址并重填 key 应成功：%+v", moved)
	}
	stored, err := env.catalog.Provider(context.Background(), "up")
	if err != nil {
		t.Fatal(err)
	}
	if key, err := env.box.Open(stored.APIKeySealed, KeyAAD("up", "https://new.example.com/v1")); err != nil || key != "sk-second-key" {
		t.Fatalf("密文应按新地址封装：%q, %v", key, err)
	}

	// 传空字符串表示清除 key。
	adminProblem(t, adminCall(t, api.AdminProviderInput{BaseUrl: moved.BaseUrl, ApiKey: strPtr(" \t ")},
		func(w http.ResponseWriter, r *http.Request) { env.admin.PutProvider(w, r, "up", nil) }), http.StatusBadRequest, httpx.CodeInvalidRequest)
	stored, err = env.catalog.Provider(context.Background(), "up")
	if err != nil || stored.APIKeySealed == "" {
		t.Fatalf("纯空白输入不能误清除密钥：%v", err)
	}
	rec = adminCall(t, api.AdminProviderInput{BaseUrl: "https://new.example.com/v1", ApiKey: strPtr("")},
		func(w http.ResponseWriter, r *http.Request) { env.admin.PutProvider(w, r, "up", nil) })
	cleared := adminResponse[api.AdminProvider](t, rec, http.StatusOK)
	if cleared.HasKey || cleared.KeyHint != nil {
		t.Fatalf("空字符串应清除 key：%+v", cleared)
	}
	stored, err = env.catalog.Provider(context.Background(), "up")
	if err != nil || stored.APIKeySealed != "" || stored.KeyHint != "" {
		t.Fatalf("清除后库里不应留下密文：%+v, %v", stored, err)
	}
}

// TestAdminUpdateProviderProtocolWithRoutes 断言还有路由指向来源时不能改协议：
// 聊天路由走不了百炼原生向量协议，改协议要先把路由清掉。
func TestAdminUpdateProviderProtocolWithRoutes(t *testing.T) {
	env := newAdminTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", "https://api.example.com/v1", "sk-key")
		putModel(t, c, ModelRecord{Name: "chat-a", Kind: KindChat, Routes: []Route{{ProviderID: "up", UpstreamModel: "chat-a"}}})
	})
	rec := adminCall(t, api.AdminProviderInput{
		BaseUrl:  "https://api.example.com/v1",
		Protocol: apiProtocolPtr(ProviderProtocolDashScope),
	}, func(w http.ResponseWriter, r *http.Request) { env.admin.PutProvider(w, r, "up", nil) })
	problem := adminProblem(t, rec, http.StatusBadRequest, httpx.CodeInvalidRequest)
	if problem.Extra == nil {
		t.Fatalf("被占用的来源应列出引用它的模型：%+v", problem)
	}
	models, _ := (*problem.Extra)["models"].([]any)
	if len(models) != 1 || models[0] != "chat-a" {
		t.Fatalf("应列出引用这个来源的模型名：%+v", problem.Extra)
	}
	// 协议没有被改动。
	stored, err := env.catalog.Provider(context.Background(), "up")
	if err != nil || stored.Protocol != ProviderProtocolOpenAI {
		t.Fatalf("协议不应被改掉：%+v, %v", stored, err)
	}
}

func TestAdminUpdateProviderProtocolWithoutRoutes(t *testing.T) {
	env := newAdminTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "dash", "https://dashscope.aliyuncs.com/api/v1", "sk-key")
	})
	rec := adminCall(t, api.AdminProviderInput{
		BaseUrl:  "https://dashscope.aliyuncs.com/api/v1",
		Protocol: apiProtocolPtr(ProviderProtocolDashScope),
	}, func(w http.ResponseWriter, r *http.Request) { env.admin.PutProvider(w, r, "dash", nil) })
	updated := adminResponse[api.AdminProvider](t, rec, http.StatusOK)
	if updated.Protocol != api.Dashscope {
		t.Fatalf("没有路由引用时应允许改协议：%+v", updated)
	}
}

func TestAdminDeleteProvider(t *testing.T) {
	env := newAdminTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "used", "https://api.example.com/v1", "sk-key")
		putProvider(t, c, box, "free", "https://api.example.com/v2", "sk-key")
		putModel(t, c, ModelRecord{Name: "chat-a", Kind: KindChat, Routes: []Route{{ProviderID: "used", UpstreamModel: "chat-a"}}})
	})
	if err := env.proxy.router.Reload(context.Background()); err != nil {
		t.Fatal(err)
	}

	adminProblem(t, adminCall(t, nil, func(w http.ResponseWriter, r *http.Request) { env.admin.DeleteProvider(w, r, "missing", nil) }),
		http.StatusNotFound, httpx.CodeNotFound)
	problem := adminProblem(t, adminCall(t, nil, func(w http.ResponseWriter, r *http.Request) { env.admin.DeleteProvider(w, r, "used", nil) }),
		http.StatusConflict, httpx.CodeConflict)
	if problem.Extra == nil {
		t.Fatalf("被引用的来源应列出模型：%+v", problem)
	}

	rec := adminCall(t, nil, func(w http.ResponseWriter, r *http.Request) { env.admin.DeleteProvider(w, r, "free", nil) })
	if rec.Code != http.StatusNoContent || rec.Body.Len() != 0 {
		t.Fatalf("删除成功应回 204 且没有正文，得到 %d %q", rec.Code, rec.Body.String())
	}
	if _, err := env.catalog.Provider(context.Background(), "free"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("来源应已删除：%v", err)
	}
	if _, found := env.proxy.router.current().byID["free"]; found {
		t.Fatalf("删除之后路由快照里不应还有这个来源")
	}
}

func TestAdminProviderStorageFailures(t *testing.T) {
	boom := errors.New("storage down")
	env := newAdminTestServer(t, baseConfig(), nil)
	env.useCatalog(adminFailingCatalog{Catalog: env.catalog, errProviders: boom})

	// 列表要先刷新快照，读取失败时回 500，不能返回空列表冒充“没有来源”。
	adminProblem(t, adminCall(t, nil, env.admin.ListProviders), http.StatusInternalServerError, httpx.CodeInternal)

	env.useCatalog(adminFailingCatalog{Catalog: env.catalog, errProvider: boom})
	adminProblem(t, adminCall(t, api.AdminProviderInput{Id: strPtr("p"), BaseUrl: "https://api.example.com/v1"}, env.admin.CreateProvider),
		http.StatusInternalServerError, httpx.CodeInternal)
	adminProblem(t, adminCall(t, api.AdminProviderInput{BaseUrl: "https://api.example.com/v1"},
		func(w http.ResponseWriter, r *http.Request) { env.admin.PutProvider(w, r, "p", nil) }), http.StatusInternalServerError, httpx.CodeInternal)

	env.useCatalog(adminFailingCatalog{Catalog: env.catalog, errPutProvider: boom})
	adminProblem(t, adminCall(t, api.AdminProviderInput{Id: strPtr("p"), BaseUrl: "https://api.example.com/v1"}, env.admin.CreateProvider),
		http.StatusInternalServerError, httpx.CodeInternal)

	env.useCatalog(adminFailingCatalog{Catalog: env.catalog, errDeleteProvider: boom})
	adminProblem(t, adminCall(t, nil, func(w http.ResponseWriter, r *http.Request) { env.admin.DeleteProvider(w, r, "p", nil) }),
		http.StatusInternalServerError, httpx.CodeInternal)
}

func TestAdminProviderRestrictedAddresses(t *testing.T) {
	cfg := baseConfig()
	cfg.RestrictProviders = true
	env := newAdminTestServer(t, cfg, nil)
	for _, tc := range []struct {
		name string
		url  string
	}{
		{"明文 http", "http://api.example.com/v1"},
		{"回环地址", "https://127.0.0.1/v1"},
		{"IPv6 回环", "https://[::1]/v1"},
		{"内网地址", "https://10.0.0.8/v1"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			adminProblem(t, adminCall(t, api.AdminProviderInput{Id: strPtr("p"), BaseUrl: tc.url}, env.admin.CreateProvider),
				http.StatusBadRequest, httpx.CodeInvalidRequest)
		})
	}
	// 公开的 https 地址照常保存。
	rec := adminCall(t, api.AdminProviderInput{Id: strPtr("p"), BaseUrl: "https://api.example.com/v1"}, env.admin.CreateProvider)
	if created := adminResponse[api.AdminProvider](t, rec, http.StatusCreated); created.Id != "p" {
		t.Fatalf("公开地址应允许保存：%+v", created)
	}
}
