package httpx

import (
	"compress/gzip"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestGzipCompressesLargeJSONOnly(t *testing.T) {
	largeJSON := `{"data":"` + strings.Repeat("知新材料解析正文", 300) + `"}`
	h := Gzip(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/large":
			w.Header().Set("Content-Type", "application/json")
			_, _ = io.WriteString(w, largeJSON)
		case "/small":
			w.Header().Set("Content-Type", "application/json")
			_, _ = io.WriteString(w, `{"ok":true}`)
		case "/sse":
			w.Header().Set("Content-Type", "text/event-stream")
			_, _ = io.WriteString(w, "data: "+strings.Repeat("x", 2000)+"\n\n")
			w.(http.Flusher).Flush()
		case "/bin":
			w.Header().Set("Content-Type", "application/octet-stream")
			_, _ = io.WriteString(w, strings.Repeat("b", 2000))
		}
	}))

	// Large JSON with Accept-Encoding: gzip should be compressed and round-trip cleanly.
	req := httptest.NewRequest(http.MethodGet, "/large", nil)
	req.Header.Set("Accept-Encoding", "br, gzip;q=0.8")
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Header().Get("Content-Encoding") != "gzip" {
		t.Fatalf("expected gzip Content-Encoding, got %q", rec.Header().Get("Content-Encoding"))
	}
	if rec.Body.Len() >= len(largeJSON) {
		t.Fatalf("expected compressed size < %d, got %d", len(largeJSON), rec.Body.Len())
	}
	gr, err := gzip.NewReader(rec.Body)
	if err != nil {
		t.Fatalf("gzip reader failed: %v", err)
	}
	raw, _ := io.ReadAll(gr)
	_ = gr.Close()
	if string(raw) != largeJSON {
		t.Fatal("decompressed JSON did not match original")
	}

	// Small JSON, SSE, binary, and gzip;q=0 must stay uncompressed.
	for _, tc := range []struct {
		path string
		ae   string
	}{
		{"/large", "gzip;q=0"},
		{"/small", "gzip"},
		{"/sse", "gzip"},
		{"/bin", "gzip"},
	} {
		req := httptest.NewRequest(http.MethodGet, tc.path, nil)
		req.Header.Set("Accept-Encoding", tc.ae)
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)
		if rec.Header().Get("Content-Encoding") != "" {
			t.Errorf("%s (%s): unexpected Content-Encoding %q", tc.path, tc.ae, rec.Header().Get("Content-Encoding"))
		}
	}
}

func TestParseByteRange(t *testing.T) {
	tests := []struct {
		header  string
		total   int64
		start   int64
		end     int64
		present bool
		valid   bool
	}{
		{"", 100, 0, 0, false, false},
		{"bytes=0-9", 100, 0, 9, true, true},
		{"bytes=50-", 100, 50, 99, true, true},
		{"bytes=-10", 100, 90, 99, true, true},
		{"bytes=-500", 100, 0, 99, true, true},
		{"bytes=10-500", 100, 10, 99, true, true},
		{"bytes=100-", 100, 0, 0, true, false},
		{"bytes=20-10", 100, 0, 0, true, false},
		{"bytes=0-1,2-3", 100, 0, 0, false, false},
		{"items=0-1", 100, 0, 0, false, false},
		{"bytes=0-0", 0, 0, 0, true, false},
	}
	for _, tc := range tests {
		rng, present, valid := ParseByteRange(tc.header, tc.total)
		if present != tc.present || valid != tc.valid || rng.Start != tc.start || rng.End != tc.end {
			t.Errorf("ParseByteRange(%q, %d) = (%+v, %v, %v), want (%d-%d, %v, %v)",
				tc.header, tc.total, rng, present, valid, tc.start, tc.end, tc.present, tc.valid)
		}
	}
}

func TestGzipRecoveryDiscardsPendingSuccess(t *testing.T) {
	h := Chain(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(200)
		_, _ = w.Write([]byte("pending-success"))
		panic("failed")
	}), SecurityHeaders, Gzip, Recover(slog.New(slog.NewTextHandler(io.Discard, nil))))
	r := httptest.NewRequest("GET", "/", nil)
	r.Header.Set("Accept-Encoding", "gzip")
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	if w.Code != 500 || strings.Contains(w.Body.String(), "pending-success") || !strings.Contains(w.Body.String(), "internal") {
		t.Fatalf("%d %s", w.Code, w.Body.String())
	}
}

// 网络写入先进入缓冲区，只有刷新时才能知道连接已经断开。
type flushFailure struct{ *httptest.ResponseRecorder }

func (w flushFailure) FlushError() error { return io.ErrClosedPipe }

func TestStreamFlushReportsDisconnect(t *testing.T) {
	for _, encoding := range []string{"identity", "gzip"} {
		t.Run(encoding, func(t *testing.T) {
			w := flushFailure{httptest.NewRecorder()}
			r := httptest.NewRequest(http.MethodGet, "/v2/sync/events", nil)
			r.Header.Set("Accept-Encoding", encoding)
			h := Chain(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				w.Header().Set("Content-Type", "text/event-stream")
				if _, err := io.WriteString(w, ": keep-alive\n\n"); err != nil {
					t.Fatal(err)
				}
				if err := http.NewResponseController(w).Flush(); err != io.ErrClosedPipe {
					t.Fatalf("flush error = %v, want closed pipe", err)
				}
			}), AccessLog(slog.New(slog.DiscardHandler)), SecurityHeaders, Gzip)
			h.ServeHTTP(w, r)
		})
	}
}

func TestGzipFlushReturnsBufferedWriteFailure(t *testing.T) {
	for _, size := range []int{32, gzipMinBytes} {
		w := &deadlineWriter{ResponseRecorder: httptest.NewRecorder()}
		r := httptest.NewRequest(http.MethodGet, "/", nil)
		r.Header.Set("Accept-Encoding", "gzip")
		Gzip(http.HandlerFunc(func(out http.ResponseWriter, r *http.Request) {
			out.Header().Set("Content-Type", "application/json")
			if _, err := io.WriteString(out, strings.Repeat("x", size)); err != nil {
				t.Fatal(err)
			}
			w.stall = true
			if err := http.NewResponseController(out).Flush(); err != io.ErrClosedPipe {
				t.Fatalf("flush %d bytes: %v", size, err)
			}
		})).ServeHTTP(w, r)
	}
}

type deadlineWriter struct {
	*httptest.ResponseRecorder
	renewals int
	stall    bool
}

func (w *deadlineWriter) SetWriteDeadline(d time.Time) error {
	if time.Until(d) > 0 {
		w.renewals++
	}
	return nil
}
func (w *deadlineWriter) Write(b []byte) (int, error) {
	if w.stall {
		return 0, io.ErrClosedPipe
	}
	return w.ResponseRecorder.Write(b)
}
func TestTransferWriteDeadline(t *testing.T) {
	for _, pattern := range []string{"GET /v1/backups/{id}", "GET /v1/blobs/{sha256}", "GET /v2/sync/pull", "POST /v2/sync/push"} {
		w := &deadlineWriter{ResponseRecorder: httptest.NewRecorder()}
		rec := &statusRecorder{ResponseWriter: w}
		rec.SetPattern(pattern)
		if n, err := rec.Write(make([]byte, 130<<10)); err != nil || n != 130<<10 || w.renewals != 3 {
			t.Fatalf("%s: %d %v %d", pattern, n, err, w.renewals)
		}
		w.stall = true
		if _, err := rec.Write([]byte("x")); err != io.ErrClosedPipe {
			t.Fatalf("transfer error: %v", err)
		}
	}
}
