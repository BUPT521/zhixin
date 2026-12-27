package llmproxy

import (
	"net/http"
	"sort"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

type routeDecision struct {
	reason string
	load   capacityUse
	first  time.Duration
}

// 预览与实际调度使用相同候选与筛选逻辑。这里不占容量或试探名额，
// 防止管理员预览影响正常流量。实际发出前由 beginAttempt 在锁内复核。
func (p *attemptPlan) prepareRoutes(r *Router, estimate Usage, wait time.Duration, trace map[healthKey]routeDecision) {
	var keys []healthKey
	for _, rt := range p.candidates {
		for _, s := range rt.capacityScopes(p.model) {
			keys = append(keys, s.key)
		}
	}
	load := r.health.currentCapacity(keys)
	var ready, slow []liveRoute
	reason := ""
	for _, rt := range p.candidates {
		d := routeDecision{first: r.recentFirst(p.model, rt)}
		use := p.demand(rt, estimate)
		for _, s := range rt.capacityScopes(p.model) {
			u := load[s.key]
			d.load.concurrent = max(d.load.concurrent, u.concurrent)
			d.load.requests = max(d.load.requests, u.requests)
			d.load.tokens = max(d.load.tokens, u.tokens)
			if !use.fits(u, s.limit) {
				d.reason = "capacity"
			}
		}
		switch {
		case rt.ContextWindow > 0 && p.contextTokens > int64(rt.ContextWindow):
			d.reason = "context"
		case d.reason == "capacity":
			if !p.capacityBusy || rt.Priority < p.deferredPriority {
				p.deferredPriority = rt.Priority
			}
			p.capacityBusy = true
		case p.background && p.capacityBusy && rt.Priority > p.deferredPriority:
			d.reason = "deferred"
		case !p.targeted && wait > 0 && d.first >= wait:
			d.reason = "latency"
			slow = append(slow, rt)
		default:
			if len(ready) == 0 && reason != "" {
				rt.SelectionReason = reason
			}
			ready = append(ready, rt)
		}
		if len(ready) == 0 && reason == "" && d.reason != "" {
			reason = d.reason
		}
		if trace != nil {
			trace[routeHealthKey(p.model, rt)] = d
		}
	}
	// 历史时延只是估算。所有来源都偏慢时仍选最快的一条，避免误拒请求。
	if len(ready) == 0 && len(slow) > 0 {
		sort.SliceStable(slow, func(i, j int) bool { return r.recentFirst(p.model, slow[i]) < r.recentFirst(p.model, slow[j]) })
		slow[0].SelectionReason = "latency"
		ready = slow[:1]
	}
	p.candidates = ready
}

// 候选筛选已读取共享记录。预览直接解释同一份状态，不再次发起数据库查询。
func (h *healthBook) exclusionReason(m *liveModel, rt liveRoute) string {
	h.mu.Lock()
	defer h.mu.Unlock()
	now := h.now()
	for i, key := range healthKeys(m, rt) {
		phase := h.m[key].phase(now)
		if phase.eligible() {
			continue
		}
		var scope string
		switch {
		case i == 0:
			scope = "来源"
		case i == 1:
			scope = "路由"
		case key.provider == rt.Provider.credentialScope:
			scope = "共享凭据"
		case key.provider == "#provider/"+rt.Provider.LimitGroup:
			scope = "来源限额组“" + rt.Provider.LimitGroup + "”"
		default:
			scope = "路由限额组“" + rt.LimitGroup + "”"
		}
		if phase == healthProbing {
			return scope + "已有恢复试探"
		}
		return scope + "冷却中"
	}
	return "候选状态已变化，请刷新预览"
}

func (a *Admin) previewRoutes(w http.ResponseWriter, r *http.Request, m *liveModel, params api.PostAdminV1ModelsNameTestParams) {
	session := httpx.Deref(params.Session, "preview")
	tokens, ms := httpx.Deref(params.Tokens, 1), httpx.Deref(params.WaitMs, 30000)
	if tokens < 1 || tokens > 100_000_000 || ms < 1 || ms > 1_800_000 || len(session) > 64 {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "预览参数无效")
		return
	}
	need := capabilities{tools: httpx.Deref(params.Tools, false), images: httpx.Deref(params.Images, false)}
	router := a.router()
	plan := attemptPlan{model: m, session: session, candidates: router.candidates(m, session, need), contextTokens: int64(tokens)}
	decisions := map[healthKey]routeDecision{}
	plan.prepareRoutes(router, Usage{Input: int64(tokens)}, time.Duration(ms)*time.Millisecond, decisions)
	out := make([]api.AdminRoutePreview, 0, len(m.Live))
	for _, rt := range m.Live {
		d := decisions[routeHealthKey(m, rt)]
		row := api.AdminRoutePreview{ProviderId: rt.ProviderID, UpstreamModel: rt.UpstreamModel, Priority: rt.Priority, InFlight: d.load.concurrent, Requests: d.load.requests, Tokens: d.load.tokens, FirstOutputMs: d.first.Milliseconds()}
		switch {
		case !m.Enabled || !rt.Enabled:
			row.Reason = "模型或路由已停用"
		case !rt.usable():
			row.Reason = "来源停用或凭据不可用"
		case need.tools && !rt.SupportsTools:
			row.Reason = "不支持工具调用"
		case need.images && !rt.SupportsImages:
			row.Reason = "不支持图片输入"
		case d.reason == "capacity":
			row.Reason = "并发、RPM 或 TPM 限额不足"
		case d.reason == "context":
			row.Reason = "上下文超限"
		case d.reason == "latency":
			row.Reason = "近期首字等待超出本轮时限"
		}
		for i, candidate := range plan.candidates {
			if candidate.ProviderID != rt.ProviderID || candidate.UpstreamModel != rt.UpstreamModel {
				continue
			}
			row.Rank = i + 1
			switch {
			case i == 0:
				row.Reason = "首选来源"
			case candidate.Priority == plan.candidates[i-1].Priority:
				row.Reason = "同组前序来源不可用时接手"
			default:
				row.Reason = "前组不可用、拥堵或等待超时时接手"
			}
			if candidate.ramp < 1 {
				row.Reason += "（逐步恢复流量）"
			}
			break
		}
		if row.Reason == "" {
			row.Reason = router.health.exclusionReason(m, rt)
		}
		out = append(out, row)
	}
	sort.SliceStable(out, func(i, j int) bool {
		if out[i].Rank == 0 || out[j].Rank == 0 {
			return out[i].Rank > out[j].Rank
		}
		return out[i].Rank < out[j].Rank
	})
	httpx.WriteJSON(w, http.StatusOK, api.AdminProbe{Ok: len(plan.candidates) > 0, Preview: &out, ModelVersion: &m.ModelVersion})
}
