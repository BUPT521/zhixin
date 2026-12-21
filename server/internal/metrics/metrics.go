// Package metrics collects lightweight runtime, HTTP and database pool metrics
// and exposes them in Prometheus text exposition format (0.0.4) with zero
// external dependencies.
package metrics

import (
	"bufio"
	"fmt"
	"io"
	"net/http"
	"net/http/pprof"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// ContentType is the standard Prometheus text exposition format header value.
const ContentType = "text/plain; version=0.0.4; charset=utf-8"

// maxRouteMethodKeys caps distinct (method, route) series to protect memory
// against unexpected route cardinality.
const maxRouteMethodKeys = 512

// maxLLMSeriesKeys caps distinct (model, provider_id) histogram series.
const maxLLMSeriesKeys = 256

// durationBuckets defines HTTP request duration histogram upper bounds (seconds).
var durationBuckets = []float64{
	0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10, 30, 60,
}

// llmFirstOutputBuckets defines LLM streaming first-output latency bounds (seconds).
var llmFirstOutputBuckets = []float64{
	0.1, 0.25, 0.5, 1, 2, 3, 5, 10, 20, 30, 60,
}

// BuildInfo describes static process metadata exported via zhixin_build_info.
type BuildInfo struct {
	GoVersion string
	// SchemaVersion 是服务端认识的最新客户端库结构版本（ADR-0159）。
	SchemaVersion int
	// MinClientSchemaVersion 是仍然接受的最低客户端库结构版本。
	MinClientSchemaVersion int
	// SyncProtocolVersion 是 Sync v2 同步协议版本，与库结构版本分开演进。
	SyncProtocolVersion int
	// BackupSchemaVersion 是旧字段，与 SchemaVersion 同值，只保留一版过渡。
	BackupSchemaVersion int
}

// DBStats mirrors the PostgreSQL connection pool snapshot exported as metrics.
type DBStats struct {
	AcquireCount      int64
	AcquiredConns     int32
	IdleConns         int32
	TotalConns        int32
	MaxConns          int32
	ConstructingConns int32
	EmptyAcquireCount int64
	AcquireDuration   time.Duration
}

// NowPayQueueStats mirrors the in-process NowPay meter queue backlog snapshot.
type NowPayQueueStats struct {
	ChargeDepth  int
	ChargeCap    int
	RefreshDepth int
	RefreshCap   int
	InFlight     int
}

type statusKey struct {
	method string
	route  string
	status string
}

type routeKey struct {
	method string
	route  string
}

type llmRouteKey struct {
	model      string
	providerID string
}

type llmAttemptKey struct {
	kind         string
	outcome      string
	firstAttempt string
}

type syncOpKey struct {
	op      string
	outcome string
}

type reconcileRunKey struct {
	scope   string
	outcome string
}

type histogramData struct {
	buckets []uint64
	count   uint64
	sum     float64
}

// Registry aggregates process, HTTP, database pool and business metrics.
type Registry struct {
	build     BuildInfo
	startedAt time.Time
	inFlight  atomic.Int64

	dbStatsMu sync.RWMutex
	dbStatsFn func() DBStats

	nowpayStatsMu sync.RWMutex
	nowpayStatsFn func() NowPayQueueStats

	mu                   sync.Mutex
	requests             map[statusKey]uint64
	respBytes            map[routeKey]uint64
	durations            map[routeKey]*histogramData
	llmFirstOutput       map[llmRouteKey]*histogramData
	llmAttempts          map[llmAttemptKey]uint64
	llmCostMicroYuan     map[string]uint64
	pdfCachePages        map[string]uint64
	syncOps              map[syncOpKey]uint64
	syncRows             map[string]uint64
	reconcileRuns        map[reconcileRunKey]uint64
	reconcileHandled     map[string]uint64
	reconcileLastSuccess map[string]float64
	nowpayQueueDropped   map[string]uint64
	nowpayPointsCharged  uint64
}

// New creates a new metric registry initialized with static build metadata.
func New(build BuildInfo) *Registry {
	if build.GoVersion == "" {
		build.GoVersion = runtime.Version()
	}
	return &Registry{
		build:                build,
		startedAt:            time.Now(),
		requests:             make(map[statusKey]uint64),
		respBytes:            make(map[routeKey]uint64),
		durations:            make(map[routeKey]*histogramData),
		llmFirstOutput:       make(map[llmRouteKey]*histogramData),
		llmAttempts:          make(map[llmAttemptKey]uint64),
		llmCostMicroYuan:     make(map[string]uint64),
		pdfCachePages:        make(map[string]uint64),
		syncOps:              make(map[syncOpKey]uint64),
		syncRows:             make(map[string]uint64),
		reconcileRuns:        make(map[reconcileRunKey]uint64),
		reconcileHandled:     make(map[string]uint64),
		reconcileLastSuccess: make(map[string]float64),
		nowpayQueueDropped:   make(map[string]uint64),
	}
}

// SetDBStats registers a callback invoked on scrape to read pool statistics.
func (r *Registry) SetDBStats(fn func() DBStats) {
	if r == nil {
		return
	}
	r.dbStatsMu.Lock()
	r.dbStatsFn = fn
	r.dbStatsMu.Unlock()
}

// SetNowPayQueueStats registers a callback invoked on scrape to read queue depth.
func (r *Registry) SetNowPayQueueStats(fn func() NowPayQueueStats) {
	if r == nil {
		return
	}
	r.nowpayStatsMu.Lock()
	r.nowpayStatsFn = fn
	r.nowpayStatsMu.Unlock()
}

// ObserveLLMFirstOutput records streaming time-to-first-output for a route.
func (r *Registry) ObserveLLMFirstOutput(model, providerID string, duration time.Duration) {
	if r == nil {
		return
	}
	secs := duration.Seconds()
	if secs < 0 {
		secs = 0
	}
	key := llmRouteKey{
		model:      normalizeLabel(model, "unknown"),
		providerID: normalizeLabel(providerID, "unknown"),
	}
	r.mu.Lock()
	if _, exists := r.llmFirstOutput[key]; !exists && len(r.llmFirstOutput) >= maxLLMSeriesKeys {
		key = llmRouteKey{model: "other", providerID: "other"}
	}
	h := r.llmFirstOutput[key]
	if h == nil {
		h = &histogramData{buckets: make([]uint64, len(llmFirstOutputBuckets))}
		r.llmFirstOutput[key] = h
	}
	h.count++
	h.sum += secs
	for i, bound := range llmFirstOutputBuckets {
		if secs <= bound {
			h.buckets[i]++
		}
	}
	r.mu.Unlock()
}

// IncLLMAttempt records one upstream LLM route attempt or PDF parse settlement.
func (r *Registry) IncLLMAttempt(kind, outcome string, firstAttempt bool) {
	if r == nil {
		return
	}
	key := llmAttemptKey{
		kind:         normalizeLabel(kind, "unknown"),
		outcome:      normalizeLabel(outcome, "unknown"),
		firstAttempt: strconv.FormatBool(firstAttempt),
	}
	r.mu.Lock()
	r.llmAttempts[key]++
	r.mu.Unlock()
}

// AddLLMCostMicroYuan accumulates settled LLM cost in micro-yuan by kind.
func (r *Registry) AddLLMCostMicroYuan(kind string, microYuan int64) {
	if r == nil || microYuan <= 0 {
		return
	}
	k := normalizeLabel(kind, "unknown")
	r.mu.Lock()
	r.llmCostMicroYuan[k] += uint64(microYuan)
	r.mu.Unlock()
}

// AddPDFCachePages records cached page hits and misses for PDF fine parsing.
func (r *Registry) AddPDFCachePages(hit, miss int) {
	if r == nil || (hit <= 0 && miss <= 0) {
		return
	}
	r.mu.Lock()
	if hit > 0 {
		r.pdfCachePages["hit"] += uint64(hit)
	}
	if miss > 0 {
		r.pdfCachePages["miss"] += uint64(miss)
	}
	r.mu.Unlock()
}

// IncSyncOperation records one Sync v2 push/pull/rebaseline operation outcome.
func (r *Registry) IncSyncOperation(op, outcome string) {
	if r == nil {
		return
	}
	key := syncOpKey{
		op:      normalizeLabel(op, "unknown"),
		outcome: normalizeLabel(outcome, "unknown"),
	}
	r.mu.Lock()
	r.syncOps[key]++
	r.mu.Unlock()
}

// AddSyncRows accumulates row counts processed by Sync v2 operations.
func (r *Registry) AddSyncRows(op string, count int) {
	if r == nil || count <= 0 {
		return
	}
	k := normalizeLabel(op, "unknown")
	r.mu.Lock()
	r.syncRows[k] += uint64(count)
	r.mu.Unlock()
}

// RecordReconcile records one object reconcile run outcome and handled objects.
func (r *Registry) RecordReconcile(scope, outcome string, handled int, now time.Time) {
	if r == nil {
		return
	}
	s := normalizeLabel(scope, "unknown")
	o := normalizeLabel(outcome, "unknown")
	r.mu.Lock()
	r.reconcileRuns[reconcileRunKey{scope: s, outcome: o}]++
	if handled > 0 {
		r.reconcileHandled[s] += uint64(handled)
	}
	if o == "ok" && !now.IsZero() {
		r.reconcileLastSuccess[s] = float64(now.Unix())
	}
	r.mu.Unlock()
}

// IncNowPayQueueDropped counts tasks dropped because a NowPay queue was full.
func (r *Registry) IncNowPayQueueDropped(queue string) {
	if r == nil {
		return
	}
	k := normalizeLabel(queue, "unknown")
	r.mu.Lock()
	r.nowpayQueueDropped[k]++
	r.mu.Unlock()
}

// AddNowPayPointsCharged accumulates points reserved for NowPay deduction.
func (r *Registry) AddNowPayPointsCharged(points int64) {
	if r == nil || points <= 0 {
		return
	}
	r.mu.Lock()
	r.nowpayPointsCharged += uint64(points)
	r.mu.Unlock()
}

// InFlightInc increments the active HTTP request gauge.
func (r *Registry) InFlightInc() {
	if r == nil {
		return
	}
	r.inFlight.Add(1)
}

// InFlightDec decrements the active HTTP request gauge.
func (r *Registry) InFlightDec() {
	if r == nil {
		return
	}
	r.inFlight.Add(-1)
}

// ObserveHTTP records a single completed HTTP request. Route must be a bounded
// route pattern (never a raw path with IDs or query strings).
func (r *Registry) ObserveHTTP(method, route string, status int, bytes int64, duration time.Duration) {
	if r == nil {
		return
	}
	method = normalizeMethod(method)
	route = normalizeRoute(route)
	if status == 0 {
		status = http.StatusOK
	}
	statusStr := strconv.Itoa(status)
	secs := duration.Seconds()
	if secs < 0 {
		secs = 0
	}
	if bytes < 0 {
		bytes = 0
	}

	r.mu.Lock()
	rk := routeKey{method: method, route: route}
	if _, exists := r.durations[rk]; !exists && len(r.durations) >= maxRouteMethodKeys {
		rk.route = "other"
	}
	sk := statusKey{method: rk.method, route: rk.route, status: statusStr}
	r.requests[sk]++
	r.respBytes[rk] += uint64(bytes)

	h := r.durations[rk]
	if h == nil {
		h = &histogramData{buckets: make([]uint64, len(durationBuckets))}
		r.durations[rk] = h
	}
	h.count++
	h.sum += secs
	for i, bound := range durationBuckets {
		if secs <= bound {
			h.buckets[i]++
		}
	}
	r.mu.Unlock()
}

// Handler returns an HTTP handler serving Prometheus text exposition output.
func (r *Registry) Handler() http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if req.Method != http.MethodGet && req.Method != http.MethodHead {
			w.Header().Set("Allow", "GET, HEAD")
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		w.Header().Set("Content-Type", ContentType)
		w.Header().Set("Cache-Control", "no-store")
		if req.Method == http.MethodHead {
			w.WriteHeader(http.StatusOK)
			return
		}
		_ = r.WritePrometheus(w)
	})
}

// WritePrometheus writes all collected metrics in Prometheus text format 0.0.4.
func (r *Registry) WritePrometheus(out io.Writer) error {
	bw := bufio.NewWriter(out)

	// Build info
	fmt.Fprintln(bw, "# HELP zhixin_build_info Static build and schema version information.")
	fmt.Fprintln(bw, "# TYPE zhixin_build_info gauge")
	fmt.Fprintf(bw, "zhixin_build_info{backup_schema_version=\"%d\",go_version=\"%s\",min_client_schema_version=\"%d\",schema_version=\"%d\",sync_protocol_version=\"%d\"} 1\n",
		r.build.BackupSchemaVersion,
		escapeLabel(r.build.GoVersion),
		r.build.MinClientSchemaVersion,
		r.build.SchemaVersion,
		r.build.SyncProtocolVersion,
	)

	// Process & Go runtime
	var ms runtime.MemStats
	runtime.ReadMemStats(&ms)
	writeGauge(bw, "process_uptime_seconds", "Seconds since the process started.", time.Since(r.startedAt).Seconds())
	writeGauge(bw, "go_goroutines", "Number of goroutines that currently exist.", float64(runtime.NumGoroutine()))
	writeGauge(bw, "go_memstats_alloc_bytes", "Number of bytes allocated and still in use.", float64(ms.Alloc))
	writeGauge(bw, "go_memstats_heap_alloc_bytes", "Number of heap bytes allocated and still in use.", float64(ms.HeapAlloc))
	writeGauge(bw, "go_memstats_heap_inuse_bytes", "Number of heap bytes that are in use.", float64(ms.HeapInuse))
	writeGauge(bw, "go_memstats_heap_objects", "Number of allocated objects.", float64(ms.HeapObjects))
	writeGauge(bw, "go_memstats_sys_bytes", "Number of bytes obtained from system.", float64(ms.Sys))
	writeCounter(bw, "go_memstats_gc_completed_cycles_total", "Total number of completed GC cycles.", float64(ms.NumGC))
	writeCounter(bw, "go_memstats_gc_pause_seconds_total", "Total GC stop-the-world pause time in seconds.", float64(ms.PauseTotalNs)/1e9)

	// DB pool stats
	r.dbStatsMu.RLock()
	dbFn := r.dbStatsFn
	r.dbStatsMu.RUnlock()
	if dbFn != nil {
		st := dbFn()
		writeCounter(bw, "zhixin_db_pool_acquire_count_total", "Cumulative count of successful acquires from the pool.", float64(st.AcquireCount))
		writeCounter(bw, "zhixin_db_pool_acquire_duration_seconds_total", "Total duration of all successful acquires from the pool in seconds.", st.AcquireDuration.Seconds())
		writeGauge(bw, "zhixin_db_pool_acquired_conns", "Number of currently acquired connections in the pool.", float64(st.AcquiredConns))
		writeGauge(bw, "zhixin_db_pool_constructing_conns", "Number of conns with construction in progress in the pool.", float64(st.ConstructingConns))
		writeCounter(bw, "zhixin_db_pool_empty_acquire_count_total", "Cumulative count of successful acquires that waited for a conn.", float64(st.EmptyAcquireCount))
		writeGauge(bw, "zhixin_db_pool_idle_conns", "Number of currently idle connections in the pool.", float64(st.IdleConns))
		writeGauge(bw, "zhixin_db_pool_max_conns", "Maximum size of the pool.", float64(st.MaxConns))
		writeGauge(bw, "zhixin_db_pool_total_conns", "Total number of resources currently in the pool.", float64(st.TotalConns))
	}

	// NowPay queue stats
	r.nowpayStatsMu.RLock()
	npFn := r.nowpayStatsFn
	r.nowpayStatsMu.RUnlock()
	if npFn != nil {
		nq := npFn()
		writeGauge(bw, "zhixin_nowpay_charge_queue_depth", "Current number of pending NowPay charge tasks in queue.", float64(nq.ChargeDepth))
		writeGauge(bw, "zhixin_nowpay_charge_queue_capacity", "Capacity of the NowPay charge queue.", float64(nq.ChargeCap))
		writeGauge(bw, "zhixin_nowpay_refresh_queue_depth", "Current number of pending NowPay balance refresh tasks in queue.", float64(nq.RefreshDepth))
		writeGauge(bw, "zhixin_nowpay_refresh_queue_capacity", "Capacity of the NowPay balance refresh queue.", float64(nq.RefreshCap))
		writeGauge(bw, "zhixin_nowpay_charge_in_flight", "Number of deduplicated NowPay charge tasks in flight.", float64(nq.InFlight))
	}

	// HTTP in-flight
	writeGauge(bw, "zhixin_http_requests_in_flight", "Current number of HTTP requests being served.", float64(r.inFlight.Load()))

	// Snapshot HTTP maps under lock.
	r.mu.Lock()
	reqs := make([]struct {
		k statusKey
		v uint64
	}, 0, len(r.requests))
	for k, v := range r.requests {
		reqs = append(reqs, struct {
			k statusKey
			v uint64
		}{k: k, v: v})
	}
	bytesList := make([]struct {
		k routeKey
		v uint64
	}, 0, len(r.respBytes))
	for k, v := range r.respBytes {
		bytesList = append(bytesList, struct {
			k routeKey
			v uint64
		}{k: k, v: v})
	}
	hists := make([]struct {
		k routeKey
		v histogramData
	}, 0, len(r.durations))
	for k, v := range r.durations {
		cp := histogramData{
			buckets: append([]uint64(nil), v.buckets...),
			count:   v.count,
			sum:     v.sum,
		}
		hists = append(hists, struct {
			k routeKey
			v histogramData
		}{k: k, v: cp})
	}
	r.mu.Unlock()

	sort.Slice(reqs, func(i, j int) bool {
		if reqs[i].k.method != reqs[j].k.method {
			return reqs[i].k.method < reqs[j].k.method
		}
		if reqs[i].k.route != reqs[j].k.route {
			return reqs[i].k.route < reqs[j].k.route
		}
		return reqs[i].k.status < reqs[j].k.status
	})
	fmt.Fprintln(bw, "# HELP zhixin_http_requests_total Total number of HTTP requests processed.")
	fmt.Fprintln(bw, "# TYPE zhixin_http_requests_total counter")
	for _, item := range reqs {
		fmt.Fprintf(bw, "zhixin_http_requests_total{method=\"%s\",route=\"%s\",status=\"%s\"} %d\n",
			escapeLabel(item.k.method), escapeLabel(item.k.route), escapeLabel(item.k.status), item.v)
	}

	sort.Slice(bytesList, func(i, j int) bool {
		if bytesList[i].k.method != bytesList[j].k.method {
			return bytesList[i].k.method < bytesList[j].k.method
		}
		return bytesList[i].k.route < bytesList[j].k.route
	})
	fmt.Fprintln(bw, "# HELP zhixin_http_response_bytes_total Total number of HTTP response bytes written.")
	fmt.Fprintln(bw, "# TYPE zhixin_http_response_bytes_total counter")
	for _, item := range bytesList {
		fmt.Fprintf(bw, "zhixin_http_response_bytes_total{method=\"%s\",route=\"%s\"} %d\n",
			escapeLabel(item.k.method), escapeLabel(item.k.route), item.v)
	}

	sort.Slice(hists, func(i, j int) bool {
		if hists[i].k.method != hists[j].k.method {
			return hists[i].k.method < hists[j].k.method
		}
		return hists[i].k.route < hists[j].k.route
	})
	fmt.Fprintln(bw, "# HELP zhixin_http_request_duration_seconds HTTP request latency distributions in seconds.")
	fmt.Fprintln(bw, "# TYPE zhixin_http_request_duration_seconds histogram")
	for _, item := range hists {
		m := escapeLabel(item.k.method)
		rt := escapeLabel(item.k.route)
		for i, bound := range durationBuckets {
			fmt.Fprintf(bw, "zhixin_http_request_duration_seconds_bucket{method=\"%s\",route=\"%s\",le=\"%s\"} %d\n",
				m, rt, strconv.FormatFloat(bound, 'g', -1, 64), item.v.buckets[i])
		}
		fmt.Fprintf(bw, "zhixin_http_request_duration_seconds_bucket{method=\"%s\",route=\"%s\",le=\"+Inf\"} %d\n",
			m, rt, item.v.count)
		fmt.Fprintf(bw, "zhixin_http_request_duration_seconds_sum{method=\"%s\",route=\"%s\"} %s\n",
			m, rt, strconv.FormatFloat(item.v.sum, 'g', -1, 64))
		fmt.Fprintf(bw, "zhixin_http_request_duration_seconds_count{method=\"%s\",route=\"%s\"} %d\n",
			m, rt, item.v.count)
	}

	r.writeBusinessMetrics(bw)
	return bw.Flush()
}

func (r *Registry) writeBusinessMetrics(bw *bufio.Writer) {
	r.mu.Lock()
	llmHists := make([]struct {
		k llmRouteKey
		v histogramData
	}, 0, len(r.llmFirstOutput))
	for k, v := range r.llmFirstOutput {
		llmHists = append(llmHists, struct {
			k llmRouteKey
			v histogramData
		}{k: k, v: histogramData{buckets: append([]uint64(nil), v.buckets...), count: v.count, sum: v.sum}})
	}
	llmAttempts := make([]struct {
		k llmAttemptKey
		v uint64
	}, 0, len(r.llmAttempts))
	for k, v := range r.llmAttempts {
		llmAttempts = append(llmAttempts, struct {
			k llmAttemptKey
			v uint64
		}{k: k, v: v})
	}
	llmCosts := copyStringCounters(r.llmCostMicroYuan)
	pdfPages := copyStringCounters(r.pdfCachePages)
	syncOps := make([]struct {
		k syncOpKey
		v uint64
	}, 0, len(r.syncOps))
	for k, v := range r.syncOps {
		syncOps = append(syncOps, struct {
			k syncOpKey
			v uint64
		}{k: k, v: v})
	}
	syncRows := copyStringCounters(r.syncRows)
	recRuns := make([]struct {
		k reconcileRunKey
		v uint64
	}, 0, len(r.reconcileRuns))
	for k, v := range r.reconcileRuns {
		recRuns = append(recRuns, struct {
			k reconcileRunKey
			v uint64
		}{k: k, v: v})
	}
	recHandled := copyStringCounters(r.reconcileHandled)
	recLast := make([]struct {
		k string
		v float64
	}, 0, len(r.reconcileLastSuccess))
	for k, v := range r.reconcileLastSuccess {
		recLast = append(recLast, struct {
			k string
			v float64
		}{k: k, v: v})
	}
	npDropped := copyStringCounters(r.nowpayQueueDropped)
	npPoints := r.nowpayPointsCharged
	r.mu.Unlock()

	sort.Slice(llmHists, func(i, j int) bool {
		if llmHists[i].k.model != llmHists[j].k.model {
			return llmHists[i].k.model < llmHists[j].k.model
		}
		return llmHists[i].k.providerID < llmHists[j].k.providerID
	})
	fmt.Fprintln(bw, "# HELP zhixin_llm_first_output_seconds LLM streaming time to first deliverable output in seconds.")
	fmt.Fprintln(bw, "# TYPE zhixin_llm_first_output_seconds histogram")
	for _, item := range llmHists {
		model := escapeLabel(item.k.model)
		prov := escapeLabel(item.k.providerID)
		for i, bound := range llmFirstOutputBuckets {
			fmt.Fprintf(bw, "zhixin_llm_first_output_seconds_bucket{model=\"%s\",provider_id=\"%s\",le=\"%s\"} %d\n",
				model, prov, strconv.FormatFloat(bound, 'g', -1, 64), item.v.buckets[i])
		}
		fmt.Fprintf(bw, "zhixin_llm_first_output_seconds_bucket{model=\"%s\",provider_id=\"%s\",le=\"+Inf\"} %d\n",
			model, prov, item.v.count)
		fmt.Fprintf(bw, "zhixin_llm_first_output_seconds_sum{model=\"%s\",provider_id=\"%s\"} %s\n",
			model, prov, strconv.FormatFloat(item.v.sum, 'g', -1, 64))
		fmt.Fprintf(bw, "zhixin_llm_first_output_seconds_count{model=\"%s\",provider_id=\"%s\"} %d\n",
			model, prov, item.v.count)
	}

	sort.Slice(llmAttempts, func(i, j int) bool {
		if llmAttempts[i].k.kind != llmAttempts[j].k.kind {
			return llmAttempts[i].k.kind < llmAttempts[j].k.kind
		}
		if llmAttempts[i].k.outcome != llmAttempts[j].k.outcome {
			return llmAttempts[i].k.outcome < llmAttempts[j].k.outcome
		}
		return llmAttempts[i].k.firstAttempt < llmAttempts[j].k.firstAttempt
	})
	fmt.Fprintln(bw, "# HELP zhixin_llm_attempts_total Total number of LLM route attempts and PDF parse settlements.")
	fmt.Fprintln(bw, "# TYPE zhixin_llm_attempts_total counter")
	for _, item := range llmAttempts {
		fmt.Fprintf(bw, "zhixin_llm_attempts_total{first_attempt=\"%s\",kind=\"%s\",outcome=\"%s\"} %d\n",
			escapeLabel(item.k.firstAttempt), escapeLabel(item.k.kind), escapeLabel(item.k.outcome), item.v)
	}

	writeLabeledCounter(bw, "zhixin_llm_cost_micro_yuan_total", "Total settled LLM cost in micro-yuan.", "kind", llmCosts)
	writeLabeledCounter(bw, "zhixin_pdf_cache_pages_total", "Total number of PDF pages hitting or missing page cache.", "result", pdfPages)

	sort.Slice(syncOps, func(i, j int) bool {
		if syncOps[i].k.op != syncOps[j].k.op {
			return syncOps[i].k.op < syncOps[j].k.op
		}
		return syncOps[i].k.outcome < syncOps[j].k.outcome
	})
	fmt.Fprintln(bw, "# HELP zhixin_sync_operations_total Total number of Sync v2 push/pull/rebaseline operations.")
	fmt.Fprintln(bw, "# TYPE zhixin_sync_operations_total counter")
	for _, item := range syncOps {
		fmt.Fprintf(bw, "zhixin_sync_operations_total{op=\"%s\",outcome=\"%s\"} %d\n",
			escapeLabel(item.k.op), escapeLabel(item.k.outcome), item.v)
	}
	writeLabeledCounter(bw, "zhixin_sync_rows_total", "Total number of Sync v2 rows processed.", "op", syncRows)

	sort.Slice(recRuns, func(i, j int) bool {
		if recRuns[i].k.scope != recRuns[j].k.scope {
			return recRuns[i].k.scope < recRuns[j].k.scope
		}
		return recRuns[i].k.outcome < recRuns[j].k.outcome
	})
	fmt.Fprintln(bw, "# HELP zhixin_reconcile_runs_total Total number of object store reconcile runs.")
	fmt.Fprintln(bw, "# TYPE zhixin_reconcile_runs_total counter")
	for _, item := range recRuns {
		fmt.Fprintf(bw, "zhixin_reconcile_runs_total{outcome=\"%s\",scope=\"%s\"} %d\n",
			escapeLabel(item.k.outcome), escapeLabel(item.k.scope), item.v)
	}
	writeLabeledCounter(bw, "zhixin_reconcile_handled_objects_total", "Total number of objects quarantined or purged by reconciliation.", "scope", recHandled)

	sort.Slice(recLast, func(i, j int) bool { return recLast[i].k < recLast[j].k })
	fmt.Fprintln(bw, "# HELP zhixin_reconcile_last_success_timestamp_seconds Unix timestamp of the last successful object reconcile run.")
	fmt.Fprintln(bw, "# TYPE zhixin_reconcile_last_success_timestamp_seconds gauge")
	for _, item := range recLast {
		fmt.Fprintf(bw, "zhixin_reconcile_last_success_timestamp_seconds{scope=\"%s\"} %s\n",
			escapeLabel(item.k), strconv.FormatFloat(item.v, 'f', 0, 64))
	}

	writeLabeledCounter(bw, "zhixin_nowpay_queue_dropped_total", "Total number of NowPay tasks dropped due to full queue.", "queue", npDropped)
	writeCounter(bw, "zhixin_nowpay_points_charged_total", "Total number of NowPay points reserved for deduction.", float64(npPoints))
}

type labeledCounter struct {
	k string
	v uint64
}

func copyStringCounters(src map[string]uint64) []labeledCounter {
	out := make([]labeledCounter, 0, len(src))
	for k, v := range src {
		out = append(out, labeledCounter{k: k, v: v})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].k < out[j].k })
	return out
}

func writeLabeledCounter(w io.Writer, name, help, label string, items []labeledCounter) {
	fmt.Fprintf(w, "# HELP %s %s\n# TYPE %s counter\n", name, help, name)
	for _, item := range items {
		fmt.Fprintf(w, "%s{%s=\"%s\"} %d\n", name, label, escapeLabel(item.k), item.v)
	}
}

// NewInternalMux builds a dedicated mux for /metrics and optional pprof
// endpoints so neither is ever registered on http.DefaultServeMux or the public
// API mux.
func NewInternalMux(reg *Registry, enablePprof bool) *http.ServeMux {
	mux := http.NewServeMux()
	if reg != nil {
		mux.Handle("/metrics", reg.Handler())
	}
	if enablePprof {
		mux.HandleFunc("/debug/pprof/", pprof.Index)
		mux.HandleFunc("/debug/pprof/cmdline", pprof.Cmdline)
		mux.HandleFunc("/debug/pprof/profile", pprof.Profile)
		mux.HandleFunc("/debug/pprof/symbol", pprof.Symbol)
		mux.HandleFunc("/debug/pprof/trace", pprof.Trace)
	}
	return mux
}

func writeGauge(w io.Writer, name, help string, value float64) {
	fmt.Fprintf(w, "# HELP %s %s\n# TYPE %s gauge\n%s %s\n",
		name, help, name, name, strconv.FormatFloat(value, 'g', -1, 64))
}

func writeCounter(w io.Writer, name, help string, value float64) {
	fmt.Fprintf(w, "# HELP %s %s\n# TYPE %s counter\n%s %s\n",
		name, help, name, name, strconv.FormatFloat(value, 'g', -1, 64))
}

func normalizeMethod(method string) string {
	switch method {
	case http.MethodGet, http.MethodHead, http.MethodPost, http.MethodPut,
		http.MethodPatch, http.MethodDelete, http.MethodOptions:
		return method
	default:
		return "OTHER"
	}
}

func normalizeRoute(route string) string {
	return normalizeLabel(route, "unmatched")
}

func normalizeLabel(value, fallback string) string {
	value = strings.TrimSpace(value)
	if value == "" {
		return fallback
	}
	return value
}

func escapeLabel(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	s = strings.ReplaceAll(s, "\n", `\n`)
	return s
}
