package llmproxy

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"slices"
	"sort"
	"time"
	"unicode/utf8"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

func probeConflict(w http.ResponseWriter, r *http.Request) {
	httpx.WriteProblem(w, r, http.StatusConflict, httpx.CodeConflict, "配置已变更，本次未请求上游。请刷新目录后核对配置。")
}

// TestProvider 先核对页面上确认的版本和协议。读取模型列表时，即使来源已换成
// 百炼原生协议，也不能代替管理员发出可能计费的嵌入请求。
func (a *Admin) TestProvider(w http.ResponseWriter, r *http.Request, id string, params api.PostAdminV1ProvidersIdTestParams) {
	snap, ok := a.fresh(w, r)
	if !ok {
		return
	}
	p, found := snap.byID[id]
	if !found {
		httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
		return
	}
	if (params.ExpectedAt != nil && !params.ExpectedAt.Equal(p.UpdatedAt)) ||
		(params.ExpectedProtocol != nil && ProviderProtocol(*params.ExpectedProtocol) != p.Protocol) {
		probeConflict(w, r)
		return
	}
	out := api.AdminProbe{ProviderId: &p.ID}
	if p.KeyBroken {
		msg := "保存的 key 无法用当前的 ZHIXIN_SECRET_KEY 解密，请重新填写 key"
		out.Error = &msg
		httpx.WriteJSON(w, http.StatusOK, out)
		return
	}
	if p.Protocol == ProviderProtocolDashScope {
		a.testDashScopeProvider(w, r, snap, p, out, params.ExpectedRouteVersion)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 15*time.Second)
	defer cancel()
	start := time.Now()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, p.BaseURL+"/models", nil)
	if err != nil {
		httpx.WriteInternal(w, r, a.proxy.log, err)
		return
	}
	if p.APIKey != "" {
		req.Header.Set("Authorization", "Bearer "+p.APIKey)
	}
	resp, err := a.proxy.sendToProvider(req, p)
	out.LatencyMs = time.Since(start).Milliseconds()
	if err != nil {
		msg := "无法连接模型来源"
		out.Error = &msg
		httpx.WriteJSON(w, http.StatusOK, out)
		return
	}
	defer resp.Body.Close()
	status := resp.StatusCode
	out.Status = &status
	if status >= 300 {
		msg := fmt.Sprintf("HTTP %d", status)
		out.Error = &msg
		httpx.WriteJSON(w, http.StatusOK, out)
		return
	}
	body, err := readResponse(resp.Body, 4<<20)
	var list struct {
		Data []struct {
			ID string `json:"id"`
		} `json:"data"`
	}
	if err != nil || json.Unmarshal(body, &list) != nil || list.Data == nil {
		msg := "来源未返回有效的模型列表"
		out.Error = &msg
		httpx.WriteJSON(w, http.StatusOK, out)
		return
	}
	names := make([]string, 0, len(list.Data))
	for _, d := range list.Data {
		if d.ID != "" {
			names = append(names, d.ID)
		}
	}
	sort.Strings(names)
	if len(names) > 500 {
		names = names[:500]
	}
	out.Ok = true
	out.Models = &names
	httpx.WriteJSON(w, http.StatusOK, out)
}

// testDashScopeProvider 用一条指向这个来源的嵌入路由发送最小原生文本向量请求。
// 百炼原生接口没有 OpenAI 兼容的 /models 列表，因此不能用 TestProvider 的通用
// 探测；这里只检查地址、密钥与响应形状，不写用量，也不占账号额度。
func (a *Admin) testDashScopeProvider(w http.ResponseWriter, r *http.Request, snap *snapshot, p *liveProvider, out api.AdminProbe, expected *string) {
	var model *liveModel
	var route liveRoute
	for _, m := range snap.models {
		if m.Kind != KindEmbedding {
			continue
		}
		for _, rt := range m.Live {
			if rt.ProviderID == p.ID {
				model, route = m, rt
				break
			}
		}
		if model != nil {
			break
		}
	}
	if expected != nil && (model == nil || *expected != model.routeVersion()) {
		probeConflict(w, r)
		return
	}
	if model == nil {
		msg := "dashscope protocol only applies to embedding models; configure an embedding route for this provider first"
		out.Error = &msg
		httpx.WriteJSON(w, http.StatusOK, out)
		return
	}
	body, err := buildDashScopeEmbeddingRequest(route.UpstreamModel, EmbeddingPurposeDocument, model.Dimensions, []string{"知新：测试连接"})
	if err != nil {
		msg := "无法构造嵌入探测请求"
		out.Error = &msg
		httpx.WriteJSON(w, http.StatusOK, out)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 15*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, p.BaseURL+dashScopeEmbeddingPath, bytes.NewReader(body))
	if err != nil {
		msg := "无法构造嵌入探测请求"
		out.Error = &msg
		httpx.WriteJSON(w, http.StatusOK, out)
		return
	}
	req.Header.Set("Content-Type", "application/json")
	if p.APIKey != "" {
		req.Header.Set("Authorization", "Bearer "+p.APIKey)
	}
	start := time.Now()
	resp, err := a.proxy.sendToProvider(req, p)
	out.LatencyMs = time.Since(start).Milliseconds()
	if err != nil {
		msg := "无法连接模型来源"
		out.Error = &msg
		httpx.WriteJSON(w, http.StatusOK, out)
		return
	}
	defer resp.Body.Close()
	status := resp.StatusCode
	out.Status = &status
	if status >= 300 {
		msg := fmt.Sprintf("HTTP %d", status)
		out.Error = &msg
		httpx.WriteJSON(w, http.StatusOK, out)
		return
	}
	raw, err := readResponse(resp.Body, 4<<20)
	if err != nil {
		msg := "无法读取来源的嵌入响应"
		out.Error = &msg
		httpx.WriteJSON(w, http.StatusOK, out)
		return
	}
	if _, err := parseEmbedChunkByProtocol(ProviderProtocolDashScope, raw, 1, model.Dimensions); err != nil {
		msg := "来源未返回有效的嵌入响应"
		out.Error = &msg
		httpx.WriteJSON(w, http.StatusOK, out)
		return
	}
	out.Ok = true
	httpx.WriteJSON(w, http.StatusOK, out)
}

// TestModel 使用正常路由次序或指定路由发出最小请求。探测更新相应的健康状态，
// 不计入账号额度与路由用量。
func (a *Admin) TestModel(w http.ResponseWriter, r *http.Request, name string, params api.PostAdminV1ModelsNameTestParams) {
	provider, upstream := httpx.Deref(params.ProviderId, ""), httpx.Deref(params.UpstreamModel, "")
	targeted := params.ProviderId != nil || params.UpstreamModel != nil
	if targeted && (provider == "" || len(provider) > 32 || upstream == "" || utf8.RuneCountInString(upstream) > 128) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "supply provider_id (1–32 characters) and upstream_model (1–128 characters) together")
		return
	}
	snap, ok := a.fresh(w, r)
	if !ok {
		return
	}
	m, found := snap.model(name)
	if !found {
		httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
		return
	}
	if params.ExpectedRouteVersion != nil && *params.ExpectedRouteVersion != m.routeVersion() {
		probeConflict(w, r)
		return
	}
	if httpx.Deref(params.Preview, false) {
		if targeted {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "预览不能指定探测来源")
			return
		}
		a.previewRoutes(w, r, m, params)
		return
	}
	trace := make([]api.AdminProbeAttempt, 0)
	out := api.AdminProbe{Attempts: &trace}
	plan := attemptPlan{model: m, targeted: targeted, trace: &trace}
	if targeted {
		idx := slices.IndexFunc(m.Live, func(route liveRoute) bool {
			return route.ProviderID == provider && route.UpstreamModel == upstream
		})
		if idx == -1 {
			httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "route not found")
			return
		}
		out.ProviderId, out.UpstreamModel = stringPointer(provider), stringPointer(upstream)
		if route := m.Live[idx]; m.Enabled && route.usable() {
			plan.candidates = []liveRoute{route}
		}
	} else {
		plan.candidates = a.router().candidates(m, "", capabilities{})
	}
	fail := func(msg string) {
		out.Error = &msg
		httpx.WriteJSON(w, http.StatusOK, out)
	}
	if len(plan.candidates) == 0 {
		fail("没有可尝试的路由，请检查启用状态、密钥和冷却状态")
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
	defer cancel()
	start := time.Now()
	if m.Kind == KindEmbedding {
		input, _ := json.Marshal([]string{"知新：把学过的内容找回来"})
		fields := map[string]json.RawMessage{"input": input, "purpose": json.RawMessage(`"document"`)}
		res := a.proxy.embed(ctx, &plan, fields, []string{"知新：把学过的内容找回来"})
		out.LatencyMs = time.Since(start).Milliseconds()
		if res.route.Provider != nil {
			out.ProviderId, out.UpstreamModel = &res.route.Provider.ID, &res.route.UpstreamModel
		}
		switch {
		case res.passthrough != nil:
			status := res.passthrough.status
			out.Status = &status
			fail(fmt.Sprintf("HTTP %d", status))
		case res.err != nil:
			fail(probeFailure(trace, "没有发出嵌入请求"))
		default:
			status := http.StatusOK
			out.Status, out.Ok = &status, true
			if res.dimensions > 0 {
				d := res.dimensions
				out.Dimensions = &d
			}
			httpx.WriteJSON(w, http.StatusOK, out)
		}
		return
	}
	fields := map[string]json.RawMessage{
		"input":  json.RawMessage(`[{"type":"message","role":"user","content":"ping"}]`),
		"stream": json.RawMessage(`false`),
	}
	reply, err := a.proxy.dispatch(ctx, &plan, fields, false, defaultOutputTokens, time.Time{})
	defer reply.releaseBody()
	out.LatencyMs = time.Since(start).Milliseconds()
	if err != nil || reply.completion != responseCompleted {
		if reply.route.Provider != nil {
			out.ProviderId, out.UpstreamModel = stringPointer(reply.route.ProviderID), stringPointer(reply.route.UpstreamModel)
		}
		if reply.status != 0 {
			out.Status = &reply.status
		}
		fail(probeFailure(trace, "没有发出聊天请求"))
		return
	}
	out.ProviderId, out.UpstreamModel = stringPointer(reply.route.ProviderID), stringPointer(reply.route.UpstreamModel)
	out.Status = &reply.status
	out.Ok = true
	httpx.WriteJSON(w, http.StatusOK, out)
}

func probeFailure(trace []api.AdminProbeAttempt, empty string) string {
	if len(trace) == 0 {
		return empty
	}
	return httpx.Deref(trace[len(trace)-1].Error, "没有来源返回可用的响应")
}

// stringPointer 取一个字符串的副本，返回的指针与调用处的变量无关。
func stringPointer(s string) *string { return &s }
