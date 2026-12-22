package admin

import (
	"net/http"
	"net/http/httptest"
	"testing"
)

// TestMiddlewareClosedAndHeaders 覆盖后台关闭与响应头：令牌为空时整个 /admin
// 一律 404；开启时无论成功失败都带禁止缓存与禁止嵌入的响应头。
func TestMiddlewareClosedAndHeaders(t *testing.T) {
	closed := Middleware(Options{})(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusTeapot)
	}))
	for _, path := range []string{"/admin", "/admin/", "/admin/v1/models"} {
		rec := httptest.NewRecorder()
		closed.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, path, nil))
		if rec.Code != http.StatusNotFound || problemCodeOf(t, rec) != "not_found" {
			t.Fatalf("%s：后台关闭时应回 404 not_found，得到 %d %s", path, rec.Code, rec.Body.String())
		}
	}

	// 不配置限流与来源地址时，凭据缺失仍回 401，并给出后台的域名与安全头。
	next := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusTeapot) })
	open := Middleware(Options{Token: "t0123456789abcdef0123456789abcdef"})(next)
	rec := httptest.NewRecorder()
	open.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/models", nil))
	if rec.Code != http.StatusUnauthorized || problemCodeOf(t, rec) != "unauthorized" {
		t.Fatalf("缺令牌应回 401 unauthorized，得到 %d %s", rec.Code, rec.Body.String())
	}
	if got := rec.Header().Get("WWW-Authenticate"); got != `Bearer realm="zhixin-admin"` {
		t.Fatalf("WWW-Authenticate 不对：%q", got)
	}
	for header, want := range map[string]string{
		"Cache-Control":          "no-store",
		"X-Frame-Options":        "DENY",
		"X-Content-Type-Options": "nosniff",
		"Referrer-Policy":        "no-referrer",
	} {
		if got := rec.Header().Get(header); got != want {
			t.Fatalf("%s = %q，应为 %q", header, got, want)
		}
	}

	// 正确令牌放行，并且页面路径不需要令牌。
	for _, path := range []string{"/admin/v1/models", "/admin/"} {
		req := httptest.NewRequest(http.MethodGet, path, nil)
		req.Header.Set("Authorization", "Bearer t0123456789abcdef0123456789abcdef")
		rec = httptest.NewRecorder()
		open.ServeHTTP(rec, req)
		if rec.Code != http.StatusTeapot {
			t.Fatalf("%s：应放行到处理器，得到 %d", path, rec.Code)
		}
	}
}
