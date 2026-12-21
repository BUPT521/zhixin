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

// durationBuckets defines HTTP request duration histogram upper bounds (seconds).
var durationBuckets = []float64{
	0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10, 30, 60,
}

// BuildInfo describes static process metadata exported via zhixin_build_info.
type BuildInfo struct {
	GoVersion           string
	SchemaVersion       int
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

type statusKey struct {
	method string
	route  string
	status string
}

type routeKey struct {
	method string
	route  string
}

type histogramData struct {
	buckets []uint64
	count   uint64
	sum     float64
}

// Registry aggregates process, HTTP and optional database pool metrics.
type Registry struct {
	build     BuildInfo
	startedAt time.Time
	inFlight  atomic.Int64

	dbStatsMu sync.RWMutex
	dbStatsFn func() DBStats

	mu        sync.Mutex
	requests  map[statusKey]uint64
	respBytes map[routeKey]uint64
	durations map[routeKey]*histogramData
}

// New creates a new metric registry initialized with static build metadata.
func New(build BuildInfo) *Registry {
	if build.GoVersion == "" {
		build.GoVersion = runtime.Version()
	}
	return &Registry{
		build:     build,
		startedAt: time.Now(),
		requests:  make(map[statusKey]uint64),
		respBytes: make(map[routeKey]uint64),
		durations: make(map[routeKey]*histogramData),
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
	fmt.Fprintf(bw, "zhixin_build_info{backup_schema_version=\"%d\",go_version=\"%s\",schema_version=\"%d\"} 1\n",
		r.build.BackupSchemaVersion,
		escapeLabel(r.build.GoVersion),
		r.build.SchemaVersion,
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

	return bw.Flush()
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
	route = strings.TrimSpace(route)
	if route == "" {
		return "unmatched"
	}
	return route
}

func escapeLabel(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	s = strings.ReplaceAll(s, "\n", `\n`)
	return s
}
