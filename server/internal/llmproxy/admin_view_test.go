package llmproxy

import (
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
)

// TestAdminHealthViewPhases 核对健康状态到后台视图的映射：每个阶段对应的枚举、
// 冷却截止时刻与错误、成功时刻只在有值时出现。
func TestAdminHealthViewPhases(t *testing.T) {
	now := time.Now()
	errAt, okAt := now.Add(-time.Minute), now.Add(-2*time.Minute)
	coolingUntil := now.Add(30 * time.Second)
	for _, tc := range []struct {
		name  string
		view  healthView
		state api.AdminHealthState
	}{
		{"正常", healthView{phase: healthReady}, api.AdminHealthStateOk},
		{"等待试探", healthView{healthState{lastSuccessAt: okAt}, healthProbeReady}, api.AdminHealthStateProbeReady},
		{"试探中", healthView{healthState{lastSuccessAt: okAt}, healthProbing}, api.AdminHealthStateProbing},
		{"冷却中", healthView{healthState{failures: 3, coolingUntil: coolingUntil, lastError: "HTTP 500", lastErrorAt: errAt}, healthCooling}, api.AdminHealthStateCooling},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got := adminHealthView(tc.view)
			if got.State != tc.state || got.ConsecutiveFailures != tc.view.failures {
				t.Fatalf("期望 %s、失败 %d 次，得到 %+v", tc.state, tc.view.failures, got)
			}
			if tc.view.phase == healthCooling {
				if got.CoolingUntil == nil || !got.CoolingUntil.Equal(coolingUntil) {
					t.Fatalf("冷却中应给出截止时刻：%+v", got)
				}
				if got.LastError == nil || *got.LastError != "HTTP 500" || got.LastErrorAt == nil {
					t.Fatalf("冷却中应给出最近一次错误：%+v", got)
				}
			} else if got.CoolingUntil != nil || got.LastError != nil {
				t.Fatalf("没有冷却或错误时不该出现这两个字段：%+v", got)
			}
			if !tc.view.lastSuccessAt.IsZero() {
				if got.LastSuccessAt == nil || !got.LastSuccessAt.Equal(tc.view.lastSuccessAt) {
					t.Fatalf("应带上最近一次成功时刻：%+v", got)
				}
			}
		})
	}
}

// newAdminSnapshot 直接构造一个路由快照，覆盖只有数据不一致时才出现的管理视图
// 状态（来源缺失、停用、key 解不开、冷却与试探）。
func newAdminSnapshot(t *testing.T, env *adminTestEnv) (*snapshot, time.Time) {
	t.Helper()
	now := time.Now()
	snap := env.proxy.router.build([]ProviderRecord{
		{ID: "ok", Name: "ok", BaseURL: "https://ok.example.com/v1", Protocol: ProviderProtocolOpenAI, Enabled: true},
		{ID: "off", Name: "off", BaseURL: "https://off.example.com/v1", Enabled: false},
		{ID: "broken", Name: "broken", BaseURL: "https://broken.example.com/v1", Enabled: true, APIKeySealed: "not-a-sealed-box"},
		{ID: "cool", Name: "cool", BaseURL: "https://cool.example.com/v1", Enabled: true},
	}, []ModelRecord{
		{Name: "chat", Kind: KindChat, Enabled: true, Routes: []Route{
			{ProviderID: "ok", UpstreamModel: "ready", Enabled: true},
			{ProviderID: "ok", UpstreamModel: "route-cool", Enabled: true},
			{ProviderID: "ok", UpstreamModel: "route-disabled", Enabled: false},
			{ProviderID: "off", UpstreamModel: "m", Enabled: true},
			{ProviderID: "broken", UpstreamModel: "m", Enabled: true},
			{ProviderID: "cool", UpstreamModel: "m", Enabled: true},
			{ProviderID: "ghost", UpstreamModel: "m", Enabled: true},
		}},
		{Name: "stopped", Kind: KindChat, Enabled: false, Routes: []Route{{ProviderID: "ok", UpstreamModel: "m", Enabled: true}}},
	})
	health := env.proxy.router.health
	health.m[healthKey{provider: "cool"}] = healthState{coolingUntil: now.Add(time.Minute)}
	health.m[healthKey{provider: "ok", model: "chat", upstream: "route-cool", kind: KindChat}] =
		healthState{coolingUntil: now.Add(time.Minute)}
	return snap, now
}

func TestAdminModelViewRouteStates(t *testing.T) {
	env := newAdminTestServer(t, baseConfig(), nil)
	snap, now := newAdminSnapshot(t, env)
	view := env.admin.modelView(snap, snap.byName["chat"])
	if !view.Available || view.Kind != api.Chat {
		t.Fatalf("有可用路由的模型应标记为可用：%+v", view)
	}
	wantStates := []api.AdminRouteState{
		api.AdminRouteStateReady,
		api.AdminRouteStateCooling,
		api.AdminRouteStateDisabled,
		api.AdminRouteStateProviderDisabled,
		api.AdminRouteStateKeyError,
		api.AdminRouteStateCooling,
		api.AdminRouteStateProviderMissing,
	}
	if len(view.Routes) != len(wantStates) {
		t.Fatalf("应列出全部 %d 条路由，得到 %d", len(wantStates), len(view.Routes))
	}
	for i, want := range wantStates {
		if got := view.Routes[i].State; got != want {
			t.Fatalf("第 %d 条路由期望 %s，得到 %s（%+v）", i, want, got, view.Routes[i])
		}
	}
	// 冷却中的路由健康视图带截止时刻，来源与路由两级健康合并后取较严重的一级。
	cooling := view.Routes[1]
	if cooling.Health.State != api.AdminHealthStateCooling || cooling.Health.CoolingUntil == nil {
		t.Fatalf("路由级冷却应出现在健康视图里：%+v", cooling.Health)
	}
	// 路由自己的健康视图只反映路由级状态：来源级冷却体现在 State 上（上面的
	// 期望数组已核对），不写进这条路由的 health 字段。
	if view.Routes[5].Health.State != api.AdminHealthStateOk {
		t.Fatalf("路由级健康视图不应混入来源级冷却：%+v", view.Routes[5].Health)
	}

	// 停用的模型整体不可用，即便路由本身正常。
	stopped := env.admin.modelView(snap, snap.byName["stopped"])
	if stopped.Enabled || stopped.Available || stopped.Routes[0].State != api.AdminRouteStateDisabled {
		t.Fatalf("停用的模型应为不可用：%+v", stopped)
	}

	// 试探名额被占用时状态是 probing，冷却刚到期等待试探时是 probe_ready。
	health := env.proxy.router.health
	health.m[healthKey{provider: "ok"}] = healthState{probeUntil: now.Add(time.Minute)}
	if got := env.admin.modelView(snap, snap.byName["chat"]).Routes[0].State; got != api.AdminRouteStateProbing {
		t.Fatalf("试探中应为 %s，得到 %s", api.AdminRouteStateProbing, got)
	}
	health.m[healthKey{provider: "ok"}] = healthState{coolingUntil: now.Add(-time.Minute)}
	if got := env.admin.modelView(snap, snap.byName["chat"]).Routes[0].State; got != api.AdminRouteStateProbeReady {
		t.Fatalf("等待试探应为 %s，得到 %s", api.AdminRouteStateProbeReady, got)
	}
}

func TestAdminProviderViewShowsKeyState(t *testing.T) {
	env := newAdminTestServer(t, baseConfig(), nil)
	snap := env.proxy.router.build([]ProviderRecord{
		{ID: "broken", Name: "broken", BaseURL: "https://broken.example.com/v1", Enabled: true,
			APIKeySealed: "not-a-sealed-box", KeyHint: "abcd", UpdatedAt: time.Now()},
		{ID: "plain", Name: "plain", Protocol: ProviderProtocolOpenAI, BaseURL: "https://plain.example.com/v1", Enabled: false},
	}, nil)

	broken := env.admin.providerView(snap.byID["broken"])
	if !broken.HasKey || broken.Health.State != api.AdminHealthStateKeyError {
		t.Fatalf("key 解不开时应显示 key_error 并标出有 key：%+v", broken)
	}
	if broken.KeyHint == nil || *broken.KeyHint != "abcd" || broken.UpdatedAt == nil {
		t.Fatalf("应带上 key 末四位与更新时间：%+v", broken)
	}

	plain := env.admin.providerView(snap.byID["plain"])
	if plain.HasKey || plain.KeyHint != nil || plain.UpdatedAt != nil || plain.Enabled {
		t.Fatalf("没有 key 与更新时间的来源不该带这两个字段：%+v", plain)
	}
	if plain.Protocol != api.Openai {
		t.Fatalf("应显示已配置的 openai 协议：%+v", plain)
	}
}

func TestAdminModelViewClonesPrices(t *testing.T) {
	env := newAdminTestServer(t, baseConfig(), nil)
	snap := env.proxy.router.build([]ProviderRecord{
		{ID: "up", Name: "up", BaseURL: "https://up.example.com/v1", Enabled: true},
	}, []ModelRecord{
		{Name: "chat", Kind: KindChat, Enabled: true, Dimensions: 0, Routes: []Route{{
			ProviderID: "up", UpstreamModel: "m", Enabled: true,
			InputPrice: int64Ptr(10), CachedInputPrice: int64Ptr(5), OutputPrice: int64Ptr(20),
		}}},
	})
	view := env.admin.modelView(snap, snap.byName["chat"])
	// 改动视图里的单价不能影响快照，列表与路由读到的是各自的一份。
	*view.Routes[0].InputPrice = 999
	if got := *snap.byName["chat"].Routes[0].InputPrice; got != 10 {
		t.Fatalf("视图应复制单价，快照被改成了 %d", got)
	}
	if view.Dimensions != nil {
		t.Fatalf("维度为 0 时不该出现 dimensions：%+v", view.Dimensions)
	}
}
