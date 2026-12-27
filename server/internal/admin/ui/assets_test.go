package ui

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestAssets(t *testing.T) {
	mux := http.NewServeMux()
	Register(mux, func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("X-Test-Guard", "active")
			next.ServeHTTP(w, r)
		})
	})
	request := func(route string) *httptest.ResponseRecorder {
		rec := httptest.NewRecorder()
		mux.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, route, nil))
		return rec
	}
	if r := request("/admin"); r.Code != http.StatusMovedPermanently || r.Header().Get("Location") != "/admin/" || r.Header().Get("X-Test-Guard") != "active" {
		t.Fatal("管理入口应通过中间件重定向到 /admin/")
	}
	expected := map[string]string{
		"/admin/":         "text/html; charset=utf-8",
		"/admin/mark.png": "image/png",
		"/admin/app.css":  "text/css; charset=utf-8",
		"/admin/app.js":   "text/javascript; charset=utf-8",
	}
	entries, err := assets.ReadDir(".")
	if err != nil {
		t.Fatal(err)
	}
	for _, item := range entries {
		name := item.Name()
		if strings.HasSuffix(name, ".js") {
			expected["/admin/"+name] = "text/javascript; charset=utf-8"
		}
		if strings.HasSuffix(name, ".css") {
			expected["/admin/"+name] = "text/css; charset=utf-8"
		}
	}
	for route, contentType := range expected {
		r := request(route)
		if r.Code != http.StatusOK || r.Body.Len() == 0 || r.Header().Get("Content-Type") != contentType {
			t.Errorf("%s: status=%d, type=%q, bytes=%d", route, r.Code, r.Header().Get("Content-Type"), r.Body.Len())
		}
		if r.Header().Get("X-Test-Guard") != "active" || !strings.Contains(r.Header().Get("Content-Security-Policy"), "default-src 'none'") {
			t.Errorf("%s: 缺少管理入口保护或内容安全策略", route)
		}
	}
	for _, route := range []string{"/admin/assets.go", "/admin/assets_test.go", "/admin/missing.js", "/admin/v1/session"} {
		if r := request(route); r.Code != http.StatusNotFound {
			t.Errorf("%s: 意外注册为静态文件", route)
		}
	}
}
