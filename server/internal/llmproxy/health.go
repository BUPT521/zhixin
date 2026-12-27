package llmproxy

import (
	"math/rand"
	"net/http"
	"strconv"
	"sync"
	"time"
)

const (
	coolAfterFailures = 3
	coolBase          = 30 * time.Second
	coolMax           = 5 * time.Minute
	// coolJitterRatio 是冷却到期时刻向上抖动的最大比例，以基础冷却时长为基数。
	coolJitterRatio = 0.2
)

type healthPhase uint8

const (
	healthReady healthPhase = iota
	healthProbeReady
	healthProbing
	healthCooling
)

func (p healthPhase) eligible() bool { return p <= healthProbeReady }

type healthKey struct {
	provider, model, upstream string
	kind                      Kind
}

func routeHealthKey(m *liveModel, rt liveRoute) healthKey {
	return healthKey{provider: rt.Provider.ID, model: m.Name, upstream: rt.UpstreamModel, kind: m.Kind}
}

type healthState struct {
	capacity      string
	recoveredAt   time.Time
	failures      int
	coolingUntil  time.Time
	lastError     string
	lastErrorAt   time.Time
	lastSuccessAt time.Time
	probeUntil    time.Time
	generation    int64
}

func (s healthState) phase(now time.Time) healthPhase {
	switch {
	case now.Before(s.probeUntil):
		return healthProbing
	case now.Before(s.coolingUntil):
		return healthCooling
	case !s.coolingUntil.IsZero():
		return healthProbeReady
	default:
		return healthReady
	}
}

// 本机状态同时用于无共享存储的路由器和共享读写失败时的降级。
type healthBook struct {
	shared   HealthStore
	probeTTL time.Duration
	mu       sync.Mutex
	m        map[healthKey]healthState
	now      func() time.Time
	random   *healthRandom
}

func newHealthBook(now func() time.Time) *healthBook {
	return newHealthBookWithRandom(now, rand.Float64)
}

// newHealthBookWithRandom 用给定的 [0,1) 随机源创建健康状态。生产默认使用可以
// 并发调用的 math/rand 顶层函数，测试可以传入固定种子或固定返回值。
func newHealthBookWithRandom(now func() time.Time, random func() float64) *healthBook {
	if random == nil {
		random = rand.Float64
	}
	return &healthBook{
		m:        make(map[healthKey]healthState),
		now:      now,
		probeTTL: 31 * time.Minute,
		random:   &healthRandom{next: random},
	}
}

// healthRandom 为同一本健康状态的本地状态与共享事务快照提供随机数。包一层
// 互斥锁，让快照并发结算时共用注入的随机源也安全。
type healthRandom struct {
	mu   sync.Mutex
	next func() float64
}

func (r *healthRandom) float64() float64 {
	if r == nil || r.next == nil {
		return 0
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.next()
}

type healthView struct {
	healthState
	phase healthPhase
}

func (v healthView) with(s healthState, now time.Time) healthView {
	phase := s.phase(now)
	if phase > v.phase || phase == v.phase && s.recoveredAt.After(v.recoveredAt) {
		return healthView{s, phase}
	}
	return v
}

func (h *healthBook) view(key healthKey, groups ...healthKey) healthView {
	h.refresh(append([]healthKey{key}, groups...))
	h.mu.Lock()
	defer h.mu.Unlock()
	now := h.now()
	s := h.m[key]
	v := healthView{s, s.phase(now)}
	for _, group := range groups {
		v = v.with(h.m[group], now)
	}
	return v
}

type routeHealthView struct {
	source, route healthView
}

// 同一个密钥、供应商账户或限额组可能对应多条来源。使用独立健康范围，
// 避免同账户欠费时逐条尝试，同时保留各路由的模型级故障隔离。
func (p *liveProvider) healthGroups(keys []healthKey) []healthKey {
	if p.credentialScope != "" {
		keys = append(keys, healthKey{provider: p.credentialScope})
	}
	if p.LimitGroup != "" {
		keys = append(keys, healthKey{provider: "#provider/" + p.LimitGroup})
	}
	return keys
}

func healthKeys(m *liveModel, rt liveRoute) []healthKey {
	keys := rt.Provider.healthGroups([]healthKey{{provider: rt.Provider.ID}, routeHealthKey(m, rt)})
	if rt.LimitGroup != "" {
		keys = append(keys, healthKey{provider: "#route/" + rt.LimitGroup})
	}
	return keys
}

func (s routeHealthView) recoveredAt() time.Time {
	if s.source.recoveredAt.After(s.route.recoveredAt) {
		return s.source.recoveredAt
	}
	return s.route.recoveredAt
}

func (v routeHealthView) phase() healthPhase { return max(v.source.phase, v.route.phase) }

func (h *healthBook) modelViews(m *liveModel) []routeHealthView {
	if h.shared != nil {
		keys := make([]healthKey, 0, 2*len(m.Live))
		for _, rt := range m.Live {
			keys = append(keys, healthKeys(m, rt)...)
		}
		h.refresh(keys)
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	now := h.now()
	out := make([]routeHealthView, len(m.Live))
	for i, rt := range m.Live {
		source := h.m[healthKey{provider: rt.Provider.ID}]
		route := h.m[routeHealthKey(m, rt)]
		out[i] = routeHealthView{healthView{source, source.phase(now)}, healthView{route, route.phase(now)}}
		for _, k := range rt.Provider.healthGroups(nil) {
			out[i].source = out[i].source.with(h.m[k], now)
		}
		if rt.LimitGroup != "" {
			out[i].route = out[i].route.with(h.m[healthKey{provider: "#route/" + rt.LimitGroup}], now)
		}
	}
	return out
}

type healthLease struct {
	key        healthKey
	generation int64
	probe      bool
}

type routeLease struct {
	source, route healthLease
	groups        []healthLease
	shared        bool
}

func (l routeLease) probing() bool {
	if l.source.probe || l.route.probe {
		return true
	}
	for _, g := range l.groups {
		if g.probe {
			return true
		}
	}
	return false
}

// acquire reserves both scopes under one lock. A targeted admin probe may enter cooling early.
func (h *healthBook) acquireLocal(m *liveModel, rt liveRoute, targeted bool) (routeLease, bool) {
	h.mu.Lock()
	defer h.mu.Unlock()
	now := h.now()
	keys := healthKeys(m, rt)
	for _, key := range keys {
		state, known := h.m[key]
		if h.shared != nil && !known {
			return routeLease{}, false
		}
		phase := state.phase(now)
		if h.shared != nil && phase == healthProbeReady && !targeted {
			return routeLease{}, false
		}
		if phase == healthProbing || (phase == healthCooling && !targeted) {
			return routeLease{}, false
		}
	}
	l := routeLease{source: h.lease(keys[0], h.m[keys[0]]), route: h.lease(keys[1], h.m[keys[1]])}
	for _, key := range keys[2:] {
		l.groups = append(l.groups, h.lease(key, h.m[key]))
	}
	return l, true
}

func (h *healthBook) lease(key healthKey, s healthState) healthLease {
	probe := !s.coolingUntil.IsZero()
	if probe {
		s.probeUntil = h.now().Add(h.probeTTL)
		s.generation++
		h.m[key] = s
	}
	return healthLease{key, s.generation, probe}
}

type failureScope uint8

const (
	noHealthFailure failureScope = iota
	routeFailure
	sourceFailure
)

type healthOutcome struct {
	sharedFailure string
	reason        string
	scope         failureScope
	sourceReached bool
	retryAfter    string
}

func (h *healthBook) completeLocal(lease routeLease, success bool, outcome healthOutcome) {
	h.mu.Lock()
	defer h.mu.Unlock()
	now := h.now()
	sourceOK := success || (outcome.sourceReached && !lease.source.probe)
	// 共享故障只在命中的范围冷却，否则同一故障会在共享试探成功后再次触发单路试探。
	local := outcome.sharedFailure == ""
	h.completeScope(lease.source, sourceOK, local && outcome.scope == sourceFailure, outcome, now)
	h.completeScope(lease.route, success, local && outcome.scope == routeFailure, outcome, now)
	for _, g := range lease.groups {
		h.completeScope(g, success, outcome.sharedFailure == g.key.provider, outcome, now)
	}
}

func (h *healthBook) completeScope(lease healthLease, success, failed bool, outcome healthOutcome, now time.Time) {
	s := h.m[lease.key]
	if s.generation != lease.generation {
		return // this attempt started before a newer cooldown
	}
	s.probeUntil = time.Time{}
	switch {
	case failed:
		s.failures++
		s.lastError, s.lastErrorAt = outcome.reason, now
		retryAt := retryAfterTime(outcome.retryAfter, now)
		// 上游给的 Retry-After 与自算退避同一个上限：一个异常或恶意的大值不应让
		// 这条路由在进程里冷却数天，那是本地健康状态承受不了的时长。
		if capped := now.Add(coolMax); retryAt.After(capped) {
			retryAt = capped
		}
		if lease.probe || s.failures >= coolAfterFailures {
			delay := coolBase << min(max(s.failures-coolAfterFailures, 0), 4)
			backoff := now.Add(min(delay, coolMax))
			if retryAt.Before(backoff) {
				retryAt = backoff
			}
		}
		// 自算退避与上游 Retry-After 取较晚的一个作为基础到期时刻，再只在
		// coolMax 以内的剩余空间里向上抖动：Retry-After 给出的下界不会被缩短，
		// 总冷却也不会超过 coolMax。
		if retryAt.After(now) {
			retryAt = h.jitteredCoolingUntil(retryAt, now)
		}
		if retryAt.Before(s.coolingUntil) {
			retryAt = s.coolingUntil
		}
		if retryAt.After(now) {
			s.coolingUntil = retryAt
			s.generation++
		}
	case success:
		s.failures, s.coolingUntil = 0, time.Time{}
		if lease.probe {
			s.recoveredAt = now
		}
		s.lastSuccessAt = now
	case !lease.probe:
		return
	}
	h.m[lease.key] = s
}

// jitteredCoolingUntil 在基础冷却到期时刻上加入向上的有界随机抖动。抖动最多为
// 基础冷却时长的 coolJitterRatio，同时不超过 now+coolMax 的剩余空间；基础到期
// 时刻已经到达 coolMax 时没有空间，保持原值。抖动按微秒取整，与 PostgreSQL
// timestamptz 的精度一致；共享事务的时钟本身是微秒精度，所以写入再读回不会得到
// 不同的冷却时间。
func (h *healthBook) jitteredCoolingUntil(until, now time.Time) time.Time {
	base := until.Sub(now)
	if base <= 0 {
		return until
	}
	span := time.Duration(float64(base) * coolJitterRatio)
	if room := now.Add(coolMax).Sub(until); span > room {
		span = room
	}
	span = span.Truncate(time.Microsecond)
	if span <= 0 {
		return until
	}
	random := 0.0
	if h.random != nil {
		random = h.random.float64()
	}
	if random <= 0 {
		return until
	}
	if random > 1 {
		random = 1
	}
	jitter := time.Duration(random*float64(span/time.Microsecond)) * time.Microsecond
	if jitter > span {
		jitter = span
	}
	return until.Add(jitter)
}

func retryAfterTime(value string, now time.Time) time.Time {
	if value == "" {
		return time.Time{}
	}
	if seconds, err := strconv.ParseUint(value, 10, 32); err == nil {
		return now.Add(time.Duration(seconds) * time.Second)
	}
	until, _ := http.ParseTime(value)
	return until
}
