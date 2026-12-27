package admin

import (
	"net/http"
	"net/http/httptest"
	"testing"
	"testing/synctest"
	"time"

	"golang.org/x/time/rate"

	"github.com/BUPT521/zhixin/server/internal/httpx"
)

func TestMiddlewareGuardsOnlyAdminPaths(t *testing.T) {
	ok := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusTeapot) })
	h := Middleware(Options{
		Token:      "t0123456789abcdef0123456789abcdef",
		Limiter:    httpx.New(rate.Limit(0.001), 1, 0),
		ClientHost: httpx.RemoteHost,
	})(ok)
	do := func(path, token string) int {
		req := httptest.NewRequest(http.MethodGet, path, nil)
		if token != "" {
			req.Header.Set("Authorization", "Bearer "+token)
		}
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)
		return rec.Code
	}
	if code := do("/v1/me", ""); code != http.StatusTeapot {
		t.Fatalf("非后台路径应放行：%d", code)
	}
	if code := do("/administrator", ""); code != http.StatusTeapot {
		t.Fatalf("只拦 /admin 与 /admin/ 开头：%d", code)
	}
	if code := do("/admin/", ""); code != http.StatusTeapot {
		t.Fatalf("页面不需要令牌：%d", code)
	}
	if code := do("/admin/v1/models", "t0123456789abcdef0123456789abcdef"); code != http.StatusTeapot {
		t.Fatalf("正确令牌应放行：%d", code)
	}
	if code := do("/admin/v1", ""); code != http.StatusUnauthorized {
		t.Fatalf("缺令牌应 401：%d", code)
	}
	if code := do("/admin/v1/models", "nope"); code != http.StatusTooManyRequests {
		t.Fatalf("桶容量 1，第二次失败应 429：%d", code)
	}
	if code := do("/admin/v1/models", "t0123456789abcdef0123456789abcdef"); code != http.StatusTeapot {
		t.Fatalf("失败预算不应挡住正确令牌：%d", code)
	}
	if code := do("/admin/", ""); code != http.StatusTeapot {
		t.Fatalf("页面本身不受限流影响：%d", code)
	}
}

func TestIsAdminRouteUsesMatchedPath(t *testing.T) {
	for pattern, want := range map[string]bool{
		"GET /admin/v1":        true,
		"GET /admin/v1/models": true,
		"GET /admin/v10":       false,
		"GET /admin/":          false,
	} {
		r := httptest.NewRequest(http.MethodGet, "/different-path", nil)
		r.Pattern = pattern
		if got := IsAdminRoute(r); got != want {
			t.Errorf("%s: got %v, want %v", pattern, got, want)
		}
	}
}

func TestRegisterUIServesAllAssets(t *testing.T) {
	mux := http.NewServeMux()
	RegisterUI(mux, func(next http.Handler) http.Handler { return next })

	rec := httptest.NewRecorder()
	mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/admin", nil))
	if rec.Code != http.StatusMovedPermanently || rec.Header().Get("Location") != "/admin/" {
		t.Fatalf("/admin 应永久重定向到 /admin/：code=%d location=%q", rec.Code, rec.Header().Get("Location"))
	}

	assets := map[string]string{
		"/admin/":              "text/html; charset=utf-8",
		"/admin/app.css":       "text/css; charset=utf-8",
		"/admin/workspace.css": "text/css; charset=utf-8",
		"/admin/mark.png":      "image/png",
		"/admin/app.js":        "text/javascript; charset=utf-8",
		"/admin/overview.js":   "text/javascript; charset=utf-8",
		"/admin/icons.js":      "text/javascript; charset=utf-8",
		"/admin/shared.js":     "text/javascript; charset=utf-8",
		"/admin/catalog.js":    "text/javascript; charset=utf-8",
		"/admin/statistics.js": "text/javascript; charset=utf-8",
		"/admin/key-usage.js":  "text/javascript; charset=utf-8",
		"/admin/accounts.js":   "text/javascript; charset=utf-8",
		"/admin/retention.js":  "text/javascript; charset=utf-8",
		"/admin/feedback.js":   "text/javascript; charset=utf-8",
		"/admin/settings.js":   "text/javascript; charset=utf-8",
		"/admin/errors.js":     "text/javascript; charset=utf-8",
	}
	for path, wantType := range assets {
		r := httptest.NewRecorder()
		mux.ServeHTTP(r, httptest.NewRequest(http.MethodGet, path, nil))
		if r.Code != http.StatusOK {
			t.Fatalf("%s: got %d, want 200", path, r.Code)
		}
		if got := r.Header().Get("Content-Type"); got != wantType {
			t.Errorf("%s: Content-Type = %q, want %q", path, got, wantType)
		}
		if csp := r.Header().Get("Content-Security-Policy"); csp == "" {
			t.Errorf("%s: 缺少 Content-Security-Policy", path)
		}
		if r.Body.Len() == 0 {
			t.Errorf("%s: 响应体为空", path)
		}
	}
}

func TestAdminRequestLimitBeforeAuthentication(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		h := Middleware(Options{Token: "test-token"})(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(204) }))
		call := func(header string) int {
			r := httptest.NewRequest("GET", "/admin/v1/models", nil)
			r.Header.Set("Authorization", header)
			w := httptest.NewRecorder()
			h.ServeHTTP(w, r)
			return w.Code
		}
		if got := call("test-token"); got != 401 {
			t.Fatalf("missing Bearer: %d", got)
		}
		for range 99 {
			if got := call(""); got != 401 {
				t.Fatalf("before limit: %d", got)
			}
		}
		if got := call("Bearer test-token"); got != 429 {
			t.Fatalf("total limit: %d", got)
		}
		time.Sleep(time.Second)
		if got := call("Bearer test-token"); got != 204 {
			t.Fatalf("after refill: %d", got)
		}
	})
}
