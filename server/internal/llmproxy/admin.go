package llmproxy

import (
	"context"
	"log/slog"
	"net/http"
	"time"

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

func catalogConflict(w http.ResponseWriter, r *http.Request) {
	httpx.WriteProblem(w, r, http.StatusConflict, httpx.CodeConflict, "配置已变化或删除，此次操作未生效。请刷新目录后核对。")
}

// 写入已提交。即使管理员此时关闭页面，也要尝试使当前实例使用新目录。
// 日志只记录调用方列出的非敏感字段，不记录请求正文、密钥或地址。
func (a *Admin) publishCatalog(w http.ResponseWriter, r *http.Request, action string, fields ...slog.Attr) (*snapshot, bool) {
	fields = append(fields, slog.String("action", action), slog.String("request_id", httpx.RequestIDFrom(r.Context())))
	a.proxy.log.LogAttrs(r.Context(), slog.LevelInfo, "admin audit", fields...)
	ctx, cancel := context.WithTimeout(context.WithoutCancel(r.Context()), 5*time.Second)
	defer cancel()
	if err := a.router().Reload(ctx); err != nil {
		a.unconfirmedCatalog(w, r, err)
		return nil, false
	}
	return a.router().current(), true
}

func (a *Admin) unconfirmedCatalog(w http.ResponseWriter, r *http.Request, err error) {
	a.proxy.log.Error("cannot confirm catalog after write", "request_id", httpx.RequestIDFrom(r.Context()), "error", err)
	httpx.WriteProblemExtra(w, r, http.StatusInternalServerError, httpx.CodeInternal,
		"变更已写入数据库，暂时无法确认当前路由。请重新读取目录核对，无需重复提交。",
		map[string]any{"catalog_committed": true})
}
