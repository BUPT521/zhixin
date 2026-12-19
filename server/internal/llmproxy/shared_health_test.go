package llmproxy

import (
	"log/slog"
	"sync"
	"testing"
)

func TestSharedHealth(t *testing.T) {
	store := OpenTestStore(t)
	m := &liveModel{ModelRecord: ModelRecord{Name: "chat", Kind: KindChat}}
	p := &liveProvider{ProviderRecord: ProviderRecord{ID: "provider"}}
	a := liveRoute{Provider: p, Route: Route{UpstreamModel: "a"}}
	b := liveRoute{Provider: p, Route: Route{UpstreamModel: "b"}}
	m.Live = []liveRoute{a, b}
	book := func() *healthBook { return NewRouter(store.TestBackend, nil, slog.Default()).health }
	first, second := book(), book()
	for _, scope := range []failureScope{sourceFailure, routeFailure} {
		for _, h := range []*healthBook{first, second, first} {
			lease, ok := h.acquire(m, a, false)
			if !ok || !lease.shared {
				t.Fatal("未使用共享状态")
			}
			h.complete(lease, false, healthOutcome{scope: scope, reason: "test"})
		}
		views := second.modelViews(m)
		if views[0].phase() != healthCooling || (views[1].phase() == healthCooling) != (scope == sourceFailure) {
			t.Fatalf("故障范围不符 %+v", views)
		}
		if _, ok := second.acquire(m, a, false); ok {
			t.Fatal("冷却期间放行了普通请求")
		}
		if _, err := store.SQL.Exec(t.Context(), `UPDATE llm_health SET cooling_until=now()-interval '1 second' WHERE cooling_until IS NOT NULL`); err != nil {
			t.Fatal(err)
		}
		var wg sync.WaitGroup
		winners := make(chan routeLease, 12)
		start := make(chan struct{})
		for i := range cap(winners) {
			wg.Go(func() {
				rt := a
				if scope == sourceFailure && i%2 == 0 {
					rt = b
				}
				h := book()
				<-start
				if l, ok := h.acquire(m, rt, false); ok {
					winners <- l
				}
			})
		}
		close(start)
		wg.Wait()
		if len(winners) != 1 {
			close(winners)
			for l := range winners {
				t.Logf("试探租约 %+v", l)
			}
			t.Fatalf("同时放行的试探数应为 1，范围 %d", scope)
		}
		old := <-winners
		if !old.shared || second.modelViews(m)[0].phase() != healthProbing {
			t.Fatal("试探租约未共享")
		}
		if _, ok := first.acquire(m, a, true); ok {
			t.Fatal("管理探测绕过在途租约")
		}
		if _, err := store.SQL.Exec(t.Context(), `UPDATE llm_health SET probe_until=now()-interval '1 second' WHERE probe_until IS NOT NULL`); err != nil {
			t.Fatal(err)
		}
		next, ok := second.acquire(m, a, false)
		if !ok {
			t.Fatal("未接替过期租约")
		}
		first.complete(old, true, healthOutcome{})
		if first.modelViews(m)[0].phase() != healthProbing {
			t.Fatal("迟到的成功释放了新租约")
		}
		second.complete(next, true, healthOutcome{})
		v := first.modelViews(m)[0]
		if v.phase() != healthReady || v.source.failures+v.route.failures != 0 {
			t.Fatalf("成功后未恢复 %+v", v)
		}
	}
}

func TestSharedHealthFallback(t *testing.T) {
	store := OpenTestStore(t)
	h := NewRouter(store.TestBackend, nil, slog.Default()).health
	exec := func(query string) {
		t.Helper()
		if _, err := store.SQL.Exec(t.Context(), query); err != nil {
			t.Fatal(err)
		}
	}
	m := &liveModel{ModelRecord: ModelRecord{Name: "m", Kind: KindChat}}
	rt := liveRoute{Provider: &liveProvider{ProviderRecord: ProviderRecord{ID: "p"}}, Route: Route{UpstreamModel: "a"}}
	l, ok := h.acquire(m, rt, false)
	if !ok || !l.shared {
		t.Fatal("共享读取失败")
	}
	// 在隔离的测试 schema 内让写入失败，再模拟整张健康表不可用。
	exec("ALTER TABLE llm_health ADD CONSTRAINT reject_failure CHECK (failures = 0)")
	h.complete(l, false, healthOutcome{scope: routeFailure, retryAfter: "90"})
	exec("ALTER TABLE llm_health RENAME TO offline_health")
	if _, ok := h.acquire(m, rt, false); ok {
		t.Fatal("写失败后本地冷却丢失")
	}
	local, ok := h.acquire(m, rt, true)
	if !ok || local.shared {
		t.Fatal("降级时本地探测不可用")
	}
	exec("ALTER TABLE offline_health RENAME TO llm_health")
	exec("ALTER TABLE llm_health DROP CONSTRAINT reject_failure")
	h.complete(local, false, healthOutcome{scope: routeFailure})
	if recovered, ok := h.acquire(m, rt, false); !ok || !recovered.shared {
		t.Fatal("数据库恢复后没有恢复共享调度")
	}
	if v := h.view(routeHealthKey(m, rt)); v.phase != healthReady || v.failures != 0 {
		t.Fatalf("恢复后未以共享状态为准 %+v", v)
	}
}
