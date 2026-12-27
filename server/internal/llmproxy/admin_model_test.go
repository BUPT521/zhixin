package llmproxy

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// adminChatRoute 是启用中的聊天路由，三个单价齐全。
func adminChatRoute(provider, upstream string) api.AdminRouteInput {
	return api.AdminRouteInput{
		ProviderId: provider, UpstreamModel: upstream,
		InputPrice: int64Ptr(1000), CachedInputPrice: int64Ptr(500), OutputPrice: int64Ptr(2000),
	}
}

// adminEmbedRoute 是启用中的嵌入路由，只填输入单价。
func adminEmbedRoute(provider, upstream string) api.AdminRouteInput {
	return api.AdminRouteInput{ProviderId: provider, UpstreamModel: upstream, InputPrice: int64Ptr(1000)}
}

// adminModelFixture 放好 openai 来源与百炼来源，供模型校验用。
func adminModelFixture(t *testing.T) *adminTestEnv {
	t.Helper()
	return newAdminTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", "https://api.example.com/v1", "sk-key")
		putProvider(t, c, box, "dash", "https://dashscope.aliyuncs.com/api/v1", "sk-key")
		setProviderProtocol(t, c, "dash", ProviderProtocolDashScope)
	})
}

func adminExpectDetail(t *testing.T, rec *httptest.ResponseRecorder, want string) {
	t.Helper()
	p := adminProblem(t, rec, http.StatusBadRequest, httpx.CodeInvalidRequest)
	if p.Detail == nil || !strings.Contains(*p.Detail, want) {
		t.Fatalf("错误说明应包含 %q，得到 %+v", want, p.Detail)
	}
}

func TestAdminCreateModelDefaultsAndList(t *testing.T) {
	env := adminModelFixture(t)
	rec := adminCall(t, api.AdminModelInput{
		Kind:   api.Chat,
		Name:   strPtr("chat-model"),
		Note:   strPtr(" 一条说明 "),
		Routes: []api.AdminRouteInput{adminChatRoute("up", "upstream-chat")},
	}, env.admin.CreateModel)
	created := adminResponse[api.AdminModel](t, rec, http.StatusCreated)
	if created.Name != "chat-model" || created.Kind != api.Chat || !created.Enabled || created.Note != "一条说明" {
		t.Fatalf("新建模型的基本字段不对：%+v", created)
	}
	if created.Dimensions != nil || !created.Available || created.UpdatedAt == nil {
		t.Fatalf("聊天模型不应带维度，且启用后应可用：%+v", created)
	}
	if len(created.Routes) != 1 {
		t.Fatalf("应只有一条路由：%+v", created.Routes)
	}
	route := created.Routes[0]
	if route.Priority != 0 || route.Weight != 1 || !route.Enabled {
		t.Fatalf("优先级、权重与启用状态应取默认值：%+v", route)
	}
	if route.SupportsTools || route.SupportsImages {
		t.Fatalf("未声明的能力应为关闭状态：%+v", route)
	}
	if route.InputPrice == nil || *route.InputPrice != 1000 || route.CachedInputPrice == nil || *route.CachedInputPrice != 500 ||
		route.OutputPrice == nil || *route.OutputPrice != 2000 {
		t.Fatalf("单价应原样返回：%+v", route)
	}
	if route.State != api.AdminRouteStateReady {
		t.Fatalf("健康的路由应为 ready：%+v", route)
	}

	// 嵌入模型的维度会出现在列表里。
	rec = adminCall(t, api.AdminModelInput{
		Kind: api.Embedding, Name: strPtr("embed-model"), Dimensions: intPtr(1024),
		Routes: []api.AdminRouteInput{adminEmbedRoute("up", "upstream-embed")},
	}, env.admin.CreateModel)
	embed := adminResponse[api.AdminModel](t, rec, http.StatusCreated)
	if embed.Dimensions == nil || *embed.Dimensions != 1024 {
		t.Fatalf("嵌入模型应带维度：%+v", embed)
	}
	// 同一模型名再建一次返回 409，不覆盖已有路由。
	adminProblem(t, adminCall(t, api.AdminModelInput{
		Kind: api.Chat, Name: strPtr("chat-model"), Routes: []api.AdminRouteInput{adminChatRoute("up", "other")},
	}, env.admin.CreateModel), http.StatusConflict, httpx.CodeConflict)

	list := adminResponse[api.AdminModelList](t, adminCall(t, nil, env.admin.ListModels), http.StatusOK)
	if len(list.Data) != 2 {
		t.Fatalf("列表应有两条模型：%+v", list.Data)
	}
	for _, m := range list.Data {
		if m.Name == "chat-model" && m.Routes[0].UpstreamModel != "upstream-chat" {
			t.Fatalf("重复创建不应覆盖已有模型：%+v", m)
		}
	}
}

func TestAdminModelValidation(t *testing.T) {
	env := adminModelFixture(t)
	tooMany := make([]api.AdminRouteInput, 17)
	for i := range tooMany {
		tooMany[i] = adminChatRoute("up", "m"+string(rune('a'+i)))
	}
	chatNoPrices := api.AdminRouteInput{ProviderId: "up", UpstreamModel: "m"}
	chatPartial := api.AdminRouteInput{ProviderId: "up", UpstreamModel: "m", InputPrice: int64Ptr(10)}
	chatBadPriority := adminChatRoute("up", "m")
	chatBadPriority.Priority = intPtr(101)
	chatBadWeight := adminChatRoute("up", "m")
	chatBadWeight.Weight = intPtr(0)
	chatBadBatch := adminChatRoute("up", "m")
	chatBadBatch.MaxBatch = intPtr(2049)
	chatBadInput := adminChatRoute("up", "m")
	chatBadInput.InputPrice = int64Ptr(1_000_000_001)
	chatBadCached := adminChatRoute("up", "m")
	chatBadCached.CachedInputPrice = int64Ptr(-1)
	chatBadOutput := adminChatRoute("up", "m")
	chatBadOutput.OutputPrice = int64Ptr(1_000_000_001)
	chatEmptyUpstream := adminChatRoute("up", "")
	chatLongUpstream := adminChatRoute("up", strings.Repeat("m", 129))
	dashChat := adminChatRoute("dash", "m")
	embedWithOutput := adminEmbedRoute("up", "m")
	embedWithOutput.OutputPrice = int64Ptr(10)
	embedNoPrice := api.AdminRouteInput{ProviderId: "up", UpstreamModel: "m"}
	mixedEmbed := []api.AdminRouteInput{adminEmbedRoute("up", "a"), adminEmbedRoute("dash", "b")}

	for _, tc := range []struct {
		name   string
		input  api.AdminModelInput
		detail string
	}{
		{"名称带斜杠", api.AdminModelInput{Kind: api.Chat, Name: strPtr("bad/name"), Routes: []api.AdminRouteInput{adminChatRoute("up", "m")}}, "name: letters"},
		{"用途不支持", api.AdminModelInput{Kind: "rerank", Name: strPtr("m"), Routes: []api.AdminRouteInput{adminChatRoute("up", "m")}}, "kind: chat or embedding"},
		{"聊天模型带维度", api.AdminModelInput{Kind: api.Chat, Name: strPtr("m"), Dimensions: intPtr(8), Routes: []api.AdminRouteInput{adminChatRoute("up", "m")}}, "dimensions only applies"},
		{"维度为 0", api.AdminModelInput{Kind: api.Embedding, Name: strPtr("m"), Dimensions: intPtr(0), Routes: []api.AdminRouteInput{adminEmbedRoute("up", "m")}}, "dimensions: 1 to 8192"},
		{"维度超过上限", api.AdminModelInput{Kind: api.Embedding, Name: strPtr("m"), Dimensions: intPtr(8193), Routes: []api.AdminRouteInput{adminEmbedRoute("up", "m")}}, "dimensions: 1 to 8192"},
		{"备注过长", api.AdminModelInput{Kind: api.Chat, Name: strPtr("m"), Note: strPtr(strings.Repeat("注", 201)), Routes: []api.AdminRouteInput{adminChatRoute("up", "m")}}, "note is too long"},
		{"没有路由", api.AdminModelInput{Kind: api.Chat, Name: strPtr("m")}, "routes: 1 to 16"},
		{"路由超过 16 条", api.AdminModelInput{Kind: api.Chat, Name: strPtr("m"), Routes: tooMany}, "routes: 1 to 16"},
		{"上游模型名为空", api.AdminModelInput{Kind: api.Chat, Name: strPtr("m"), Routes: []api.AdminRouteInput{chatEmptyUpstream}}, "upstream_model is required"},
		{"上游模型名过长", api.AdminModelInput{Kind: api.Chat, Name: strPtr("m"), Routes: []api.AdminRouteInput{chatLongUpstream}}, "upstream_model is required"},
		{"优先级越界", api.AdminModelInput{Kind: api.Chat, Name: strPtr("m"), Routes: []api.AdminRouteInput{chatBadPriority}}, "priority 0 to 100"},
		{"权重为 0", api.AdminModelInput{Kind: api.Chat, Name: strPtr("m"), Routes: []api.AdminRouteInput{chatBadWeight}}, "weight 1 to 1000"},
		{"批次上限越界", api.AdminModelInput{Kind: api.Chat, Name: strPtr("m"), Routes: []api.AdminRouteInput{chatBadBatch}}, "max_batch 0 to 2048"},
		{"输入单价越界", api.AdminModelInput{Kind: api.Chat, Name: strPtr("m"), Routes: []api.AdminRouteInput{chatBadInput}}, "input_price 0 to 1000000000"},
		{"缓存单价为负", api.AdminModelInput{Kind: api.Chat, Name: strPtr("m"), Routes: []api.AdminRouteInput{chatBadCached}}, "cached_input_price 0 to 1000000000"},
		{"输出单价越界", api.AdminModelInput{Kind: api.Chat, Name: strPtr("m"), Routes: []api.AdminRouteInput{chatBadOutput}}, "output_price 0 to 1000000000"},
		{"嵌入路由带输出单价", api.AdminModelInput{Kind: api.Embedding, Name: strPtr("m"), Routes: []api.AdminRouteInput{embedWithOutput}}, "only apply to chat models"},
		{"聊天路由只填部分单价", api.AdminModelInput{Kind: api.Chat, Name: strPtr("m"), Routes: []api.AdminRouteInput{chatPartial}}, "provide input_price, cached_input_price and output_price together"},
		{"启用的聊天路由没有单价", api.AdminModelInput{Kind: api.Chat, Name: strPtr("m"), Routes: []api.AdminRouteInput{chatNoPrices}}, "are required for enabled chat routes"},
		{"启用的嵌入路由没有单价", api.AdminModelInput{Kind: api.Embedding, Name: strPtr("m"), Routes: []api.AdminRouteInput{embedNoPrice}}, "input_price is required for enabled embedding routes"},
		{"路由重复", api.AdminModelInput{Kind: api.Chat, Name: strPtr("m"), Routes: []api.AdminRouteInput{adminChatRoute("up", "same"), adminChatRoute("up", "same")}}, "duplicate provider_id and upstream_model"},
		{"来源不存在", api.AdminModelInput{Kind: api.Chat, Name: strPtr("m"), Routes: []api.AdminRouteInput{adminChatRoute("ghost", "m")}}, "provider_id does not exist"},
		{"聊天路由指向百炼来源", api.AdminModelInput{Kind: api.Chat, Name: strPtr("m"), Routes: []api.AdminRouteInput{dashChat}}, "dashscope protocol only applies to embedding models"},
		{"嵌入路由混用协议", api.AdminModelInput{Kind: api.Embedding, Name: strPtr("m"), Routes: mixedEmbed}, "embedding routes must use the same provider protocol"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			adminExpectDetail(t, adminCall(t, tc.input, env.admin.CreateModel), tc.detail)
		})
	}

	// 停用的模型允许保留没有单价的路由：改配置时不强迫管理员先填价。
	disabled := api.AdminModelInput{
		Kind: api.Chat, Name: strPtr("disabled"), Enabled: boolPtr(false),
		Routes: []api.AdminRouteInput{{ProviderId: "up", UpstreamModel: "disabled", Enabled: boolPtr(false)}},
	}
	created := adminResponse[api.AdminModel](t, adminCall(t, disabled, env.admin.CreateModel), http.StatusCreated)
	if created.Enabled || created.Available || created.Routes[0].State != api.AdminRouteStateDisabled {
		t.Fatalf("停用的模型应显示为不可用：%+v", created)
	}
}

func TestAdminUpdateAndDeleteModel(t *testing.T) {
	env := adminModelFixture(t)
	adminResponse[api.AdminModel](t, adminCall(t, api.AdminModelInput{
		Kind: api.Chat, Name: strPtr("chat-model"), Routes: []api.AdminRouteInput{adminChatRoute("up", "m")},
	}, env.admin.CreateModel), http.StatusCreated)

	// 名称不存在、名称与路径不一致、路径名非法。
	adminProblem(t, adminCall(t, api.AdminModelInput{Kind: api.Chat, Routes: []api.AdminRouteInput{adminChatRoute("up", "m")}},
		func(w http.ResponseWriter, r *http.Request) { env.admin.PutModel(w, r, "missing", nil) }), http.StatusNotFound, httpx.CodeNotFound)
	adminProblem(t, adminCall(t, api.AdminModelInput{Kind: api.Chat, Name: strPtr("other"), Routes: []api.AdminRouteInput{adminChatRoute("up", "m")}},
		func(w http.ResponseWriter, r *http.Request) { env.admin.PutModel(w, r, "chat-model", nil) }), http.StatusBadRequest, httpx.CodeInvalidRequest)
	adminProblem(t, adminCall(t, api.AdminModelInput{Kind: api.Chat, Routes: []api.AdminRouteInput{adminChatRoute("up", "m")}},
		func(w http.ResponseWriter, r *http.Request) { env.admin.PutModel(w, r, "bad/name", nil) }), http.StatusBadRequest, httpx.CodeInvalidRequest)

	// 新增一条备用路由并调整优先级。
	alias := adminChatRoute("up", "backup")
	alias.VerifiedVersion = strPtr("m")
	rec := adminCall(t, api.AdminModelInput{
		Kind: api.Chat, Name: strPtr("chat-model"), Enabled: boolPtr(true),
		Routes: []api.AdminRouteInput{adminChatRoute("up", "m"), alias},
	}, func(w http.ResponseWriter, r *http.Request) { env.admin.PutModel(w, r, "chat-model", nil) })
	updated := adminResponse[api.AdminModel](t, rec, http.StatusOK)
	if len(updated.Routes) != 2 || updated.Routes[1].UpstreamModel != "backup" {
		t.Fatalf("修改应整体替换路由：%+v", updated.Routes)
	}

	// 删除不存在的模型与成功删除。
	adminProblem(t, adminCall(t, nil, func(w http.ResponseWriter, r *http.Request) { env.admin.DeleteModel(w, r, "missing", nil) }),
		http.StatusNotFound, httpx.CodeNotFound)
	rec = adminCall(t, nil, func(w http.ResponseWriter, r *http.Request) { env.admin.DeleteModel(w, r, "chat-model", nil) })
	if rec.Code != http.StatusNoContent || rec.Body.Len() != 0 {
		t.Fatalf("删除成功应回 204 且没有正文，得到 %d %q", rec.Code, rec.Body.String())
	}
	if _, found := env.proxy.router.current().model("chat-model"); found {
		t.Fatalf("删除之后快照里不应还有这个模型")
	}
	list := adminResponse[api.AdminModelList](t, adminCall(t, nil, env.admin.ListModels), http.StatusOK)
	if len(list.Data) != 0 {
		t.Fatalf("模型应已删空：%+v", list.Data)
	}
}

func TestAdminModelStorageFailures(t *testing.T) {
	boom := errors.New("storage down")
	env := adminModelFixture(t)
	adminResponse[api.AdminModel](t, adminCall(t, api.AdminModelInput{
		Kind: api.Chat, Name: strPtr("chat-model"), Routes: []api.AdminRouteInput{adminChatRoute("up", "m")},
	}, env.admin.CreateModel), http.StatusCreated)

	env.useCatalog(adminFailingCatalog{Catalog: env.catalog, errModels: boom})
	adminProblem(t, adminCall(t, nil, env.admin.ListModels), http.StatusInternalServerError, httpx.CodeInternal)
	// 新建模型要先刷新快照，读取模型失败时不写库。
	adminProblem(t, adminCall(t, api.AdminModelInput{
		Kind: api.Chat, Name: strPtr("new-model"), Routes: []api.AdminRouteInput{adminChatRoute("up", "m")},
	}, env.admin.CreateModel), http.StatusInternalServerError, httpx.CodeInternal)
	adminProblem(t, adminCall(t, nil, func(w http.ResponseWriter, r *http.Request) { env.admin.DeleteModel(w, r, "chat-model", nil) }),
		http.StatusInternalServerError, httpx.CodeInternal)

	// 写模型时存储报来源不存在与一般错误。
	env.useCatalog(adminFailingCatalog{Catalog: env.catalog, errPutModel: ErrUnknownProvider})
	adminExpectDetail(t, adminCall(t, api.AdminModelInput{
		Kind: api.Chat, Name: strPtr("new-model"), Routes: []api.AdminRouteInput{adminChatRoute("up", "m")},
	}, env.admin.CreateModel), "provider_id does not exist")
	env.useCatalog(adminFailingCatalog{Catalog: env.catalog, errPutModel: boom})
	adminProblem(t, adminCall(t, api.AdminModelInput{
		Kind: api.Chat, Name: strPtr("new-model"), Routes: []api.AdminRouteInput{adminChatRoute("up", "m")},
	}, env.admin.CreateModel), http.StatusInternalServerError, httpx.CodeInternal)

	// 删除时另一个请求先删掉了：DeleteModel 回 404。
	env.useCatalog(adminFailingCatalog{Catalog: env.catalog, errDeleteModel: ErrNotFound})
	adminProblem(t, adminCall(t, nil, func(w http.ResponseWriter, r *http.Request) { env.admin.DeleteModel(w, r, "chat-model", nil) }),
		http.StatusNotFound, httpx.CodeNotFound)
	env.useCatalog(adminFailingCatalog{Catalog: env.catalog, errDeleteModel: boom})
	adminProblem(t, adminCall(t, nil, func(w http.ResponseWriter, r *http.Request) { env.admin.DeleteModel(w, r, "chat-model", nil) }),
		http.StatusInternalServerError, httpx.CodeInternal)
}
