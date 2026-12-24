package httpx

import (
	"bytes"
	"errors"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

// patternRecorder 模拟访问日志里的 statusRecorder：只关心 RecordPattern 送来的
// 注册模式。
type patternRecorder struct {
	http.ResponseWriter
	pattern string
}

func (p *patternRecorder) SetPattern(pattern string) { p.pattern = pattern }

// TestRecordPatternCrossesSecurityHeaders 守住 S19：SecurityHeaders 换上的
// cacheGuard 要把它收到的 SetPattern 转交给内层记录器。cacheGuard 只内嵌
// http.ResponseWriter 接口时类型断言失败，RecordPattern 在生产链上一次不生效，
// 访问日志只能靠外层请求上的 r.Pattern 兜底。
func TestRecordPatternCrossesSecurityHeaders(t *testing.T) {
	rec := &patternRecorder{ResponseWriter: httptest.NewRecorder()}
	handler := SecurityHeaders(RecordPattern(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {})))
	req := httptest.NewRequest(http.MethodGet, "/v1/me", nil)
	req.Pattern = "GET /v1/me"
	handler.ServeHTTP(rec, req)
	if rec.pattern != "GET /v1/me" {
		t.Fatalf("route pattern = %q，想要 GET /v1/me；SetPattern 没有穿过 cacheGuard", rec.pattern)
	}
}

func TestRecoverLogsTypeAndStackAndSkipsWriteAfterHeaders(t *testing.T) {
	var logs bytes.Buffer
	log := slog.New(slog.NewJSONHandler(&logs, nil))

	rec := httptest.NewRecorder()
	h := AccessLog(log)(Recover(log)(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		panic("secret-value-must-not-log")
	})))
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/boom", nil))
	if rec.Code != http.StatusInternalServerError {
		t.Fatalf("status = %d, want 500", rec.Code)
	}
	out := logs.String()
	if strings.Contains(out, "secret-value-must-not-log") {
		t.Fatalf("panic message leaked into logs: %s", out)
	}
	if !strings.Contains(out, `"type":"string"`) || !strings.Contains(out, `"stack":`) {
		t.Fatalf("panic log missing type or stack: %s", out)
	}

	logs.Reset()
	rec2 := httptest.NewRecorder()
	h2 := AccessLog(log)(Recover(log)(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("stream-data"))
		panic("mid-stream")
	})))
	h2.ServeHTTP(rec2, httptest.NewRequest(http.MethodGet, "/stream", nil))
	if rec2.Body.String() != "stream-data" {
		t.Fatalf("Recover wrote after headers sent: %q", rec2.Body.String())
	}
}

type fakeObserver struct {
	inFlight    int
	maxInFlight int
	method      string
	route       string
	status      int
	bytes       int64
	dur         time.Duration
}

func (o *fakeObserver) InFlightInc() {
	o.inFlight++
	if o.inFlight > o.maxInFlight {
		o.maxInFlight = o.inFlight
	}
}

func (o *fakeObserver) InFlightDec() { o.inFlight-- }

func (o *fakeObserver) ObserveHTTP(method, route string, status int, bytes int64, dur time.Duration) {
	o.method = method
	o.route = route
	o.status = status
	o.bytes = bytes
	o.dur = dur
}

func TestAccessLogWithObserverForwardsPattern(t *testing.T) {
	var logs bytes.Buffer
	log := slog.New(slog.NewJSONHandler(&logs, nil))
	obs := &fakeObserver{}

	h := Chain(
		http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.WriteHeader(http.StatusCreated)
			_, _ = w.Write([]byte("ok"))
		}),
		AccessLogWithObserver(log, obs),
		SecurityHeaders,
		RecordPattern,
	)
	req := httptest.NewRequest(http.MethodPost, "/v1/backups/12345", nil)
	req.Pattern = "POST /v1/backups/{id}"
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)

	if obs.inFlight != 0 || obs.maxInFlight != 1 {
		t.Fatalf("inFlight=%d max=%d, want 0 and 1", obs.inFlight, obs.maxInFlight)
	}
	if obs.method != http.MethodPost || obs.route != "POST /v1/backups/{id}" || obs.status != http.StatusCreated || obs.bytes != 2 {
		t.Fatalf("unexpected observation: %+v", obs)
	}
}

type recordingDeadlineWriter struct {
	*httptest.ResponseRecorder
	deadlines []time.Time
	writeErr  error
	chunks    int
}

func (w *recordingDeadlineWriter) SetWriteDeadline(t time.Time) error {
	w.deadlines = append(w.deadlines, t)
	return nil
}

func (w *recordingDeadlineWriter) Write(b []byte) (int, error) {
	w.chunks++
	if w.writeErr != nil {
		return 0, w.writeErr
	}
	return w.ResponseRecorder.Write(b)
}

func TestStatusRecorderResetsWriteDeadline(t *testing.T) {
	t.Run("success", func(t *testing.T) {
		dw := &recordingDeadlineWriter{ResponseRecorder: httptest.NewRecorder()}
		rec := &statusRecorder{ResponseWriter: dw}
		rec.SetPattern("GET /v1/blobs/{sha256}")

		payload := bytes.Repeat([]byte("a"), (64<<10)+10)
		n, err := rec.Write(payload)
		if err != nil || n != len(payload) {
			t.Fatalf("Write = (%d, %v), want (%d, nil)", n, err, len(payload))
		}
		if dw.chunks != 2 || len(dw.deadlines) != 3 {
			t.Fatalf("chunks=%d deadlines=%d, want 2 and 3", dw.chunks, len(dw.deadlines))
		}
		if dw.deadlines[0].IsZero() || dw.deadlines[1].IsZero() {
			t.Fatalf("expected active write deadlines before chunks, got %+v", dw.deadlines)
		}
		if !dw.deadlines[2].IsZero() {
			t.Fatalf("expected write deadline reset to zero, got %v", dw.deadlines[2])
		}
	})

	t.Run("error", func(t *testing.T) {
		dw := &recordingDeadlineWriter{ResponseRecorder: httptest.NewRecorder(), writeErr: errors.New("broken pipe")}
		rec := &statusRecorder{ResponseWriter: dw}
		rec.SetPattern("GET /v2/sync/pull")

		if _, err := rec.Write([]byte("chunk")); err == nil {
			t.Fatal("expected write error")
		}
		if len(dw.deadlines) != 2 || dw.deadlines[0].IsZero() || !dw.deadlines[1].IsZero() {
			t.Fatalf("expected deadline set then cleared on error, got %+v", dw.deadlines)
		}
	})
}
