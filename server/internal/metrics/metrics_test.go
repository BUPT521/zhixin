package metrics

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestWritePrometheusFormatAndCardinality(t *testing.T) {
	reg := New(BuildInfo{
		GoVersion:              "go1.27.5",
		SchemaVersion:          42,
		MinClientSchemaVersion: 42,
		SyncProtocolVersion:    2,
		BackupSchemaVersion:    42,
	})
	reg.SetDBStats(func() DBStats {
		return DBStats{
			AcquireCount:      12,
			AcquiredConns:     2,
			IdleConns:         3,
			TotalConns:        5,
			MaxConns:          10,
			ConstructingConns: 1,
			EmptyAcquireCount: 4,
			AcquireDuration:   150 * time.Millisecond,
		}
	})

	reg.InFlightInc()
	reg.ObserveHTTP(http.MethodGet, "GET /v1/backups", 200, 128, 12*time.Millisecond)
	reg.ObserveHTTP(http.MethodGet, "GET /v1/backups", 200, 256, 200*time.Millisecond)
	reg.ObserveHTTP("PROPFIND", "", 0, 0, 5*time.Millisecond)
	reg.ObserveHTTP(http.MethodPost, "POST /v1/\"weird\"\nroute\\x", 500, 10, 2*time.Second)

	var buf bytes.Buffer
	if err := reg.WritePrometheus(&buf); err != nil {
		t.Fatalf("WritePrometheus: %v", err)
	}
	out := buf.String()
	reg.InFlightDec()

	for _, want := range []string{
		`zhixin_build_info{backup_schema_version="42",go_version="go1.27.5",min_client_schema_version="42",schema_version="42",sync_protocol_version="2"} 1`,
		`zhixin_http_requests_in_flight 1`,
		`zhixin_http_requests_total{method="GET",route="GET /v1/backups",status="200"} 2`,
		`zhixin_http_requests_total{method="OTHER",route="unmatched",status="200"} 1`,
		`zhixin_http_requests_total{method="POST",route="POST /v1/\"weird\"\nroute\\x",status="500"} 1`,
		`zhixin_http_response_bytes_total{method="GET",route="GET /v1/backups"} 384`,
		`zhixin_http_request_duration_seconds_bucket{method="GET",route="GET /v1/backups",le="0.025"} 1`,
		`zhixin_http_request_duration_seconds_bucket{method="GET",route="GET /v1/backups",le="0.25"} 2`,
		`zhixin_http_request_duration_seconds_bucket{method="GET",route="GET /v1/backups",le="+Inf"} 2`,
		`zhixin_http_request_duration_seconds_count{method="GET",route="GET /v1/backups"} 2`,
		`zhixin_db_pool_acquire_count_total 12`,
		`zhixin_db_pool_idle_conns 3`,
		`zhixin_db_pool_max_conns 10`,
		`go_goroutines `,
		`process_uptime_seconds `,
	} {
		if !strings.Contains(out, want) {
			t.Errorf("missing %q in metrics output:\n%s", want, out)
		}
	}
}

func TestObserveHTTPBoundsCardinalityAndRaceSafe(t *testing.T) {
	reg := New(BuildInfo{GoVersion: "go1.27.5"})
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func(id int) {
			defer wg.Done()
			for j := 0; j < 100; j++ {
				reg.InFlightInc()
				reg.ObserveHTTP(http.MethodGet, "GET /r/"+string(rune('a'+(id+j)%26)), 200, 1, time.Millisecond)
				reg.InFlightDec()
			}
		}(i)
	}
	wg.Wait()
	if got := reg.inFlight.Load(); got != 0 {
		t.Fatalf("in_flight=%d, want 0", got)
	}
	for i := 0; i < maxRouteMethodKeys+50; i++ {
		reg.ObserveHTTP(http.MethodGet, "route-"+string(rune('A'+i%26))+"-"+string(rune('0'+i/26)), 200, 1, time.Millisecond)
	}
	var buf bytes.Buffer
	if err := reg.WritePrometheus(&buf); err != nil {
		t.Fatalf("WritePrometheus: %v", err)
	}
	if !strings.Contains(buf.String(), `route="other"`) {
		t.Fatal("expected excess routes to fold into route=\"other\"")
	}
}

func TestNewInternalMux(t *testing.T) {
	reg := New(BuildInfo{GoVersion: "go1.27.5"})
	mux := NewInternalMux(reg, true)

	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/metrics", nil))
	if rec.Code != http.StatusOK || !strings.HasPrefix(rec.Header().Get("Content-Type"), "text/plain") {
		t.Fatalf("GET /metrics: code=%d type=%q", rec.Code, rec.Header().Get("Content-Type"))
	}

	rec = httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/metrics", nil))
	if rec.Code != http.StatusMethodNotAllowed {
		t.Fatalf("POST /metrics: code=%d, want 405", rec.Code)
	}

	rec = httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/debug/pprof/", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("GET /debug/pprof/: code=%d, want 200", rec.Code)
	}

	// Without pprof enabled, /debug/pprof/ returns 404.
	metricsOnly := NewInternalMux(reg, false)
	rec = httptest.NewRecorder()
	metricsOnly.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/debug/pprof/", nil))
	if rec.Code != http.StatusNotFound {
		t.Fatalf("GET /debug/pprof/ when disabled: code=%d, want 404", rec.Code)
	}
}

func TestBusinessMetricsExport(t *testing.T) {
	reg := New(BuildInfo{GoVersion: "go1.27.5"})
	reg.SetNowPayQueueStats(func() NowPayQueueStats {
		return NowPayQueueStats{ChargeDepth: 3, ChargeCap: 256, RefreshDepth: 1, RefreshCap: 64, InFlight: 2}
	})
	reg.ObserveLLMFirstOutput("chat-main", "prov-a", 350*time.Millisecond)
	reg.IncLLMAttempt("chat", "failed", true)
	reg.IncLLMAttempt("chat", "success", false)
	reg.AddLLMCostMicroYuan("chat", 1500)
	reg.AddPDFCachePages(4, 2)
	reg.IncSyncOperation("push", "ok")
	reg.AddSyncRows("push_applied", 7)
	reg.RecordReconcile("backup", "ok", 5, time.Unix(1700000000, 0))
	reg.IncNowPayQueueDropped("charge")
	reg.AddNowPayPointsCharged(12)

	var buf bytes.Buffer
	if err := reg.WritePrometheus(&buf); err != nil {
		t.Fatalf("WritePrometheus: %v", err)
	}
	out := buf.String()
	for _, want := range []string{
		`zhixin_llm_first_output_seconds_bucket{model="chat-main",provider_id="prov-a",le="0.5"} 1`,
		`zhixin_llm_first_output_seconds_count{model="chat-main",provider_id="prov-a"} 1`,
		`zhixin_llm_attempts_total{first_attempt="true",kind="chat",outcome="failed"} 1`,
		`zhixin_llm_attempts_total{first_attempt="false",kind="chat",outcome="success"} 1`,
		`zhixin_llm_cost_micro_yuan_total{kind="chat"} 1500`,
		`zhixin_pdf_cache_pages_total{result="hit"} 4`,
		`zhixin_pdf_cache_pages_total{result="miss"} 2`,
		`zhixin_sync_operations_total{op="push",outcome="ok"} 1`,
		`zhixin_sync_rows_total{op="push_applied"} 7`,
		`zhixin_reconcile_runs_total{outcome="ok",scope="backup"} 1`,
		`zhixin_reconcile_handled_objects_total{scope="backup"} 5`,
		`zhixin_reconcile_last_success_timestamp_seconds{scope="backup"} 1700000000`,
		`zhixin_nowpay_charge_queue_depth 3`,
		`zhixin_nowpay_charge_queue_capacity 256`,
		`zhixin_nowpay_refresh_queue_depth 1`,
		`zhixin_nowpay_charge_in_flight 2`,
		`zhixin_nowpay_queue_dropped_total{queue="charge"} 1`,
		`zhixin_nowpay_points_charged_total 12`,
	} {
		if !strings.Contains(out, want) {
			t.Errorf("missing %q in business metrics output:\n%s", want, out)
		}
	}
}
