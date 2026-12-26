package llmproxy

import (
	"crypto/rand"
	"encoding/json"
	"time"
)

// 一个来源可为多个模型提供服务。路由与来源各自受限，同层共用组
// 按各成员填写的最小非零上限执行，避免给某条路由留出额外配额。
func mergeLimits(a, b Limits) Limits {
	if a.MaxConcurrent > 0 && (b.MaxConcurrent == 0 || a.MaxConcurrent < b.MaxConcurrent) {
		b.MaxConcurrent = a.MaxConcurrent
	}
	if a.RPM > 0 && (b.RPM == 0 || a.RPM < b.RPM) {
		b.RPM = a.RPM
	}
	if a.TPM > 0 && (b.TPM == 0 || a.TPM < b.TPM) {
		b.TPM = a.TPM
	}
	return b
}

func effectiveLimits(own Limits, groups map[string]Limits) Limits {
	if own.LimitGroup != "" {
		return groups[own.LimitGroup]
	}
	return own
}

type capacityScope struct {
	key   healthKey
	limit Limits
}

func (rt liveRoute) capacityScopes(m *liveModel) []capacityScope {
	var scopes []capacityScope
	if l := rt.Provider.effective; l.configured() {
		key := healthKey{provider: "#capacity/provider/" + rt.Provider.ID}
		if l.LimitGroup != "" {
			key.provider = "#capacity/provider-group/" + l.LimitGroup
		}
		scopes = append(scopes, capacityScope{key, l})
	}
	if l := rt.effective; l.configured() {
		key := routeHealthKey(m, rt)
		key.provider = "#capacity/route/" + key.provider
		if l.LimitGroup != "" {
			key = healthKey{provider: "#capacity/route-group/" + l.LimitGroup}
		}
		scopes = append(scopes, capacityScope{key, l})
	}
	return scopes
}

type capacityUse struct {
	concurrent, requests int
	tokens               int64
}

func (p *attemptPlan) demand(rt liveRoute, estimate Usage) capacityUse {
	n := 1
	if rt.MaxBatch > 0 && p.inputCount > 0 {
		n = (p.inputCount + rt.MaxBatch - 1) / rt.MaxBatch
	}
	active := min(n, embedConcurrency)
	for _, l := range []Limits{rt.Provider.effective, rt.effective} {
		if l.MaxConcurrent > 0 {
			active = min(active, l.MaxConcurrent)
		}
	}
	return capacityUse{active, n, estimate.Total()}
}

func (u capacityUse) fits(existing capacityUse, l Limits) bool {
	return (l.MaxConcurrent == 0 || existing.concurrent+u.concurrent <= l.MaxConcurrent) &&
		(l.RPM == 0 || existing.requests+u.requests <= l.RPM) &&
		(l.TPM == 0 || existing.tokens+u.tokens <= l.TPM)
}

// 每秒一项，滚动保留 60 秒。并发名额单独设到期时间，实例退出后可自动回收。
type minuteUsage struct {
	Requests int
	Tokens   int64
}

type inFlight struct {
	Slots   int
	Expires int64
}

type capacityWindow struct {
	Minute map[int64]minuteUsage
	Active map[string]inFlight
}

func readWindow(raw string, now int64) (capacityWindow, capacityUse, bool) {
	var w capacityWindow
	var usage capacityUse
	if raw != "" && json.Unmarshal([]byte(raw), &w) != nil {
		return w, usage, false
	}
	for t, b := range w.Minute {
		if t <= now-60 {
			delete(w.Minute, t)
			continue
		}
		usage.requests += b.Requests
		usage.tokens += b.Tokens
	}
	for id, l := range w.Active {
		if l.Expires <= now {
			delete(w.Active, id)
			continue
		}
		usage.concurrent += l.Slots
	}
	return w, usage, true
}

type capacityLease struct {
	scopes []capacityScope
	use    capacityUse
	id     string
	at     int64
}

// 限额只在已配置的范围上读写。与恢复试探使用同一组有序行锁，避免多实例同时超发。
func (l *capacityLease) change(h *healthBook, release, cancel bool, actual int64) bool {
	if len(l.scopes) == 0 {
		return true
	}
	keys := make([]healthKey, len(l.scopes))
	for i, s := range l.scopes {
		keys[i] = s.key
	}
	applied := false
	apply := func(tx *healthBook) {
		tx.mu.Lock()
		defer tx.mu.Unlock()
		now := tx.now()
		if !release {
			l.at = now.Unix()
		}
		windows := make([]capacityWindow, len(keys))
		for i, s := range l.scopes {
			w, usage, valid := readWindow(tx.m[s.key].capacity, now.Unix())
			if !valid || (!release && !l.use.fits(usage, s.limit)) {
				return
			}
			windows[i] = w
		}
		for i, key := range keys {
			w := windows[i]
			if w.Active == nil {
				w.Active = make(map[string]inFlight)
			}
			if w.Minute == nil {
				w.Minute = make(map[int64]minuteUsage)
			}
			b, exists := w.Minute[l.at]
			if release {
				if _, active := w.Active[l.id]; !active {
					continue
				}
				delete(w.Active, l.id)
				if exists {
					if cancel {
						b.Requests -= l.use.requests
						b.Tokens -= l.use.tokens
					} else if actual > 0 {
						b.Tokens += actual - l.use.tokens
					}
					if b.Requests <= 0 {
						delete(w.Minute, l.at)
					} else {
						w.Minute[l.at] = b
					}
				}
			} else {
				w.Active[l.id] = inFlight{l.use.concurrent, now.Add(tx.probeTTL).Unix()}
				b.Requests += l.use.requests
				b.Tokens += l.use.tokens
				w.Minute[l.at] = b
			}
			raw, _ := json.Marshal(w)
			state := tx.m[key]
			state.capacity = string(raw)
			tx.m[key] = state
		}
		applied = true
	}
	if h.shared != nil {
		return h.update(keys, apply) && applied
	}
	apply(h)
	return applied
}

func (h *healthBook) reserveCapacity(m *liveModel, rt liveRoute, use capacityUse) (capacityLease, bool) {
	l := capacityLease{scopes: rt.capacityScopes(m), use: use}
	if len(l.scopes) == 0 {
		return l, true
	}
	l.id = rand.Text()
	ok := l.change(h, false, false, 0)
	return l, ok
}

func (p *Proxy) releaseCapacity(l capacityLease, cancel bool, actual int64) {
	if !l.change(p.router.health, true, cancel, actual) && p.log != nil {
		p.log.Warn("来源容量释放失败，名额将在租约到期后恢复")
	}
}

func (h *healthBook) currentCapacity(keys []healthKey) map[healthKey]capacityUse {
	out := make(map[healthKey]capacityUse, len(keys))
	if len(keys) == 0 {
		return out
	}
	h.refresh(keys)
	h.mu.Lock()
	defer h.mu.Unlock()
	now := h.now().Unix()
	for _, k := range keys {
		_, u, _ := readWindow(h.m[k].capacity, now)
		out[k] = u
	}
	return out
}

func recoveryShare(recovered, now time.Time) float64 {
	if recovered.IsZero() {
		return 1
	}
	switch elapsed := now.Sub(recovered); {
	case elapsed < 15*time.Second:
		return .25
	case elapsed < 45*time.Second:
		return .5
	default:
		return 1
	}
}

func (rt liveRoute) effectiveWeight() float64 {
	w := float64(max(rt.Weight, 1))
	if rt.ramp > 0 {
		return w * rt.ramp
	}
	return w
}

type routeTiming struct {
	samples int
	first   time.Duration
	last    time.Time
}

func (r *Router) observeFirst(m *liveModel, rt liveRoute, elapsed time.Duration) {
	if elapsed <= 0 {
		return
	}
	r.timingMu.Lock()
	defer r.timingMu.Unlock()
	if r.timings == nil {
		r.timings = make(map[healthKey]routeTiming)
	}
	k := routeHealthKey(m, rt)
	t := r.timings[k]
	now := r.health.now()
	if now.Sub(t.last) > 5*time.Minute || t.samples == 0 {
		t = routeTiming{first: elapsed}
	}
	t.first = (3*t.first + elapsed) / 4
	t.samples++
	t.last = now
	r.timings[k] = t
}

func (r *Router) recentFirst(m *liveModel, rt liveRoute) time.Duration {
	r.timingMu.Lock()
	defer r.timingMu.Unlock()
	t := r.timings[routeHealthKey(m, rt)]
	if t.samples < 3 || r.health.now().Sub(t.last) > 5*time.Minute {
		return 0
	}
	return t.first
}
