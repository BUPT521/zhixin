package metrics

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestNilRegistryMethodsAreSafeNoOps(t *testing.T) {
	var r *Registry
	r.SetDBStats(func() DBStats { return DBStats{} })
	r.SetNowPayQueueStats(func() NowPayQueueStats { return NowPayQueueStats{} })
	r.ObserveLLMFirstOutput("m", "p", time.Second)
	r.IncLLMAttempt("chat", "ok", true)
	r.AddLLMCostMicroYuan("chat", 10)
	r.AddPDFCachePages(1, 2)
	r.IncSyncOperation("push", "ok")
	r.AddSyncRows("push", 3)
	r.RecordReconcile("backup", "ok", 1, time.Now())
	r.IncNowPayQueueDropped("charge")
	r.AddNowPayPointsCharged(5)
	r.InFlightInc()
	r.InFlightDec()
	r.ObserveHTTP(http.MethodGet, "GET /x", 200, 10, time.Millisecond)
}

func TestNegativeAndZeroInputsAndHEADHandler(t *testing.T) {
	reg := New(BuildInfo{}) // exercises default runtime.Version()
	reg.ObserveLLMFirstOutput("m1", "p1", -5*time.Second)
	reg.AddLLMCostMicroYuan("chat", -10)
	reg.AddPDFCachePages(0, 0)
	reg.AddSyncRows("push", -1)
	reg.AddNowPayPointsCharged(0)
	reg.RecordReconcile("backup", "failed", 0, time.Now())
	reg.RecordReconcile("blob", "ok", 2, time.Time{})
	reg.ObserveHTTP(http.MethodGet, "GET /neg", 200, -42, -time.Second)

	// Fill LLM series past cap to trigger folding into model="other",provider_id="other".
	for i := 0; i < maxLLMSeriesKeys+2; i++ {
		reg.ObserveLLMFirstOutput("m-"+string(rune('a'+i%26))+"-"+string(rune('0'+i/26)), "p", 10*time.Millisecond)
	}
	// Extra entries so sort comparators hit tie-break branches.
	reg.IncLLMAttempt("chat", "failed", true)
	reg.IncLLMAttempt("chat", "success", false)
	reg.IncLLMAttempt("chat", "success", true)
	reg.IncLLMAttempt("pdf", "ok", true)
	reg.IncSyncOperation("push", "ok")
	reg.IncSyncOperation("push", "err")
	reg.IncSyncOperation("pull", "ok")
	reg.RecordReconcile("backup", "ok", 1, time.Unix(1700000000, 0))

	var buf bytes.Buffer
	if err := reg.WritePrometheus(&buf); err != nil {
		t.Fatalf("WritePrometheus: %v", err)
	}
	out := buf.String()
	if !strings.Contains(out, `model="other",provider_id="other"`) {
		t.Fatalf("expected excess LLM series folded to other:\n%s", out)
	}
	if strings.Contains(out, `zhixin_llm_cost_micro_yuan_total{kind="chat"}`) {
		t.Fatalf("non-positive cost should not be recorded")
	}
	if strings.Contains(out, `zhixin_reconcile_last_success_timestamp_seconds{scope="blob"}`) {
		t.Fatalf("zero timestamp should not record last success")
	}
	if strings.Contains(out, `zhixin_nowpay_points_charged_total`) && strings.Contains(out, `zhixin_nowpay_points_charged_total 5`) {
		t.Fatalf("unexpected points charged")
	}

	mux := NewInternalMux(reg, false)
	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodHead, "/metrics", nil))
	if rec.Code != http.StatusOK || rec.Body.Len() != 0 {
		t.Fatalf("HEAD /metrics: code=%d bodyLen=%d", rec.Code, rec.Body.Len())
	}
}
