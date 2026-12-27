package llmproxy

import (
	"context"
	"encoding/json"
	"time"
)

// HealthRecord 只包含路由健康信息，不含请求、凭据或会话标识。
type HealthRecord struct {
	Capacity                   string
	RecoveredAt                time.Time
	Failures                   int
	CoolingUntil, ProbeUntil   time.Time
	Generation                 int64
	LastError                  string
	LastErrorAt, LastSuccessAt time.Time
}

// HealthStore 的更新回调在同一事务内持有相关范围的行锁，返回后一起提交。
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
		capacity: v.Capacity, recoveredAt: v.RecoveredAt,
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
		Capacity: s.capacity, RecoveredAt: s.recoveredAt,
		Failures:      s.failures,
		CoolingUntil:  s.coolingUntil,
		ProbeUntil:    s.probeUntil,
		Generation:    s.generation,
		LastError:     s.lastError,
		LastErrorAt:   s.lastErrorAt,
		LastSuccessAt: s.lastSuccessAt,
	}
}

// 首次读写可能需要新建数据库连接。读失败时不能凭空构造健康快照，
// 否则没有共享状态的新实例会在冷却或试探期间放行第二次请求。
func (h *healthBook) storageTimeout(keys []healthKey) time.Duration {
	h.mu.Lock()
	defer h.mu.Unlock()
	for _, key := range keys {
		if _, known := h.m[key]; !known {
			return time.Second
		}
	}
	return healthStoreTimeout
}

func (h *healthBook) refresh(keys []healthKey) []healthState {
	if h.shared == nil || len(keys) == 0 {
		return nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), h.storageTimeout(keys))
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
	ctx, cancel := context.WithTimeout(context.Background(), h.storageTimeout(keys))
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
	keys := healthKeys(m, rt)
	if states := h.refresh(keys); states != nil {
		// 健康路由只读。进入试探前必须在行锁下重新判断来源与路由。
		now := h.now()
		healthy := true
		for _, s := range states {
			if s.phase(now) == healthProbing {
				return routeLease{}, false
			}
			healthy = healthy && s.coolingUntil.IsZero()
		}
		if healthy {
			l := routeLease{source: healthLease{key: keys[0], generation: states[0].generation}, route: healthLease{key: keys[1], generation: states[1].generation}, shared: true}
			for i, key := range keys[2:] {
				l.groups = append(l.groups, healthLease{key: key, generation: states[i+2].generation})
			}
			return l, true
		}
		var lease routeLease
		var ok bool
		if h.update(keys, func(tx *healthBook) { lease, ok = tx.acquireLocal(m, rt, targeted) }) {
			lease.shared = true
			return lease, ok
		}
		// 已知共享范围处于冷却时，只有持有行锁的事务可以放行恢复试探。
		// 如果锁等待超时，不能再退回本地争抢同一个试探名额。
		h.refresh(keys)
		return routeLease{}, false
	}
	return h.acquireLocal(m, rt, targeted)
}

func (h *healthBook) complete(lease routeLease, success bool, outcome healthOutcome) {
	if !success && !outcome.sourceReached && outcome.scope == noHealthFailure && outcome.sharedFailure == "" && !lease.probing() {
		return
	}
	keys := []healthKey{lease.source.key, lease.route.key}
	for _, g := range lease.groups {
		keys = append(keys, g.key)
	}
	if lease.shared && h.update(keys, func(tx *healthBook) {
		tx.completeLocal(lease, success, outcome)
	}) {
		return
	}
	// 降级期间发出的尝试没有共享租约，恢复连接后也不能回写共享状态。
	h.completeLocal(lease, success, outcome)
}
