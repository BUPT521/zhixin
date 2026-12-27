package llmproxy

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/netip"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/config"
)

type failingReloadCatalog struct {
	Catalog
	providersErr error
	modelsErr    error
	providers    []ProviderRecord
	models       []ModelRecord
}

func (c *failingReloadCatalog) LoadCatalog(ctx context.Context) ([]ProviderRecord, []ModelRecord, error) {
	if c.providersErr != nil {
		return nil, nil, c.providersErr
	}
	models, err := c.Models(ctx)
	return c.providers, models, err
}

func (c *failingReloadCatalog) Models(context.Context) ([]ModelRecord, error) {
	if c.modelsErr != nil {
		return nil, c.modelsErr
	}
	return c.models, nil
}

func TestRouterModelCountAndValidateStartup(t *testing.T) {
	log := slog.New(slog.NewJSONHandler(io.Discard, nil))
	box := config.Random()
	sealed, err := box.Seal("sk-test-1234", KeyAAD("p1", "https://example.com/v1"))
	if err != nil {
		t.Fatal(err)
	}
	price := int64(100)

	t.Run("空目录与nil catalog", func(t *testing.T) {
		r := NewRouter(nil, box, log)
		if err := r.Reload(t.Context()); err != nil {
			t.Fatalf("nil catalog Reload 应返回 nil，得到 %v", err)
		}
		if got := r.ModelCount(); got != 0 {
			t.Fatalf("期望 ModelCount=0，得到 %d", got)
		}
		if err := r.ValidateStartup(); err == nil || !strings.Contains(err.Error(), "no usable model") {
			t.Fatalf("空目录应报错 no usable model，得到 %v", err)
		}
	})

	t.Run("密钥无法解密", func(t *testing.T) {
		cat := &failingReloadCatalog{
			providers: []ProviderRecord{{ID: "p1", BaseURL: "https://example.com/v1", APIKeySealed: sealed, Enabled: true}},
		}
		r := NewRouter(cat, nil, log)
		if err := r.Reload(t.Context()); err != nil {
			t.Fatal(err)
		}
		if err := r.ValidateStartup(); err == nil || !strings.Contains(err.Error(), "cannot be decrypted") {
			t.Fatalf("密钥不可解密应失败，得到 %v", err)
		}
	})

	t.Run("启用模型缺少单价", func(t *testing.T) {
		cat := &failingReloadCatalog{
			providers: []ProviderRecord{{ID: "p1", BaseURL: "https://example.com/v1", APIKeySealed: sealed, Enabled: true}},
			models: []ModelRecord{
				{Name: "disabled-no-price", Kind: KindChat, Enabled: false, Routes: []Route{{ProviderID: "p1", UpstreamModel: "m0", Enabled: true}}},
				{Name: "chat-no-price", Kind: KindChat, Enabled: true, Routes: []Route{{ProviderID: "p1", UpstreamModel: "m1", Enabled: true}}},
			},
		}
		r := NewRouter(cat, box, log)
		if err := r.Reload(t.Context()); err != nil {
			t.Fatal(err)
		}
		if got := r.ModelCount(); got != 2 {
			t.Fatalf("期望 ModelCount=2，得到 %d", got)
		}
		if err := r.ValidateStartup(); err == nil || !strings.Contains(err.Error(), "has no unit price") {
			t.Fatalf("缺价路由应失败，得到 %v", err)
		}
	})

	t.Run("仅禁用模型", func(t *testing.T) {
		cat := &failingReloadCatalog{
			providers: []ProviderRecord{{ID: "p1", BaseURL: "https://example.com/v1", APIKeySealed: sealed, Enabled: true}},
			models: []ModelRecord{
				{Name: "off", Kind: KindChat, Enabled: false, Routes: []Route{{ProviderID: "p1", UpstreamModel: "m0", Enabled: true, InputPrice: &price, CachedInputPrice: &price, OutputPrice: &price}}},
			},
		}
		r := NewRouter(cat, box, log)
		if err := r.Reload(t.Context()); err != nil {
			t.Fatal(err)
		}
		if err := r.ValidateStartup(); err == nil || !strings.Contains(err.Error(), "no usable model") {
			t.Fatalf("仅禁用模型应失败，得到 %v", err)
		}
	})

	t.Run("Reload失败保留旧快照且正常模型通过校验", func(t *testing.T) {
		cat := &failingReloadCatalog{
			providers: []ProviderRecord{{ID: "p1", BaseURL: "https://example.com/v1", APIKeySealed: sealed, Enabled: true}},
			models: []ModelRecord{
				{Name: "chat", Kind: KindChat, Enabled: true, Routes: []Route{{ProviderID: "p1", UpstreamModel: "m1", Enabled: true, InputPrice: &price, CachedInputPrice: &price, OutputPrice: &price}}},
				{Name: "orphan-route", Kind: KindChat, Enabled: false, Routes: []Route{{ProviderID: "missing", UpstreamModel: "m2", Enabled: true}}},
			},
		}
		r := NewRouter(cat, box, log)
		if err := r.Reload(t.Context()); err != nil {
			t.Fatal(err)
		}
		if err := r.ValidateStartup(); err != nil {
			t.Fatalf("有效配置不应失败，得到 %v", err)
		}
		if m, ok := r.current().model("orphan-route"); !ok || m.usable() || len(m.Live) != 0 {
			t.Fatalf("orphan-route 应保留且无可用路由: ok=%v live=%d", ok, len(m.Live))
		}
		cat.providersErr = errors.New("db down")
		if err := r.Reload(t.Context()); err == nil {
			t.Fatal("Providers 失败时 Reload 应报错")
		}
		if r.ModelCount() != 2 {
			t.Fatalf("Providers 失败应保留旧快照，得到 %d", r.ModelCount())
		}
		cat.providersErr = nil
		cat.modelsErr = errors.New("models down")
		if err := r.Reload(t.Context()); err == nil {
			t.Fatal("Models 失败时 Reload 应报错")
		}
		if r.ModelCount() != 2 {
			t.Fatalf("Models 失败应保留旧快照，得到 %d", r.ModelCount())
		}
	})
}

func TestRouterStickyPruneAndWeightedShuffle(t *testing.T) {
	now := time.Date(2026, 12, 22, 12, 0, 0, 0, time.UTC)
	r := NewRouter(nil, nil, slog.New(slog.NewJSONHandler(io.Discard, nil)))
	r.now = func() time.Time { return now }

	// 空 session 不写入 sticky。
	r.rememberTakeover("", healthKey{provider: "p1", model: "chat", upstream: "u1", kind: KindChat})
	if len(r.sticky) != 0 {
		t.Fatalf("空 session 不应写入粘滞表，得到 %d", len(r.sticky))
	}

	// 填满后触发 pruneSticky，先删除过期项。
	r.sticky = make(map[stickySession]stickyRoute, maxStickySessions)
	for i := range maxStickySessions {
		until := now.Add(time.Minute)
		if i == 0 {
			until = now.Add(-time.Second)
		}
		r.sticky[stickySession{session: string(rune('a'+(i%26))) + string(rune(i/26+1)), model: "chat", kind: KindChat}] = stickyRoute{
			provider: "p1", upstream: "u1", until: until,
		}
	}
	r.rememberTakeover("new-after-expire", healthKey{provider: "p2", model: "chat", upstream: "u2", kind: KindChat})
	if len(r.sticky) != maxStickySessions {
		t.Fatalf("清除 1 条过期项并写入 1 条新项后应为 %d，得到 %d", maxStickySessions, len(r.sticky))
	}

	// 全部未过期且达到上限时清空后写入新项。
	r.rememberTakeover("overflow-all-live", healthKey{provider: "p3", model: "chat", upstream: "u3", kind: KindChat})
	if len(r.sticky) != 1 {
		t.Fatalf("全部未过期仍满额时应清空后再写入，期望 1，得到 %d", len(r.sticky))
	}

	// weightedShuffle 覆盖 0/1/多条路由。
	weightedShuffle(nil)
	rs := []liveRoute{
		{Route: Route{ProviderID: "p1", UpstreamModel: "a", Weight: 0}, Provider: &liveProvider{ProviderRecord: ProviderRecord{ID: "p1"}}},
		{Route: Route{ProviderID: "p2", UpstreamModel: "b", Weight: 5}, Provider: &liveProvider{ProviderRecord: ProviderRecord{ID: "p2"}}},
	}
	weightedShuffle(rs)
	if len(rs) != 2 {
		t.Fatalf("weightedShuffle 应保留全部路由，得到 %d", len(rs))
	}
}

type failingHealthStore struct {
	Catalog
	readRows  map[string]HealthRecord
	readErr   error
	updateErr error
	reads     atomic.Int32
	updates   atomic.Int32
}

func (s *failingHealthStore) ReadHealth(context.Context, []string) (map[string]HealthRecord, error) {
	s.reads.Add(1)
	if s.readErr != nil {
		return nil, s.readErr
	}
	return s.readRows, nil
}

func (s *failingHealthStore) UpdateHealth(context.Context, []string, func(time.Time, map[string]HealthRecord)) error {
	s.updates.Add(1)
	return s.updateErr
}

func TestSharedHealthSetProbeTimeoutAndFallback(t *testing.T) {
	store := &failingHealthStore{}
	r := NewRouter(store, nil, slog.New(slog.NewJSONHandler(io.Discard, nil)))
	origTTL := r.health.probeTTL
	r.SetProbeTimeout(0)
	if r.health.probeTTL != origTTL {
		t.Fatalf("total<=0 不应修改 probeTTL: %v != %v", r.health.probeTTL, origTTL)
	}
	r.SetProbeTimeout(2 * time.Minute)
	if r.health.probeTTL != 3*time.Minute {
		t.Fatalf("期望 probeTTL=3m，得到 %v", r.health.probeTTL)
	}

	now := time.Date(2026, 12, 22, 12, 0, 0, 0, time.UTC)
	r.health.now = func() time.Time { return now }
	m := &liveModel{ModelRecord: ModelRecord{Name: "chat", Kind: KindChat, Enabled: true}}
	rt := liveRoute{Route: Route{ProviderID: "p1", UpstreamModel: "m1", Enabled: true}, Provider: &liveProvider{ProviderRecord: ProviderRecord{ID: "p1", Enabled: true}}}
	keys := []healthKey{{provider: "p1"}, routeHealthKey(m, rt)}
	ids := scopeKeys(keys)
	// 锁等待超时可能意味着另一实例正在试探，不能自行发放第二份租约。
	store.readRows = map[string]HealthRecord{
		ids[0]: {Failures: 1, CoolingUntil: now.Add(-time.Second)},
		ids[1]: {},
	}
	store.updateErr = errors.New("lock timeout")
	lease, ok := r.health.acquire(m, rt, false)
	if ok || lease.shared {
		t.Fatalf("没有取得共享试探名额，不应放行: ok=%v shared=%v", ok, lease.shared)
	}
	if store.reads.Load() != 2 || store.updates.Load() != 1 {
		t.Fatalf("期望读 2 次、更新 1 次，得到 reads=%d updates=%d", store.reads.Load(), store.updates.Load())
	}
	store.readErr = errors.New("unavailable")
	if _, ok := r.health.acquire(m, rt, false); ok {
		t.Fatal("读取失效时也不能依据过期冷却记录放行试探")
	}
	store.readRows, store.readErr = nil, nil
	if _, ok := r.health.acquire(m, rt, false); !ok {
		t.Fatal("共享记录恢复健康后应允许正常请求")
	}
	store.readErr = errors.New("unavailable")
	if local, ok := r.health.acquire(m, rt, false); !ok || local.shared {
		t.Fatal("已知健康的来源可使用本地快照")
	}
	cold := NewRouter(store, nil, slog.Default())
	if _, ok := cold.health.acquire(m, rt, false); ok {
		t.Fatal("冷启动时不能将没有读到的记录当成健康状态")
	}
}

type fakeSettlementStore struct {
	sweepCalls atomic.Int32
	clearCalls atomic.Int32
	sweepCount int
	sweepErr   error
	clearCount int64
	clearErr   error
}

func (f *fakeSettlementStore) SweepSettlementFailures(context.Context, time.Time, int) (int, error) {
	f.sweepCalls.Add(1)
	return f.sweepCount, f.sweepErr
}

func (f *fakeSettlementStore) ClearReservationsBefore(context.Context, time.Time) (int64, error) {
	f.clearCalls.Add(1)
	return f.clearCount, f.clearErr
}

func TestSettlementSweepLoop(t *testing.T) {
	log := slog.New(slog.NewJSONHandler(io.Discard, nil))

	// nil store 立即返回。
	SettlementSweepLoop(t.Context(), nil, log)

	t.Run("正常清理与补退计数大于0", func(t *testing.T) {
		ctx, cancel := context.WithCancel(t.Context())
		cancel()
		store := &fakeSettlementStore{sweepCount: 2, clearCount: 3}
		SettlementSweepLoop(ctx, store, log)
		if store.sweepCalls.Load() != 1 || store.clearCalls.Load() != 1 {
			t.Fatalf("期望 sweep 与 clear 各跑 1 次，得到 %d/%d", store.sweepCalls.Load(), store.clearCalls.Load())
		}
	})

	t.Run("两个存储调用均返回错误", func(t *testing.T) {
		ctx, cancel := context.WithCancel(t.Context())
		cancel()
		store := &fakeSettlementStore{sweepErr: errors.New("sweep fail"), clearErr: errors.New("clear fail")}
		SettlementSweepLoop(ctx, store, log)
		if store.sweepCalls.Load() != 1 || store.clearCalls.Load() != 1 {
			t.Fatalf("出错分支也应各执行 1 次，得到 %d/%d", store.sweepCalls.Load(), store.clearCalls.Load())
		}
	})
}

func TestProviderNetwork(t *testing.T) {
	cases := []struct {
		ip   string
		want bool
	}{
		{"93.184.216.34", true},
		{"127.0.0.1", false},
		{"10.0.0.1", false},
		{"172.16.0.1", false},
		{"192.168.1.1", false},
		{"100.64.0.1", false},
		{"0.1.2.3", false},
		{"192.0.0.1", false},
		{"198.18.0.1", false},
		{"240.0.0.1", false},
		{"2606:2800:220:1:248:1893:25c8:1946", true},
		{"2002:c000:0204::1", false},
		{"fe80::1", false},
		{"::ffff:127.0.0.1", false},
		{"::ffff:93.184.216.34", true},
	}
	for _, tc := range cases {
		if got := publicProviderIP(netip.MustParseAddr(tc.ip)); got != tc.want {
			t.Errorf("publicProviderIP(%s) = %v，期望 %v", tc.ip, got, tc.want)
		}
	}

	if _, err := dialPublicProvider(t.Context(), "tcp", "missing-port"); !errors.Is(err, errProviderAddress) {
		t.Fatalf("缺少端口应返回 errProviderAddress，得到 %v", err)
	}
	if _, err := dialPublicProvider(t.Context(), "tcp", "127.0.0.1:443"); !errors.Is(err, errProviderAddress) {
		t.Fatalf("回环地址应返回 errProviderAddress，得到 %v", err)
	}
	if _, err := dialPublicProvider(t.Context(), "tcp", "10.0.0.1:443"); !errors.Is(err, errProviderAddress) {
		t.Fatalf("私网地址应返回 errProviderAddress，得到 %v", err)
	}

	p := &Proxy{client: http.DefaultClient, publicClient: http.DefaultClient}
	req, _ := http.NewRequest(http.MethodPost, "http://example.com/v1/responses", nil)
	if _, err := p.sendToProvider(req, nil); !errors.Is(err, errProviderAddress) {
		t.Fatalf("publicClient 开启时 http 地址应被拒绝，得到 %v", err)
	}
	// 使用已取消上下文验证 https 分支进入 publicClient.Do。
	cctx, cancel := context.WithCancel(t.Context())
	cancel()
	httpsReq, _ := http.NewRequestWithContext(cctx, http.MethodPost, "https://example.com/v1/responses", nil)
	if _, err := p.sendToProvider(httpsReq, nil); !errors.Is(err, context.Canceled) {
		t.Fatalf("https 请求应交给 publicClient.Do，得到 %v", err)
	}
}
