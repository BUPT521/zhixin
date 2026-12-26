package llmproxy

import (
	"log/slog"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
)

func policyFixture() (*Router, *liveModel, *time.Time) {
	now := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	r := NewRouter(nil, nil, slog.Default())
	r.now = func() time.Time { return now }
	r.health = newHealthBookWithoutJitter(r.now)
	r.shuffle = func([]liveRoute) {}
	s := r.build([]ProviderRecord{
		{ID: "a", Enabled: true, Limits: Limits{LimitGroup: "pool", MaxConcurrent: 4}},
		{ID: "b", Enabled: true, Limits: Limits{LimitGroup: "pool", MaxConcurrent: 2}},
		{ID: "c", Enabled: true},
	}, []ModelRecord{{Name: "chat", Kind: KindChat, ModelVersion: "v1", Enabled: true, Routes: []Route{
		{ProviderID: "a", UpstreamModel: "v1", Enabled: true, ContextWindow: 100, Limits: Limits{MaxConcurrent: 1, RPM: 2, TPM: 100}},
		{ProviderID: "b", UpstreamModel: "alias", Enabled: true, SupportsTools: true},
		{ProviderID: "c", UpstreamModel: "v1", Enabled: true, Priority: 1, SupportsImages: true, SupportsTools: true},
	}}})
	r.snap.Store(s)
	return r, s.byName["chat"], &now
}

func TestRouteGroupCapacity(t *testing.T) {
	r, m, now := policyFixture()
	use := capacityUse{1, 1, 70}
	hold := func(rt liveRoute, want bool) capacityLease {
		t.Helper()
		l, ok := r.health.reserveCapacity(m, rt, use)
		if ok != want {
			t.Fatalf("来源 %s 容量许可 = %v", rt.ProviderID, ok)
		}
		return l
	}
	a, b := m.Live[0], m.Live[1]
	first := hold(a, true)
	hold(a, false)
	second := hold(b, true)
	hold(b, false)
	if !first.change(r.health, true, false, 18) {
		t.Fatal("按实结算失败")
	}
	next := hold(a, true)
	if !next.change(r.health, true, true, 0) {
		t.Fatal("未发送的请求没有释放预留")
	}
	next = hold(a, true)
	next.change(r.health, true, false, 2)
	hold(a, false) // 达到 RPM
	second.change(r.health, true, true, 0)
	*now = now.Add(time.Minute)
	next = hold(a, true)
	next.change(r.health, true, false, 40)
	hold(a, false) // 达到 TPM
	*now = now.Add(time.Minute)
	hold(a, true)
	*now = now.Add(r.health.probeTTL + time.Second)
	hold(a, true)
}

func TestRouteSharedCapacityAcrossInstances(t *testing.T) {
	store := OpenTestStore(t)
	_, m, _ := policyFixture()
	first := NewRouter(store.TestBackend, nil, slog.Default()).health
	second := NewRouter(store.TestBackend, nil, slog.Default()).health
	one := capacityUse{1, 1, 10}
	a, ok := first.reserveCapacity(m, m.Live[0], one)
	if !ok {
		t.Fatal("首次占用失败")
	}
	if _, ok := second.reserveCapacity(m, m.Live[0], one); ok {
		t.Fatal("两个实例放行同一并发名额")
	}
	if _, ok := second.reserveCapacity(m, m.Live[1], one); !ok {
		t.Fatal("同账户独立路由的剩余容量不可用")
	}
	if _, ok := first.reserveCapacity(m, m.Live[1], one); ok {
		t.Fatal("跨实例共享账户超发")
	}
	if !a.change(first, true, true, 0) {
		t.Fatal("撤销失败")
	}
	if _, ok := second.reserveCapacity(m, m.Live[0], one); !ok {
		t.Fatal("撤销后另一实例没有恢复容量")
	}
}

func TestRouteProactiveSelection(t *testing.T) {
	r, m, now := policyFixture()
	planFor := func(bg bool, n int64) attemptPlan {
		plan := attemptPlan{model: m, candidates: r.candidates(m, "", capabilities{}), background: bg, contextTokens: n}
		plan.prepareRoutes(r, Usage{Input: 3}, time.Second, nil)
		return plan
	}
	check := func(p attemptPlan, id, reason string) {
		t.Helper()
		if len(p.candidates) == 0 || p.candidates[0].ProviderID != id || p.candidates[0].SelectionReason != reason {
			t.Fatalf("期望 %s/%s，得到 %+v", id, reason, p.candidates)
		}
	}
	check(planFor(false, 101), "b", "context")
	a, _ := r.health.reserveCapacity(m, m.Live[0], capacityUse{1, 1, 3})
	check(planFor(false, 20), "b", "capacity")
	b, _ := r.health.reserveCapacity(m, m.Live[1], capacityUse{1, 1, 3})
	check(planFor(false, 20), "c", "capacity")
	if p := planFor(true, 20); !p.capacityBusy || len(p.candidates) != 0 {
		t.Fatal("后台请求应在主组繁忙时等待")
	}
	a.change(r.health, true, true, 0)
	b.change(r.health, true, true, 0)
	for range 2 {
		r.observeFirst(m, m.Live[0], 2*time.Second)
	}
	check(planFor(false, 20), "a", "primary")
	r.observeFirst(m, m.Live[0], 2*time.Second)
	check(planFor(false, 20), "b", "latency")
	*now = now.Add(6 * time.Minute)
	check(planFor(false, 20), "a", "primary")
	both := r.candidates(m, "", capabilities{images: true, tools: true})
	if len(both) != 1 || both[0].ProviderID != "c" {
		t.Fatal("不能丢弃必要能力")
	}
}

func TestRouteSharedCooldownAndRecovery(t *testing.T) {
	for _, status := range []int{401, 402, 429} {
		r, m, now := policyFixture()
		if status == 401 {
			m.Live[0].Provider.credentialScope = "#credential/shared"
			m.Live[1].Provider.credentialScope = "#credential/shared"
		}
		p := Proxy{router: r}
		plan := attemptPlan{model: m}
		a, ok, err := p.beginAttempt(t.Context(), &plan, m.Live[0], Usage{})
		if err != nil || !ok {
			t.Fatal("无法启动尝试", err)
		}
		p.finishAttempt(&plan, a, attemptResult{}, status, httpFailure(status, "9"))
		admin := NewAdmin(&p, nil, nil, 0)
		if admin.providerView(m.Live[1].Provider).Health.State != api.AdminHealthStateCooling {
			t.Fatalf("HTTP %d 未在共用来源显示冷却", status)
		}
		if got := r.candidates(m, "", capabilities{}); len(got) != 1 || got[0].ProviderID != "c" {
			t.Fatalf("HTTP %d 应仅隔离两个共享来源，实际得到 %+v", status, got)
		}
		*now = now.Add(31 * time.Second)
		rec := httptest.NewRecorder()
		admin.previewRoutes(rec, httptest.NewRequest(http.MethodPost, "/", nil), m, api.PostAdminV1ModelsNameTestParams{})
		out := adminResponse[api.AdminProbe](t, rec, http.StatusOK)
		if !out.Ok || out.Preview == nil || len(*out.Preview) != 3 {
			t.Fatalf("HTTP %d 未返回全部候选", status)
		}
		probe, ok := r.health.acquire(m, m.Live[1], false)
		if !ok || !probe.probing() {
			t.Fatalf("HTTP %d 共享恢复试探没有放行", status)
		}
		if _, ok := r.health.acquire(m, m.Live[0], false); ok {
			t.Fatalf("HTTP %d 并行试探未拦截", status)
		}
		r.health.complete(probe, true, healthOutcome{})
		if v := r.health.modelViews(m)[0]; v.phase() != healthReady {
			t.Fatalf("HTTP %d 不应因同一个故障再触发单独试探", status)
		}
		for i, share := range []float64{0.25, 0.5, 1} {
			*now = now.Add([]time.Duration{0, 15 * time.Second, 30 * time.Second}[i])
			got := r.candidates(m, "", capabilities{})
			if len(got) != 3 || got[1].ramp != share {
				t.Fatalf("HTTP %d 恢复权重期望 %.2f，实际 %+v", status, share, got)
			}
		}
	}
}

func TestRouteLimitGroupOverridesProviderScope(t *testing.T) {
	r, m, _ := policyFixture()
	m.Live[0].LimitGroup = "chat"
	m.Live[2].LimitGroup = "chat"
	p := Proxy{router: r}
	plan := attemptPlan{model: m}
	a, ok, err := p.beginAttempt(t.Context(), &plan, m.Live[0], Usage{})
	if !ok || err != nil {
		t.Fatal("无法启动尝试", err)
	}
	p.finishAttempt(&plan, a, attemptResult{}, 429, httpFailure(429, "7"))
	if got := routeIDs(r.candidates(m, "", capabilities{})); got != "b" {
		t.Fatalf("路由组限流只应影响 a 和 c，实际剩余 %s", got)
	}
	if reason := r.health.exclusionReason(m, m.Live[2]); reason != "路由限额组“chat”冷却中" {
		t.Fatalf("预览应标明排除的共享范围，得到 %s", reason)
	}
}

func TestRouteProcurementRefusal(t *testing.T) {
	r, m, _ := policyFixture()
	p := Proxy{router: r}
	refused := &QuotaExceededError{Reason: QuotaReasonProvider}
	plan := attemptPlan{model: m, reserve: func(rt liveRoute, _ Usage, first bool) (finishAttempt, error) {
		if !first {
			t.Fatal("未发出的请求计入了尝试次数")
		}
		if rt.ProviderID == "a" {
			return nil, refused
		}
		return func(attemptResult) {}, nil
	}}
	if _, ok, err := p.beginAttempt(t.Context(), &plan, m.Live[0], Usage{}); ok || err != nil || plan.providerRefusal != refused {
		t.Fatal("应跳过采购预留失败的组", err)
	}
	if _, ok, err := p.beginAttempt(t.Context(), &plan, m.Live[1], Usage{}); ok || err != nil {
		t.Fatal("采购价相同的并列来源不应重复预留", err)
	}
	a, ok, err := p.beginAttempt(t.Context(), &plan, m.Live[2], Usage{})
	if !ok || err != nil || plan.providerRefusal != nil || a.rt.SelectionReason != "procurement" {
		t.Fatalf("备用来源未接手 %+v %v", a, err)
	}
	p.finishAttempt(&plan, a, attemptResult{success: true}, 200, healthOutcome{})
	if _, ok := r.health.reserveCapacity(m, m.Live[0], capacityUse{1, 2, 100}); !ok {
		t.Fatal("未发出时应释放所有容量")
	}
}

func TestAdminRouteGroupAndPreview(t *testing.T) {
	env := adminModelFixture(t)
	in := api.AdminModelInput{Kind: api.Chat, Name: strPtr("chat"), ModelVersion: strPtr("v1"),
		Routes: []api.AdminRouteInput{adminChatRoute("up", "v1"), adminChatRoute("up", "alias")}}
	in.Routes[0].ContextWindow = intPtr(150)
	in.Routes[0].MaxConcurrent = intPtr(3)
	in.Routes[1].OutputPrice = int64Ptr(4000)
	adminExpectDetail(t, adminCall(t, in, env.admin.CreateModel), "同一优先级")
	in.Routes[1].Priority = intPtr(1)
	adminExpectDetail(t, adminCall(t, in, env.admin.CreateModel), "verified_version")
	in.Routes[1].VerifiedVersion = strPtr("v1")
	created := adminResponse[api.AdminModel](t, adminCall(t, in, env.admin.CreateModel), http.StatusCreated)
	if created.ModelVersion != "v1" || created.Routes[0].MaxConcurrent != 3 || *created.Routes[1].OutputPrice != 4000 {
		t.Fatalf("存取路由配置不符 %+v", created)
	}
	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/admin/v1/models/chat/test", nil)
	preview := true
	env.admin.TestModel(rec, req, "chat", api.PostAdminV1ModelsNameTestParams{Preview: &preview, Tokens: intPtr(200)})
	out := adminResponse[api.AdminProbe](t, rec, http.StatusOK)
	if !out.Ok || out.Preview == nil || len(*out.Preview) != 2 || (*out.Preview)[0].UpstreamModel != "alias" || (*out.Preview)[0].Rank != 1 || (*out.Preview)[1].Reason != "上下文超限" {
		t.Fatalf("预览应显示上下文排除及备用组接手 %+v", out)
	}
}
