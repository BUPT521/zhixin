package llmproxy

import (
	"context"
	"encoding/json"
	"time"
)

// HealthRecord 只包含路由健康信息，不含请求、凭据或会话标识。
type HealthRecord struct {
	Failures                   int
	CoolingUntil, ProbeUntil   time.Time
	Generation                 int64
	LastError                  string
	LastErrorAt, LastSuccessAt time.Time
}

// HealthStore 的更新回调在同一事务内持有两个范围的行锁，返回后一起提交。
type HealthStore interface {
	ReadHealth(context.Context, []string) (map[string]HealthRecord, error)
	UpdateHealth(context.Context, []string, func(time.Time, map[string]HealthRecord)) error
}

// SetProbeTimeout 在启动时调用，给最长的流式回答留出收尾时间。
func (r *Router) SetProbeTimeout(total time.Duration) {
	if total > 0 {
		r.health.probeTTL = total + time.Minute
	}
}

const healthStoreTimeout = 250 * time.Millisecond

func scopeKeys(keys []healthKey) []string {
	ids := make([]string, len(keys))
	for i, k := range keys {
		data, _ := json.Marshal([4]string{k.provider, k.model, k.upstream, string(k.kind)})
		ids[i] = string(data)
	}
	return ids
}

func (v HealthRecord) state() healthState {
	return healthState{
		failures:      v.Failures,
		coolingUntil:  v.CoolingUntil,
		probeUntil:    v.ProbeUntil,
		generation:    v.Generation,
		lastError:     v.LastError,
		lastErrorAt:   v.LastErrorAt,
		lastSuccessAt: v.LastSuccessAt,
	}
}

func (s healthState) record() HealthRecord {
	return HealthRecord{
		Failures:      s.failures,
		CoolingUntil:  s.coolingUntil,
		ProbeUntil:    s.probeUntil,
		Generation:    s.generation,
		LastError:     s.lastError,
		LastErrorAt:   s.lastErrorAt,
		LastSuccessAt: s.lastSuccessAt,
	}
}

func (h *healthBook) refresh(keys []healthKey) []healthState {
	if h.shared == nil || len(keys) == 0 {
		return nil
	}
	// 首次读取可能需要新建数据库连接，此时本机还没有可供降级的快照。
	// 仅首次为建连留出额外时间，已有状态的读写仍使用短时限。
	limit := healthStoreTimeout
	h.mu.Lock()
	for _, key := range keys {
		if _, known := h.m[key]; !known {
			limit = time.Second
			h.m[key] = healthState{}
		}
	}
	h.mu.Unlock()
	ctx, cancel := context.WithTimeout(context.Background(), limit)
	defer cancel()
	ids := scopeKeys(keys)
	rows, err := h.shared.ReadHealth(ctx, ids)
	if err != nil {
		return nil
	}
	states := make([]healthState, len(keys))
	h.mu.Lock()
	defer h.mu.Unlock()
	for i, key := range keys {
		states[i] = rows[ids[i]].state()
		h.m[key] = states[i]
	}
	return states
}

// 事务使用独立副本，复用本地状态机。只有提交成功才更新降级用的快照，
// 等待连接与行锁时不占用本地互斥锁。
func (h *healthBook) update(keys []healthKey, apply func(*healthBook)) bool {
	ctx, cancel := context.WithTimeout(context.Background(), healthStoreTimeout)
	defer cancel()
	ids := scopeKeys(keys)
	var snapshot *healthBook
	err := h.shared.UpdateHealth(ctx, ids, func(now time.Time, rows map[string]HealthRecord) {
		snapshot = newHealthBook(func() time.Time { return now })
		snapshot.probeTTL = h.probeTTL
		// 快照与本地状态共用同一个随机源，事务结算的抖动才能在固定种子下复现，
		// 提交后写回本地快照的冷却到期时刻也与共享记录一致。
		snapshot.random = h.random
		for i, key := range keys {
			snapshot.m[key] = rows[ids[i]].state()
		}
		apply(snapshot)
		for i, key := range keys {
			rows[ids[i]] = snapshot.m[key].record()
		}
	})
	if err != nil {
		return false
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	for k, s := range snapshot.m {
		h.m[k] = s
	}
	return true
}

func (h *healthBook) acquire(m *liveModel, rt liveRoute, targeted bool) (routeLease, bool) {
	if h.shared == nil {
		return h.acquireLocal(m, rt, targeted)
	}
	keys := []healthKey{{provider: rt.Provider.ID}, routeHealthKey(m, rt)}
	if states := h.refresh(keys); states != nil {
		// 健康路由只读。进入试探前必须在行锁下重新判断来源与路由。
		source, route := states[0], states[1]
		if source.coolingUntil.IsZero() && route.coolingUntil.IsZero() {
			return routeLease{
				source: healthLease{key: keys[0], generation: source.generation},
				route:  healthLease{key: keys[1], generation: route.generation},
				shared: true,
			}, true
		}
		// 已明确有试探在途时不再排队申请行锁。
		now := h.now()
		if source.phase(now) == healthProbing || route.phase(now) == healthProbing {
			return routeLease{}, false
		}
		var lease routeLease
		var ok bool
		if h.update(keys, func(tx *healthBook) { lease, ok = tx.acquireLocal(m, rt, targeted) }) {
			lease.shared = true
			return lease, ok
		}
		// 申请超时可能发生在其他实例提交之后，也可能是本次提交未收到确认。
		// 降级前重新读取，避免用排队前的快照放行第二次试探。
		h.refresh(keys)
	}
	return h.acquireLocal(m, rt, targeted)
}

func (h *healthBook) complete(lease routeLease, success bool, outcome healthOutcome) {
	if lease.shared && h.update([]healthKey{lease.source.key, lease.route.key}, func(tx *healthBook) {
		tx.completeLocal(lease, success, outcome)
	}) {
		return
	}
	// 降级期间发出的尝试没有共享租约，恢复连接后也不能回写共享状态。
	h.completeLocal(lease, success, outcome)
}
