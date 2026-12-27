package llmproxy

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"net/netip"
	"net/url"
	"slices"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// Admin 是管理后台的模型来源与路由接口。鉴权由 internal/admin 的中间件完成，
// 这里只做校验、保存与刷新路由快照。key 只进不出：保存时加密，列表只给末四位。
type Admin struct {
	proxy   *Proxy
	catalog Catalog
	box     *config.Box
	maxJSON int64
	now     func() time.Time
}

// NewAdmin 组装管理接口。box 为 nil 时不能保存带 key 的来源。
func NewAdmin(proxy *Proxy, catalog Catalog, box *config.Box, maxJSON int64) *Admin {
	return &Admin{proxy: proxy, catalog: catalog, box: box, maxJSON: maxJSON, now: time.Now}
}

func (a *Admin) router() *Router { return a.proxy.router }

// fresh 先从存储重新读一遍，让列表反映直接改库或其他实例的修改。
func (a *Admin) fresh(w http.ResponseWriter, r *http.Request) (*snapshot, bool) {
	if err := a.router().Reload(r.Context()); err != nil {
		httpx.WriteInternal(w, r, a.proxy.log, err)
		return nil, false
	}
	return a.router().current(), true
}

func (a *Admin) providerView(p *liveProvider) api.AdminProvider {
	health := adminHealthView(a.router().health.view(healthKey{provider: p.ID}, p.healthGroups(nil)...))
	if p.KeyBroken {
		health.State = api.AdminHealthStateKeyError
	}
	v := api.AdminProvider{
		LimitGroup: p.LimitGroup, MaxConcurrent: p.MaxConcurrent, Rpm: p.RPM, Tpm: p.TPM,
		Id: p.ID, Name: p.Name, BaseUrl: p.BaseURL, Protocol: api.ProviderProtocol(p.Protocol),
		Enabled: p.Enabled,
		HasKey:  p.APIKeySealed != "" || p.APIKey != "", Note: p.Note,
		Health: health,
	}
	if p.KeyHint != "" {
		hint := p.KeyHint
		v.KeyHint = &hint
	}
	if !p.UpdatedAt.IsZero() {
		t := p.UpdatedAt
		v.UpdatedAt = &t
	}
	return v
}

func adminHealthView(h healthView) api.AdminHealth {
	state := api.AdminHealthStateOk
	switch h.phase {
	case healthCooling:
		state = api.AdminHealthStateCooling
	case healthProbeReady:
		state = api.AdminHealthStateProbeReady
	case healthProbing:
		state = api.AdminHealthStateProbing
	}
	v := api.AdminHealth{State: state, ConsecutiveFailures: h.failures}
	if h.lastError != "" {
		msg, at := h.lastError, h.lastErrorAt
		v.LastError, v.LastErrorAt = &msg, &at
	}
	if !h.lastSuccessAt.IsZero() {
		at := h.lastSuccessAt
		v.LastSuccessAt = &at
	}
	if h.phase == healthCooling {
		at := h.coolingUntil
		v.CoolingUntil = &at
	}
	return v
}

func (a *Admin) modelView(snap *snapshot, m *liveModel) api.AdminModel {
	v := api.AdminModel{
		ModelVersion: m.ModelVersion,
		RouteVersion: m.routeVersion(),
		Name:         m.Name, Kind: api.ModelKind(m.Kind), Enabled: m.Enabled, Note: m.Note,
		Routes: make([]api.AdminRoute, 0, len(m.Routes)),
	}
	if m.Dimensions > 0 {
		d := m.Dimensions
		v.Dimensions = &d
	}
	if !m.UpdatedAt.IsZero() {
		t := m.UpdatedAt
		v.UpdatedAt = &t
	}
	states := a.router().health.modelViews(m)
	nextLive := 0
	for _, rt := range m.Routes {
		provider := snap.byID[rt.ProviderID]
		var health routeHealthView
		if provider != nil {
			health = states[nextLive]
			nextLive++
		}
		state := api.AdminRouteStateReady
		switch {
		case !m.Enabled || !rt.Enabled:
			state = api.AdminRouteStateDisabled
		case provider == nil:
			state = api.AdminRouteStateProviderMissing
		case !provider.Enabled:
			state = api.AdminRouteStateProviderDisabled
		case provider.KeyBroken:
			state = api.AdminRouteStateKeyError
		case health.phase() == healthCooling:
			state = api.AdminRouteStateCooling
		case health.phase() == healthProbing:
			state = api.AdminRouteStateProbing
		case health.phase() == healthProbeReady:
			state = api.AdminRouteStateProbeReady
		}
		v.Available = v.Available || state == api.AdminRouteStateReady || state == api.AdminRouteStateProbeReady
		v.Routes = append(v.Routes, api.AdminRoute{
			LimitGroup: rt.LimitGroup, MaxConcurrent: rt.MaxConcurrent, Rpm: rt.RPM, Tpm: rt.TPM, ContextWindow: rt.ContextWindow,
			ProviderId: rt.ProviderID, UpstreamModel: rt.UpstreamModel,
			Priority: rt.Priority, Weight: rt.Weight, MaxBatch: rt.MaxBatch, Enabled: rt.Enabled,
			SupportsTools: rt.SupportsTools, SupportsImages: rt.SupportsImages,
			CachedInputPrice: cloneInt64(rt.CachedInputPrice),
			InputPrice:       cloneInt64(rt.InputPrice),
			OutputPrice:      cloneInt64(rt.OutputPrice),
			State:            state, Health: adminHealthView(health.route),
		})
	}
	return v
}

// Catalog 在一次重载后读取同一份路由快照，避免后台分两次读取时混用两版配置。
func (a *Admin) Catalog(w http.ResponseWriter, r *http.Request) {
	if snap, ok := a.fresh(w, r); ok {
		httpx.WriteJSON(w, http.StatusOK, api.AdminCatalog{
			Models: a.modelsView(snap), Providers: a.providersView(snap),
		})
	}
}

func (a *Admin) providersView(snap *snapshot) []api.AdminProvider {
	providers := make([]api.AdminProvider, 0, len(snap.providers))
	for _, p := range snap.providers {
		providers = append(providers, a.providerView(p))
	}
	return providers
}

func (a *Admin) ListProviders(w http.ResponseWriter, r *http.Request) {
	if snap, ok := a.fresh(w, r); ok {
		httpx.WriteJSON(w, http.StatusOK, api.AdminProviderList{Data: a.providersView(snap)})
	}
}

// validBaseURL 要求绝对的 http 或 https 地址，不带用户名、查询串与片段；
// 返回去掉末尾斜杠的形式，请求时直接拼接 /responses 或 /embeddings。
func validBaseURL(raw string) (string, string) {
	raw = strings.TrimSpace(raw)
	u, err := url.Parse(raw)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" ||
		u.User != nil || strings.ContainsAny(raw, "?#\\") || strings.ContainsFunc(raw, unicode.IsSpace) {
		return "", "base_url: want an absolute http or https URL without credentials, query or fragment"
	}
	if u.Port() != "" || strings.HasSuffix(u.Host, ":") {
		if port, err := strconv.ParseUint(u.Port(), 10, 16); err != nil || port == 0 {
			return "", "base_url: port must be between 1 and 65535"
		}
	}
	base := strings.TrimRight(u.String(), "/")
	if utf8.RuneCountInString(raw) > 512 || len(base) > 512 {
		return "", "base_url: at most 512 characters"
	}
	// 只拦截常见的完整接口路径，允许自定义网关使用其他前缀。
	path := strings.TrimRight(u.Path, "/")
	for _, endpoint := range []string{"/v1/models", "/v1/responses", "/v1/embeddings", "/v1/chat/completions", dashScopeEmbeddingPath} {
		if strings.HasSuffix(path, endpoint) {
			return "", "base_url: enter the base URL without the endpoint path"
		}
	}
	return base, ""
}

// CreateProvider 新建一个来源。编号已经存在时返回 409，不覆盖原来源：重复填写
// 编号时地址与 key 一起被换掉，是一个不容易发现的事故，修改已有来源请用
// PutProvider。
func (a *Admin) CreateProvider(w http.ResponseWriter, r *http.Request) {
	var in api.AdminProviderInput
	if !httpx.DecodeJSON(w, r, a.maxJSON, &in) {
		return
	}
	id := strings.TrimSpace(httpx.Deref(in.Id, ""))
	if !ValidProviderID(id) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "id: lowercase letters, digits, - and _, at most 32")
		return
	}
	if _, err := a.catalog.Provider(r.Context(), id); err == nil {
		httpx.WriteProblem(w, r, http.StatusConflict, httpx.CodeConflict, "provider already exists; edit it instead")
		return
	} else if !errors.Is(err, ErrNotFound) {
		httpx.WriteInternal(w, r, a.proxy.log, err)
		return
	}
	a.saveProvider(w, r, id, in, ProviderRecord{}, true)
}

func catalogConflict(w http.ResponseWriter, r *http.Request) {
	httpx.WriteProblem(w, r, http.StatusConflict, httpx.CodeConflict, "配置已变化或删除，此次操作未生效。请刷新目录后核对。")
}

// PutProvider 修改一个已有的来源，编号不存在时返回 404。新建来源请用
// CreateProvider。
func (a *Admin) PutProvider(w http.ResponseWriter, r *http.Request, id string, expected *time.Time) {
	if !ValidProviderID(id) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "id: lowercase letters, digits, - and _, at most 32")
		return
	}
	var in api.AdminProviderInput
	if !httpx.DecodeJSON(w, r, a.maxJSON, &in) {
		return
	}
	if in.Id != nil && strings.TrimSpace(*in.Id) != id {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "id must match the path")
		return
	}
	rec, err := a.catalog.Provider(r.Context(), id)
	if errors.Is(err, ErrNotFound) {
		if expected != nil {
			catalogConflict(w, r)
		} else {
			httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
		}
		return
	}
	if err != nil {
		httpx.WriteInternal(w, r, a.proxy.log, err)
		return
	}
	if expected != nil && !expected.Equal(rec.UpdatedAt) {
		catalogConflict(w, r)
		return
	}
	a.saveProvider(w, r, id, in, rec, false)
}

func (a *Admin) saveProvider(w http.ResponseWriter, r *http.Request, id string, in api.AdminProviderInput, rec ProviderRecord, created bool) {
	base, detail := validBaseURL(in.BaseUrl)
	if detail != "" {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, detail)
		return
	}
	if a.proxy.cfg.RestrictProviders {
		u, _ := url.Parse(base)
		addr, ipErr := netip.ParseAddr(u.Hostname())
		if u.Scheme != "https" || (ipErr == nil && !publicProviderIP(addr)) {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, errProviderAddress.Error())
			return
		}
	}
	if rec.APIKeySealed != "" && in.ApiKey == nil && rec.BaseURL != base {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "base_url changed: enter api_key again")
		return
	}
	rec.ID = id
	rec.BaseURL = base
	protocol := rec.Protocol
	if created {
		protocol = ProviderProtocolOpenAI
	}
	if in.Protocol != nil {
		protocol = ProviderProtocol(strings.TrimSpace(string(*in.Protocol)))
	}
	if !validProviderProtocol(protocol) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "protocol: openai or dashscope")
		return
	}
	if !created && protocol != rec.Protocol {
		models, err := a.catalog.Models(r.Context())
		if err != nil {
			httpx.WriteInternal(w, r, a.proxy.log, err)
			return
		}
		if names := ModelsUsingProvider(models, id); len(names) > 0 {
			httpx.WriteProblemExtra(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest,
				"protocol cannot be changed while routes use this provider",
				map[string]any{"models": names})
			return
		}
	}
	rec.Protocol = protocol
	rec.Limits = Limits{
		LimitGroup:    strings.TrimSpace(httpx.Deref(in.LimitGroup, rec.LimitGroup)),
		MaxConcurrent: httpx.Deref(in.MaxConcurrent, rec.MaxConcurrent),
		RPM:           httpx.Deref(in.Rpm, rec.RPM), TPM: httpx.Deref(in.Tpm, rec.TPM),
	}
	if !rec.Limits.valid() {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "来源的共享限额组、并发、RPM 或 TPM 无效")
		return
	}
	rec.Name = strings.TrimSpace(httpx.Deref(in.Name, ""))
	if rec.Name == "" {
		rec.Name = id
	}
	rec.Note = strings.TrimSpace(httpx.Deref(in.Note, ""))
	if utf8.RuneCountInString(rec.Name) > 64 || utf8.RuneCountInString(rec.Note) > 200 {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "name or note is too long")
		return
	}
	rec.Enabled = httpx.Deref(in.Enabled, true)
	if in.ApiKey != nil {
		key := strings.TrimSpace(*in.ApiKey)
		if utf8.RuneCountInString(key) > 512 {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "api_key: at most 512 characters")
			return
		}
		if (key == "" && *in.ApiKey != "") || strings.ContainsFunc(key, unicode.IsSpace) || strings.ContainsFunc(key, unicode.IsControl) {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "api_key must not contain whitespace or control characters")
			return
		}
		if key != "" && a.box == nil {
			httpx.WriteProblem(w, r, http.StatusServiceUnavailable, httpx.CodeUnavailable, "ZHIXIN_SECRET_KEY is not set; keys cannot be stored")
			return
		}
		rec.APIKeySealed, rec.KeyHint = "", ""
		if key != "" {
			sealed, err := a.box.Seal(key, KeyAAD(id, base))
			if err != nil {
				httpx.WriteInternal(w, r, a.proxy.log, err)
				return
			}
			rec.APIKeySealed, rec.KeyHint = sealed, keyHint(key)
		}
	}
	var previous *time.Time
	if !created {
		at := rec.UpdatedAt
		previous = &at
	}
	rec.UpdatedAt = a.now().UTC()
	if err := a.catalog.PutProvider(r.Context(), rec, previous); err != nil {
		if errors.Is(err, ErrCatalogConflict) {
			catalogConflict(w, r)
			return
		}
		httpx.WriteInternal(w, r, a.proxy.log, err)
		return
	}
	action := "llm.provider.update"
	if created {
		action = "llm.provider.create"
	}
	a.proxy.log.Info("admin audit",
		slog.String("action", action),
		slog.String("request_id", httpx.RequestIDFrom(r.Context())),
		slog.String("provider_id", rec.ID),
		slog.String("protocol", string(rec.Protocol)),
		slog.Bool("enabled", rec.Enabled),
		slog.Bool("key_updated", in.ApiKey != nil))
	snap, ok := a.fresh(w, r)
	if !ok {
		return
	}
	saved, found := snap.byID[id]
	if !found {
		httpx.WriteInternal(w, r, a.proxy.log, errors.New("saved provider missing from the reloaded routes"))
		return
	}
	status := http.StatusOK
	if created {
		status = http.StatusCreated
	}
	httpx.WriteJSON(w, status, a.providerView(saved))
}

func (a *Admin) DeleteProvider(w http.ResponseWriter, r *http.Request, id string, expected *time.Time) {
	err := a.catalog.DeleteProvider(r.Context(), id, expected)
	switch {
	case errors.Is(err, ErrCatalogConflict):
		catalogConflict(w, r)
		return
	case errors.Is(err, ErrNotFound):
		httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
		return
	case errors.Is(err, ErrProviderInUse):
		models, lerr := a.catalog.Models(r.Context())
		if lerr != nil {
			httpx.WriteInternal(w, r, a.proxy.log, lerr)
			return
		}
		httpx.WriteProblemExtra(w, r, http.StatusConflict, httpx.CodeConflict,
			"remove the routes that use this provider first", map[string]any{"models": ModelsUsingProvider(models, id)})
		return
	case err != nil:
		httpx.WriteInternal(w, r, a.proxy.log, err)
		return
	}
	a.proxy.log.Info("admin audit",
		slog.String("action", "llm.provider.delete"),
		slog.String("request_id", httpx.RequestIDFrom(r.Context())),
		slog.String("provider_id", id))
	if _, ok := a.fresh(w, r); !ok {
		return
	}
	w.WriteHeader(http.StatusNoContent)
}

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

func (a *Admin) modelsView(snap *snapshot) []api.AdminModel {
	models := make([]api.AdminModel, 0, len(snap.models))
	for _, m := range snap.models {
		models = append(models, a.modelView(snap, m))
	}
	return models
}

func (a *Admin) ListModels(w http.ResponseWriter, r *http.Request) {
	if snap, ok := a.fresh(w, r); ok {
		httpx.WriteJSON(w, http.StatusOK, api.AdminModelList{Data: a.modelsView(snap)})
	}
}

// CreateModel 新建一个对外模型。名称已经存在时返回 409，不覆盖原模型的路由：
// 在新增表单里误填一个已有名称会整体替换它的配置，修改已有模型请用 PutModel。
func (a *Admin) CreateModel(w http.ResponseWriter, r *http.Request) {
	var in api.AdminModelInput
	if !httpx.DecodeJSON(w, r, a.maxJSON, &in) {
		return
	}
	name := strings.TrimSpace(httpx.Deref(in.Name, ""))
	if !ValidModelName(name) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "name: letters, digits, . _ : -, at most 64, no slash")
		return
	}
	snap, ok := a.fresh(w, r)
	if !ok {
		return
	}
	if _, exists := snap.model(name); exists {
		httpx.WriteProblem(w, r, http.StatusConflict, httpx.CodeConflict, "model already exists; edit it instead")
		return
	}
	a.saveModel(w, r, name, snap, in, true)
}

// PutModel 修改一个已有的对外模型，名称不存在时返回 404。新建模型请用
// CreateModel。
func (a *Admin) PutModel(w http.ResponseWriter, r *http.Request, name string, expected *time.Time) {
	if !ValidModelName(name) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "name: letters, digits, . _ : -, at most 64, no slash")
		return
	}
	var in api.AdminModelInput
	if !httpx.DecodeJSON(w, r, a.maxJSON, &in) {
		return
	}
	if in.Name != nil && strings.TrimSpace(*in.Name) != name {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "name must match the path")
		return
	}
	snap, ok := a.fresh(w, r)
	if !ok {
		return
	}
	prev, exists := snap.model(name)
	if expected != nil && (!exists || !expected.Equal(prev.UpdatedAt)) {
		catalogConflict(w, r)
		return
	}
	if !exists {
		httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
		return
	}
	a.saveModel(w, r, name, snap, in, false)
}

func (a *Admin) saveModel(w http.ResponseWriter, r *http.Request, name string, snap *snapshot, in api.AdminModelInput, created bool) {
	rec, detail := modelRecord(name, in, a.now().UTC())
	if detail != "" {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, detail)
		return
	}
	if detail := checkModelProviderProtocols(snap, rec); detail != "" {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, detail)
		return
	}
	for i, rt := range rec.Routes {
		version := strings.TrimSpace(httpx.Deref(in.Routes[i].VerifiedVersion, rt.UpstreamModel))
		if version != rec.ModelVersion {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "来源别名须逐条核对为同一模型版本，verified_version 必须与 model_version 一致")
			return
		}
	}
	var previous *time.Time
	if prev, ok := snap.model(name); ok {
		previous = &prev.UpdatedAt
		if prev.Kind == KindEmbedding &&
			(rec.Kind != prev.Kind || prev.Dimensions != rec.Dimensions || prev.ModelVersion != "" && prev.ModelVersion != rec.ModelVersion) {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "切换向量空间或维度须新建对外模型并重建索引")
			return
		}
	}
	if err := a.catalog.PutModel(r.Context(), rec, previous); err != nil {
		if errors.Is(err, ErrCatalogConflict) {
			catalogConflict(w, r)
			return
		}
		if errors.Is(err, ErrUnknownProvider) {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "routes: provider_id does not exist")
			return
		}
		httpx.WriteInternal(w, r, a.proxy.log, err)
		return
	}
	action := "llm.model.update"
	if created {
		action = "llm.model.create"
	}
	a.proxy.log.Info("admin audit",
		slog.String("action", action),
		slog.String("request_id", httpx.RequestIDFrom(r.Context())),
		slog.String("model", rec.Name),
		slog.String("kind", string(rec.Kind)),
		slog.Bool("enabled", rec.Enabled),
		slog.Int("routes", len(rec.Routes)))
	snap, ok := a.fresh(w, r)
	if !ok {
		return
	}
	saved, found := snap.model(name)
	if !found {
		httpx.WriteInternal(w, r, a.proxy.log, errors.New("saved model missing from the reloaded routes"))
		return
	}
	status := http.StatusOK
	if created {
		status = http.StatusCreated
	}
	httpx.WriteJSON(w, status, a.modelView(snap, saved))
}

// checkModelProviderProtocols 核对模型的路由与来源协议是否相容。百炼原生协议只
// 用于嵌入模型；同一个嵌入模型的全部路由必须使用同一种协议，否则查询与文档
// 角色在备用路由上的处理不同，向量空间也会不一致。
func checkModelProviderProtocols(snap *snapshot, rec ModelRecord) string {
	var protocol ProviderProtocol
	for _, rt := range rec.Routes {
		p, ok := snap.byID[rt.ProviderID]
		if !ok {
			return "routes: provider_id does not exist"
		}
		got := p.Protocol
		if rec.Kind != KindEmbedding && got != ProviderProtocolOpenAI {
			return "routes: dashscope protocol only applies to embedding models"
		}
		if rec.Kind != KindEmbedding {
			continue
		}
		if protocol == "" {
			protocol = got
		} else if protocol != got {
			return "routes: embedding routes must use the same provider protocol"
		}
	}
	return ""
}

// modelRecord 校验请求体并组装保存用的模型记录；第二个返回值是错误说明，为空
// 表示通过。
func modelRecord(name string, in api.AdminModelInput, now time.Time) (ModelRecord, string) {
	rec := ModelRecord{
		Name: name, Kind: Kind(in.Kind), Enabled: httpx.Deref(in.Enabled, true),
		Note: strings.TrimSpace(httpx.Deref(in.Note, "")), UpdatedAt: now,
	}
	switch rec.Kind {
	case KindChat:
		if in.Dimensions != nil {
			return rec, "dimensions only applies to embedding models"
		}
	case KindEmbedding:
		if in.Dimensions != nil {
			if *in.Dimensions < 1 || *in.Dimensions > 8192 {
				return rec, "dimensions: 1 to 8192"
			}
			rec.Dimensions = *in.Dimensions
		}
	default:
		return rec, "kind: chat or embedding"
	}
	if utf8.RuneCountInString(rec.Note) > 200 {
		return rec, "note is too long"
	}
	if len(in.Routes) == 0 || len(in.Routes) > 16 {
		return rec, "routes: 1 to 16"
	}
	const maxRoutePriceMicroYuan int64 = 1_000_000_000
	rec.ModelVersion = strings.TrimSpace(httpx.Deref(in.ModelVersion, in.Routes[0].UpstreamModel))
	if strings.ContainsFunc(rec.ModelVersion, unicode.IsControl) || in.ModelVersion != nil && (rec.ModelVersion == "" || utf8.RuneCountInString(rec.ModelVersion) > 128) {
		return rec, "model_version: 1 to 128 characters"
	}
	groups := map[int]Route{}
	seen := map[[2]string]bool{}
	for _, ri := range in.Routes {
		rt := Route{
			Limits:           Limits{LimitGroup: strings.TrimSpace(httpx.Deref(ri.LimitGroup, "")), MaxConcurrent: httpx.Deref(ri.MaxConcurrent, 0), RPM: httpx.Deref(ri.Rpm, 0), TPM: httpx.Deref(ri.Tpm, 0)},
			ContextWindow:    httpx.Deref(ri.ContextWindow, 0),
			ProviderID:       strings.TrimSpace(ri.ProviderId),
			UpstreamModel:    strings.TrimSpace(ri.UpstreamModel),
			Priority:         httpx.Deref(ri.Priority, 0),
			Weight:           httpx.Deref(ri.Weight, 1),
			MaxBatch:         httpx.Deref(ri.MaxBatch, 0),
			Enabled:          httpx.Deref(ri.Enabled, true),
			SupportsTools:    httpx.Deref(ri.SupportsTools, false),
			SupportsImages:   httpx.Deref(ri.SupportsImages, false),
			CachedInputPrice: cloneInt64(ri.CachedInputPrice),
			InputPrice:       cloneInt64(ri.InputPrice),
			OutputPrice:      cloneInt64(ri.OutputPrice),
		}
		switch {
		case !rt.Limits.valid() || rt.ContextWindow < 0 || rt.ContextWindow > 100_000_000:
			return rec, "路由的共享限额组、并发、RPM、TPM 或上下文上限无效"
		case rt.UpstreamModel == "" || utf8.RuneCountInString(rt.UpstreamModel) > 128:
			return rec, "routes: upstream_model is required, at most 128 characters"
		case rt.Priority < 0 || rt.Priority > 100:
			return rec, "routes: priority 0 to 100"
		case rt.Weight < 1 || rt.Weight > 1000:
			return rec, "routes: weight 1 to 1000"
		case rt.MaxBatch < 0 || rt.MaxBatch > 2048:
			return rec, "routes: max_batch 0 to 2048"
		case rt.InputPrice != nil && (*rt.InputPrice < 0 || *rt.InputPrice > maxRoutePriceMicroYuan):
			return rec, "routes: input_price 0 to 1000000000"
		case rec.Kind == KindEmbedding && (rt.CachedInputPrice != nil || rt.OutputPrice != nil):
			return rec, "routes: cached_input_price and output_price only apply to chat models"
		case rt.CachedInputPrice != nil && (*rt.CachedInputPrice < 0 || *rt.CachedInputPrice > maxRoutePriceMicroYuan):
			return rec, "routes: cached_input_price 0 to 1000000000"
		case rt.OutputPrice != nil && (*rt.OutputPrice < 0 || *rt.OutputPrice > maxRoutePriceMicroYuan):
			return rec, "routes: output_price 0 to 1000000000"
		case rec.Kind == KindChat && (rt.InputPrice != nil || rt.CachedInputPrice != nil || rt.OutputPrice != nil) &&
			(rt.InputPrice == nil || rt.CachedInputPrice == nil || rt.OutputPrice == nil):
			return rec, "routes: provide input_price, cached_input_price and output_price together"
		case rec.Enabled && rt.Enabled && !hasPrices(rec.Kind, rt):
			if rec.Kind == KindChat {
				return rec, "routes: input_price, cached_input_price and output_price are required for enabled chat routes"
			}
			return rec, "routes: input_price is required for enabled embedding routes"
		case seen[[2]string{rt.ProviderID, rt.UpstreamModel}]:
			return rec, "routes: duplicate provider_id and upstream_model"
		}
		seen[[2]string{rt.ProviderID, rt.UpstreamModel}] = true
		if peer, ok := groups[rt.Priority]; ok && !rt.SameProcurementPrice(peer) {
			return rec, "同一优先级的路由采购报价必须相同"
		}
		groups[rt.Priority] = rt
		rec.Routes = append(rec.Routes, rt)
	}
	return rec, ""
}

func (a *Admin) DeleteModel(w http.ResponseWriter, r *http.Request, name string, expected *time.Time) {
	models, err := a.catalog.Models(r.Context())
	if err != nil {
		httpx.WriteInternal(w, r, a.proxy.log, err)
		return
	}
	found := false
	for _, m := range models {
		if m.Name == name {
			found = true
			break
		}
	}
	if !found {
		if expected != nil {
			catalogConflict(w, r)
		} else {
			httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
		}
		return
	}
	if err := a.catalog.DeleteModel(r.Context(), name, expected); err != nil {
		if errors.Is(err, ErrCatalogConflict) {
			catalogConflict(w, r)
			return
		}
		if errors.Is(err, ErrNotFound) {
			// 另一个管理请求已经先删掉了：回 404 让调用方知道模型不在。
			httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
			return
		}
		httpx.WriteInternal(w, r, a.proxy.log, err)
		return
	}
	a.proxy.log.Info("admin audit",
		slog.String("action", "llm.model.delete"),
		slog.String("request_id", httpx.RequestIDFrom(r.Context())),
		slog.String("model", name))
	if _, ok := a.fresh(w, r); !ok {
		return
	}
	w.WriteHeader(http.StatusNoContent)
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
