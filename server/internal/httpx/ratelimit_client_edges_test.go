package httpx

import (
	"bytes"
	"errors"
	"io"
	"log/slog"
	"math"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"testing"
	"time"

	"golang.org/x/time/rate"
)

func TestLimiterGlobalRefundAndEdgeClamps(t *testing.T) {
	t.Run("New 对非正 burst 钳位为 1", func(t *testing.T) {
		l := New(rate.Limit(0), 0, 0)
		if l.Take("k") != 0 {
			t.Fatal("first token should pass after burst clamp")
		}
		if got := l.Take("k"); got != math.MaxInt64 {
			t.Fatalf("rate=0 exhausted delay=%d, want MaxInt64", got)
		}
	})

	t.Run("NewGlobal 速率非正返回禁用，正速率全局共享", func(t *testing.T) {
		disabled := NewGlobal(Limit{PerSecond: 0, Burst: 1})
		if disabled.TakeOne() != 0 || disabled.Len() != 0 {
			t.Fatalf("disabled global limiter should pass without buckets")
		}
		g := NewGlobal(Limit{PerSecond: 0.001, Burst: 1})
		if g.TakeOne() != 0 {
			t.Fatal("first global take should pass")
		}
		if delay := g.TakeOne(); delay < 1 {
			t.Fatalf("second global take delay=%d, want >= 1", delay)
		}
	})

	t.Run("TakeRefundable 扣减、一次性退款、耗尽与淘汰后不重建", func(t *testing.T) {
		now := time.Now()
		l := New(rate.Limit(0), 1, 0, 1)
		l.nowFn = func() time.Time { return now }

		refund, delay := l.TakeRefundable("u1")
		if delay != 0 || refund == nil {
			t.Fatalf("first take delay=%d refundNil=%v", delay, refund == nil)
		}
		if r2, d2 := l.TakeRefundable("u1"); r2 != nil || d2 != math.MaxInt64 {
			t.Fatalf("exhausted take refundNil=%v delay=%d", r2 == nil, d2)
		}
		// Calling refund twice only restores once, capped at burst=1.
		refund()
		refund()
		if got := l.buckets["u1"].tokens; got != 1 {
			t.Fatalf("tokens after double refund=%v, want 1", got)
		}
		// Consume u1, then evict u1 with u2; refunding old handle must not recreate u1.
		oldRefund, _ := l.TakeRefundable("u1")
		if _, d := l.TakeRefundable("u2"); d != 0 {
			t.Fatalf("u2 should pass, delay=%d", d)
		}
		oldRefund()
		if _, exists := l.buckets["u1"]; exists {
			t.Fatal("refund after eviction must not recreate bucket")
		}
	})

	t.Run("refill 无穷速率与时钟回拨、极短 idle 回收", func(t *testing.T) {
		start := time.Now()
		inf := New(rate.Inf, 2, 2*time.Nanosecond)
		inf.nowFn = func() time.Time { return start }
		inf.Take("a")
		inf.nowFn = func() time.Time { return start.Add(10 * time.Nanosecond) }
		inf.Take("a")
		if got := inf.buckets["a"].tokens; got != 1 {
			t.Fatalf("Inf refill should reset to burst before consuming, got %v", got)
		}
		if got := retryAfter(0.9, rate.Limit(10)); got != 1 {
			t.Fatalf("retryAfter tiny wait=%d, want 1", got)
		}
		// Backward clock does not subtract tokens.
		l := New(rate.Limit(1), 2, 0)
		l.nowFn = func() time.Time { return start }
		l.Take("a")
		l.nowFn = func() time.Time { return start.Add(-time.Second) }
		l.Take("a")
		if got := l.buckets["a"].tokens; got != 0 {
			t.Fatalf("tokens after backward clock=%v, want 0", got)
		}
	})
}

func TestClientHostEdgeFallbacks(t *testing.T) {
	trusted := []netip.Prefix{
		netip.MustParsePrefix("127.0.0.1/32"),
		netip.MustParsePrefix("10.0.0.0/8"),
	}
	host := NewClientHost(trusted)

	cases := []struct {
		name   string
		remote string
		xff    string
		want   string
	}{
		{"非法对端地址返回 raw 键", "not-host-port", "198.51.100.1", "raw:not-host-port"},
		{"所有 XFF 跳均受信任时回退到最右可信跳", "127.0.0.1:80", "10.0.0.2, 10.0.0.3", "10.0.0.2"},
		{"可信跳左侧非法项时回退到可信跳", "127.0.0.1:80", "garbage, 10.0.0.4", "10.0.0.4"},
		{"经反代传递的 IPv6 按 /64 归并", "127.0.0.1:80", "2001:db8:abcd:1::99, 10.0.0.1", "2001:db8:abcd:1::/64"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := host(newRequest(tc.remote, tc.xff)); got != tc.want {
				t.Fatalf("got %q, want %q", got, tc.want)
			}
		})
	}
}

type errDeadlineRecorder struct {
	httptest.ResponseRecorder
	err error
}

func (e *errDeadlineRecorder) SetReadDeadline(time.Time) error { return e.err }

type errReadCloser struct{ err error }

func (e errReadCloser) Read([]byte) (int, error) { return 0, e.err }
func (e errReadCloser) Close() error             { return nil }

func TestBodyReadTimeoutErrorAndClosePaths(t *testing.T) {
	t.Run("idle 非正时不包装请求体", func(t *testing.T) {
		raw := errReadCloser{err: io.EOF}
		var got io.ReadCloser
		BodyReadTimeout(0, time.Minute)(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
			got = r.Body
		})).ServeHTTP(httptest.NewRecorder(), httptest.NewRequest(http.MethodPost, "/", raw))
		if got != raw {
			t.Fatal("expected original body when idle <= 0")
		}
	})

	t.Run("SetReadDeadline 返回 ErrNotSupported 时继续读取", func(t *testing.T) {
		rec := &errDeadlineRecorder{ResponseRecorder: *httptest.NewRecorder(), err: http.ErrNotSupported}
		var content string
		BodyReadTimeout(time.Second, time.Minute)(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
			b, err := io.ReadAll(r.Body)
			if err != nil {
				t.Errorf("unexpected read error: %v", err)
			}
			content = string(b)
		})).ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/", strings.NewReader("ok")))
		if content != "ok" {
			t.Fatalf("content=%q, want ok", content)
		}
	})

	t.Run("SetReadDeadline 返回其他错误时直接失败", func(t *testing.T) {
		boom := errors.New("deadline broken")
		rec := &errDeadlineRecorder{ResponseRecorder: *httptest.NewRecorder(), err: boom}
		var gotErr error
		BodyReadTimeout(time.Second, time.Minute)(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
			_, gotErr = r.Body.Read(make([]byte, 4))
		})).ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/", strings.NewReader("ok")))
		if !errors.Is(gotErr, boom) {
			t.Fatalf("got %v, want wrapped %v", gotErr, boom)
		}
	})

	t.Run("非超时读错与显式 Close 都会清除期限", func(t *testing.T) {
		rec := &deadlineRecorder{ResponseRecorder: *httptest.NewRecorder()}
		BodyReadTimeout(time.Second, time.Minute)(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
			_, _ = r.Body.Read(make([]byte, 4))
		})).ServeHTTP(rec, httptest.NewRequest(http.MethodPost, "/", errReadCloser{err: errors.New("conn reset")}))
		deadlines := rec.recorded()
		if len(deadlines) != 2 || !deadlines[1].IsZero() {
			t.Fatalf("expected clear deadline after read error, got %v", deadlines)
		}

		rec2 := &deadlineRecorder{ResponseRecorder: *httptest.NewRecorder()}
		BodyReadTimeout(time.Second, time.Minute)(http.HandlerFunc(func(_ http.ResponseWriter, r *http.Request) {
			_ = r.Body.Close()
			_ = r.Body.Close() // second clear hits settled early-return
		})).ServeHTTP(rec2, httptest.NewRequest(http.MethodPost, "/", strings.NewReader("abc")))
		deadlines2 := rec2.recorded()
		if len(deadlines2) != 1 || !deadlines2[0].IsZero() {
			t.Fatalf("expected single clear deadline on Close, got %v", deadlines2)
		}
	})
}

func TestSpoolEdgePaths(t *testing.T) {
	t.Run("limit=0 不限制大小且 Close 后 Reader 报错", func(t *testing.T) {
		rec := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodPut, "/v1/backups", bytes.NewReader([]byte("unlimited-body")))
		sp, err := SpoolBody(rec, req, 0)
		if err != nil {
			t.Fatalf("SpoolBody: %v", err)
		}
		if sp.Size != int64(len("unlimited-body")) {
			t.Fatalf("size=%d", sp.Size)
		}
		if err := sp.Close(); err != nil {
			t.Fatalf("Close: %v", err)
		}
		if _, err := sp.Reader(); err == nil {
			t.Fatal("expected Reader after Close to fail")
		}
	})

	t.Run("SpoolVerified 在临时目录无效时返回 500", func(t *testing.T) {
		t.Setenv("TMPDIR", "/no/such/zhixin/tmpdir-xyz")
		t.Setenv("TEMP", "/no/such/zhixin/tmpdir-xyz")
		t.Setenv("TMP", "/no/such/zhixin/tmpdir-xyz")
		rec := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodPut, "/v1/blobs/x", strings.NewReader("data"))
		sp, ok := SpoolVerified(rec, req, slog.New(slog.NewTextHandler(io.Discard, nil)), SpoolCheck{
			Limit: 100,
		})
		if ok || sp != nil {
			t.Fatal("expected SpoolVerified failure on invalid temp dir")
		}
		if rec.Code != http.StatusInternalServerError {
			t.Fatalf("status=%d, want 500", rec.Code)
		}
		assertProblemCode(t, rec, CodeInternal, "")
	})
}
