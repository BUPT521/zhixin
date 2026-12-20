package llmproxy

import (
	"context"
	"math/rand"
	"sync"
	"testing"
	"time"
)

func newJitterRoute(upstream string) (*liveModel, liveRoute) {
	p := &liveProvider{ProviderRecord: ProviderRecord{ID: "p"}}
	m := &liveModel{ModelRecord: ModelRecord{Name: "m", Kind: KindChat}}
	rt := liveRoute{Provider: p, Route: Route{UpstreamModel: upstream}}
	m.Live = []liveRoute{rt}
	return m, rt
}

func TestCoolingJitterBoundsAndCooldownCap(t *testing.T) {
	now := time.Date(2026, 12, 20, 10, 0, 0, 0, time.UTC)
	h := newHealthBookWithRandom(func() time.Time { return now }, func() float64 { return 0.5 })
	m, rt := newJitterRoute("a")
	for failures := 1; failures <= 7; failures++ {
		lease, ok := h.acquire(m, rt, false)
		if !ok {
			t.Fatalf("第 %d 次失败前无法取得尝试", failures)
		}
		h.complete(lease, false, healthOutcome{reason: "test", scope: routeFailure, sourceReached: true})
		view := h.modelViews(m)[0]
		switch {
		case failures < coolAfterFailures:
			if !view.route.coolingUntil.IsZero() {
				t.Fatalf("前 %d 次失败不应进入冷却：%v", coolAfterFailures-1, view.route.coolingUntil)
			}
			continue
		case failures == 7:
			// 480 秒的退避被 coolMax 截住，已经没有可以加抖动的剩余空间。
			if want := now.Add(coolMax); !view.route.coolingUntil.Equal(want) {
				t.Fatalf("退避到上限时冷却应为 %v，得到 %v", want.Sub(now), view.route.coolingUntil.Sub(now))
			}
		default:
			delay := coolBase << (failures - coolAfterFailures)
			want := now.Add(delay + delay/10) // 抖动上限是基础冷却的 20%，固定随机值 0.5 取一半。
			if !view.route.coolingUntil.Equal(want) {
				t.Fatalf("第 %d 次失败的自算退避应加 10%% 抖动得到 %v，得到 %v", failures, want.Sub(now), view.route.coolingUntil.Sub(now))
			}
		}
		if view.route.coolingUntil.Before(now.Add(coolBase)) {
			t.Fatalf("第 %d 次失败的基础冷却被缩短", failures)
		}
		if view.route.coolingUntil.After(now.Add(coolMax)) {
			t.Fatalf("第 %d 次失败的总冷却超过 coolMax：%v", failures, view.route.coolingUntil.Sub(now))
		}
		now = view.route.coolingUntil
	}
}

func TestCoolingJitterSpanBoundary(t *testing.T) {
	now := time.Date(2026, 12, 20, 10, 0, 0, 0, time.UTC)
	h := newHealthBookWithRandom(func() time.Time { return now }, func() float64 { return 1 })
	if got := h.jitteredCoolingUntil(now.Add(coolBase), now); got.Sub(now) != coolBase+coolBase/5 {
		t.Fatalf("20%% 抖动的上界应为 %v，得到 %v", coolBase+coolBase/5, got.Sub(now))
	}
	if got := h.jitteredCoolingUntil(now.Add(coolMax), now); !got.Equal(now.Add(coolMax)) {
		t.Fatalf("基础冷却到达 coolMax 时不应再延长，得到 %v", got.Sub(now))
	}
	if got := h.jitteredCoolingUntil(now.Add(290*time.Second), now); !got.Equal(now.Add(coolMax)) {
		t.Fatalf("剩余空间只有 10 秒时应把抖动截到 coolMax，得到 %v", got.Sub(now))
	}
	if got := h.jitteredCoolingUntil(now.Add(-time.Second), now); got.Sub(now) != -time.Second {
		t.Fatalf("已经到期的冷却时刻不应被抖动延长，得到 %v", got.Sub(now))
	}
}

func TestCoolingJitterRetryAfterLowerBoundAndCap(t *testing.T) {
	base := time.Date(2026, 12, 20, 10, 0, 0, 0, time.UTC)
	for _, tc := range []struct {
		name       string
		retryAfter string
		want       time.Duration
		lower      time.Duration
	}{
		{"Retry-After 大于自算退避", "90", 99 * time.Second, 90 * time.Second},
		{"Retry-After 接近上限时只加剩余空间", "290", 295 * time.Second, 290 * time.Second},
		{"Retry-After 超过上限时截到上限", "86400", coolMax, coolMax},
	} {
		t.Run(tc.name, func(t *testing.T) {
			now := base
			h := newHealthBookWithRandom(func() time.Time { return now }, func() float64 { return 0.5 })
			m, rt := newJitterRoute("a")
			// 先累计三次普通失败，下一次结算时自算退避为 60 秒，且会走探针失败分支。
			for i := 0; i < coolAfterFailures; i++ {
				lease, ok := h.acquire(m, rt, false)
				if !ok {
					t.Fatal("冷却前无法取得尝试")
				}
				h.complete(lease, false, healthOutcome{reason: "seed", scope: routeFailure, sourceReached: true})
				if i == coolAfterFailures-1 {
					now = h.modelViews(m)[0].route.coolingUntil
				}
			}
			probe, ok := h.acquire(m, rt, false)
			if !ok || !probe.route.probe {
				t.Fatal("冷却到期后应能取得一次探针")
			}
			h.complete(probe, false, healthOutcome{
				reason:        "limited",
				scope:         routeFailure,
				sourceReached: true,
				retryAfter:    tc.retryAfter,
			})
			got := h.modelViews(m)[0].route.coolingUntil
			if !got.Equal(now.Add(tc.want)) {
				t.Fatalf("冷却到期时刻应为 %v，得到 %v", tc.want, got.Sub(now))
			}
			if got.Before(now.Add(tc.lower)) {
				t.Fatalf("冷却不得短于 Retry-After 下界 %v，得到 %v", tc.lower, got.Sub(now))
			}
			if got.After(now.Add(coolMax)) {
				t.Fatalf("总冷却不得超过 coolMax，得到 %v", got.Sub(now))
			}
		})
	}
}

func TestCoolingJitterSeededDeterminism(t *testing.T) {
	base := time.Date(2026, 12, 20, 10, 0, 0, 0, time.UTC)
	run := func(seed int64) time.Time {
		now := base
		h := newHealthBookWithRandom(func() time.Time { return now }, rand.New(rand.NewSource(seed)).Float64)
		m, rt := newJitterRoute("a")
		for i := 0; i < coolAfterFailures; i++ {
			lease, ok := h.acquire(m, rt, false)
			if !ok {
				t.Fatal("冷却前无法取得尝试")
			}
			h.complete(lease, false, healthOutcome{reason: "test", scope: routeFailure, sourceReached: true})
		}
		return h.modelViews(m)[0].route.coolingUntil
	}
	first := run(7)
	if again := run(7); !again.Equal(first) {
		t.Fatalf("固定种子应得到相同的冷却到期时刻：%v != %v", first, again)
	}
	if first.Before(base.Add(coolBase)) || first.After(base.Add(coolBase+coolBase/5)) {
		t.Fatalf("冷却抖动超出 30 秒至 36 秒的范围：%v", first.Sub(base))
	}
	distinct := map[time.Time]bool{}
	for seed := int64(1); seed <= 12; seed++ {
		expiry := run(seed)
		if expiry.Before(base.Add(coolBase)) || expiry.After(base.Add(coolMax)) {
			t.Fatalf("种子 %d 的冷却超出范围：%v", seed, expiry.Sub(base))
		}
		distinct[expiry] = true
	}
	if len(distinct) < 2 {
		t.Fatal("不同种子应产生分散的冷却到期时刻")
	}
}

// jitterStore 模拟共享健康存储的事务与 PostgreSQL timestamptz 的微秒精度，
// 让共享快照和读回逻辑不依赖外部数据库也能被测试。
type jitterStore struct {
	mu   sync.Mutex
	now  time.Time
	rows map[string]HealthRecord
}

func newJitterStore(now time.Time) *jitterStore {
	return &jitterStore{now: now, rows: make(map[string]HealthRecord)}
}

func (s *jitterStore) ReadHealth(_ context.Context, keys []string) (map[string]HealthRecord, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make(map[string]HealthRecord, len(keys))
	for _, key := range keys {
		out[key] = s.rows[key]
	}
	return out, nil
}

func (s *jitterStore) UpdateHealth(_ context.Context, keys []string, apply func(time.Time, map[string]HealthRecord)) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	rows := make(map[string]HealthRecord, len(keys))
	for _, key := range keys {
		rows[key] = s.rows[key]
	}
	apply(s.now, rows)
	for _, key := range keys {
		s.rows[key] = microsecondRecord(rows[key])
	}
	return nil
}

func microsecondRecord(r HealthRecord) HealthRecord {
	r.CoolingUntil = r.CoolingUntil.Truncate(time.Microsecond)
	r.ProbeUntil = r.ProbeUntil.Truncate(time.Microsecond)
	r.LastErrorAt = r.LastErrorAt.Truncate(time.Microsecond)
	r.LastSuccessAt = r.LastSuccessAt.Truncate(time.Microsecond)
	return r
}

func (s *jitterStore) setNow(now time.Time) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.now = now
}

func (s *jitterStore) expireProbes() {
	s.mu.Lock()
	defer s.mu.Unlock()
	for key, row := range s.rows {
		if !row.ProbeUntil.IsZero() {
			row.ProbeUntil = s.now.Add(-time.Second)
			s.rows[key] = row
		}
	}
}

func (s *jitterStore) coolingUntil(key string) time.Time {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.rows[key].CoolingUntil
}

func TestSharedCoolingJitterSnapshotAndRoundTrip(t *testing.T) {
	base := time.Date(2026, 12, 20, 10, 0, 0, 123456000, time.UTC)
	store := newJitterStore(base)
	now := base
	m, rt := newJitterRoute("a")
	const seed int64 = 1
	shared := newHealthBookWithRandom(func() time.Time { return now }, rand.New(rand.NewSource(seed)).Float64)
	shared.shared = store
	local := newHealthBookWithRandom(func() time.Time { return now }, rand.New(rand.NewSource(seed)).Float64)
	for i := 0; i < coolAfterFailures; i++ {
		lease, ok := shared.acquire(m, rt, false)
		if !ok || !lease.shared {
			t.Fatal("未使用共享状态")
		}
		shared.complete(lease, false, healthOutcome{reason: "test", scope: routeFailure, sourceReached: true})
		localLease, ok := local.acquire(m, rt, false)
		if !ok {
			t.Fatal("本地健康状态无法取得尝试")
		}
		local.complete(localLease, false, healthOutcome{reason: "test", scope: routeFailure, sourceReached: true})
	}
	expected := local.modelViews(m)[0].route.coolingUntil
	if !expected.After(base.Add(coolBase)) || expected.After(base.Add(coolMax)) {
		t.Fatalf("没有产生有界的冷却抖动：%v", expected.Sub(base))
	}
	// 共享事务快照必须沿用同一个随机源，才能得到和本地状态一致的结果。
	fromShared := shared.modelViews(m)[0].route.coolingUntil
	if !fromShared.Equal(expected) {
		t.Fatalf("共享快照的冷却到期时刻 %v 与本地随机源 %v 不一致", fromShared, expected)
	}
	// 写入后再从存储读回的时刻也必须和内存中的结果一致，不能被数据库精度截短。
	key := scopeKeys([]healthKey{routeHealthKey(m, rt)})[0]
	if stored := store.coolingUntil(key); !stored.Equal(expected) {
		t.Fatalf("共享记录读回后的冷却到期时刻 %v 与内存结果 %v 不一致", stored, expected)
	}
	second := newHealthBookWithRandom(func() time.Time { return now }, rand.New(rand.NewSource(seed)).Float64)
	second.shared = store
	if read := second.modelViews(m)[0].route.coolingUntil; !read.Equal(expected) {
		t.Fatalf("另一个实例读回的冷却到期时刻 %v 与写入结果 %v 不一致", read, expected)
	}
}

func TestSharedCoolingJitterKeepsSingleProbeAndStaleResult(t *testing.T) {
	base := time.Date(2026, 12, 20, 10, 0, 0, 0, time.UTC)
	store := newJitterStore(base)
	now := base
	m, rt := newJitterRoute("a")
	seedNow := func(seed int64) *healthBook {
		h := newHealthBookWithRandom(func() time.Time { return now }, rand.New(rand.NewSource(seed)).Float64)
		h.shared = store
		return h
	}
	first := seedNow(1)
	for i := 0; i < coolAfterFailures; i++ {
		lease, ok := first.acquire(m, rt, false)
		if !ok || !lease.shared {
			t.Fatal("未使用共享状态")
		}
		first.complete(lease, false, healthOutcome{reason: "test", scope: routeFailure, sourceReached: true})
	}
	coolingUntil := first.modelViews(m)[0].route.coolingUntil
	if !coolingUntil.After(base.Add(coolBase)) {
		t.Fatalf("第三次失败应带抖动延长冷却：%v", coolingUntil.Sub(base))
	}
	// 只走到基础退避时间时，抖动尚未结束，不能放行试探。
	now = base.Add(coolBase)
	store.setNow(now)
	if _, ok := first.acquire(m, rt, false); ok {
		t.Fatal("加入抖动后基础退避到期不应立即试探")
	}
	now = coolingUntil
	store.setNow(now)
	const workers = 12
	start := make(chan struct{})
	probes := make(chan routeLease, workers)
	var wg sync.WaitGroup
	for i := range workers {
		wg.Go(func() {
			h := seedNow(int64(i + 1))
			<-start
			if lease, ok := h.acquire(m, rt, false); ok {
				probes <- lease
			}
		})
	}
	close(start)
	wg.Wait()
	close(probes)
	if len(probes) != 1 {
		t.Fatalf("同时放行的试探数应为 1，实际为 %d", len(probes))
	}
	old := <-probes
	if !old.shared {
		t.Fatal("试探租约未共享")
	}
	if got := seedNow(99).modelViews(m); got[0].phase() != healthProbing {
		t.Fatalf("共享状态应处于试探中，得到 %+v", got)
	}
	// 让租约过期，另一个实例接替；旧租约迟到的成功不能释放新试探。
	store.expireProbes()
	next := seedNow(100)
	lease, ok := next.acquire(m, rt, false)
	if !ok || !lease.shared {
		t.Fatal("未接替过期租约")
	}
	first.complete(old, true, healthOutcome{})
	if got := next.modelViews(m)[0].route; got.phase != healthProbing {
		t.Fatalf("迟到结果不应改变新试探的状态：%+v", got)
	}
	next.complete(lease, true, healthOutcome{})
	if got := next.modelViews(m)[0]; got.phase() != healthReady || got.route.failures != 0 {
		t.Fatalf("新试探成功后应恢复路由：%+v", got)
	}
}
