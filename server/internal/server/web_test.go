package server

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/httpx"
)

func noRedirectDo(t *testing.T, baseURL string) func(method, path string) *http.Response {
	t.Helper()
	client := &http.Client{
		CheckRedirect: func(*http.Request, []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	return func(method, path string) *http.Response {
		t.Helper()
		req, err := http.NewRequest(method, baseURL+path, nil)
		if err != nil {
			t.Fatalf("new request %s %s: %v", method, path, err)
		}
		resp, err := client.Do(req)
		if err != nil {
			t.Fatalf("%s %s: %v", method, path, err)
		}
		t.Cleanup(func() { _ = resp.Body.Close() })
		return resp
	}
}

func TestWebPortalRoutes(t *testing.T) {
	mux := http.NewServeMux()
	registerHome(mux)
	registerWeb(mux)
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
	})
	ts := httptest.NewServer(httpx.SecurityHeaders(mux))
	defer ts.Close()
	do := noRedirectDo(t, ts.URL)
	assertWebPortal(t, do)
	homeResp := do(http.MethodGet, "/")
	if homeResp.StatusCode != http.StatusOK {
		t.Fatalf("GET /：%d，想要 200", homeResp.StatusCode)
	}
	homeBody := string(testutilReadBody(t, homeResp))
	for _, banned := range []string{"/developer", "/web"} {
		if strings.Contains(homeBody, banned) {
			t.Fatalf("首页不应包含网页端入口 %q", banned)
		}
	}
}

func TestWebPortal(t *testing.T) {
	h := newHarness(t, nil)
	assertWebPortal(t, noRedirectDo(t, h.srv.URL))
}

func assertWebPortal(t *testing.T, do func(method, path string) *http.Response) {
	t.Helper()

	t.Run("无斜杠路径重定向", func(t *testing.T) {
		resp := do(http.MethodGet, "/developer")
		if resp.StatusCode != http.StatusMovedPermanently {
			t.Fatalf("GET /developer：%d，想要 301", resp.StatusCode)
		}
		if got := resp.Header.Get("Location"); got != "/developer/" {
			t.Fatalf("GET /developer Location = %q，想要 /developer/", got)
		}
	})

	t.Run("主页面与安全响应头", func(t *testing.T) {
		resp := do(http.MethodGet, "/developer/")
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("GET /developer/：%d，想要 200", resp.StatusCode)
		}
		assertWebSecurityHeaders(t, resp, "text/html; charset=utf-8")
		body := string(testutilReadBody(t, resp))
		for _, want := range []string{
			"<!doctype html>",
			`<html lang="zh-CN">`,
			`href="/developer/app.css"`,
			`src="/developer/app.js"`,
			`href="/legal/terms"`,
			`href="/legal/privacy"`,
			"form-login-password",
			"form-login-code",
			"form-register",
			"form-reset",
			"quota-view",
			"purchase-options",
			"auth-pricing-title",
			"endpoints-list",
			"api-keys-title",
			"key-create-panel",
			"key-created-panel",
			"pricing-body",
			"token-table-section",
			"500,000 Token",
			"每日免费额度仅供知新应用内调用",
			"1 积分 = 10,000 基准输入 Token",
			"萤火 5 元 1,000 分",
		} {
			if !strings.Contains(body, want) {
				t.Fatalf("/developer/ HTML 缺少 %q", want)
			}
		}
		// 严格 CSP 禁用内联脚本、内联样式与外链资源。
		withoutSVGNS := strings.ReplaceAll(body, "http://www.w3.org/2000/svg", "")
		for _, banned := range []string{"<style", " style=", "http://", "https://", "cdn."} {
			if strings.Contains(withoutSVGNS, banned) {
				t.Fatalf("/developer/ HTML 包含不允许的内容 %q", banned)
			}
		}
	})

	t.Run("静态样式与脚本", func(t *testing.T) {
		cases := []struct {
			path string
			ct   string
		}{
			{"/developer/app.css", "text/css; charset=utf-8"},
			{"/developer/app.js", "text/javascript; charset=utf-8"},
		}
		for _, c := range cases {
			resp := do(http.MethodGet, c.path)
			if resp.StatusCode != http.StatusOK {
				t.Fatalf("GET %s：%d，想要 200", c.path, resp.StatusCode)
			}
			assertWebSecurityHeaders(t, resp, c.ct)
			body := testutilReadBody(t, resp)
			if len(body) == 0 {
				t.Fatalf("GET %s 返回空内容", c.path)
			}
		}
	})

	t.Run("HEAD 不带正文", func(t *testing.T) {
		resp := do(http.MethodHead, "/developer/")
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("HEAD /developer/：%d，想要 200", resp.StatusCode)
		}
		if body := testutilReadBody(t, resp); len(body) != 0 {
			t.Fatalf("HEAD /developer/ 返回了 %d 字节正文", len(body))
		}
	})

	t.Run("未注册子路径、旧路径与其他方法拒绝", func(t *testing.T) {
		for _, c := range []struct{ method, path string }{
			{http.MethodGet, "/web"},
			{http.MethodGet, "/web/"},
			{http.MethodGet, "/developer/index.html"},
			{http.MethodGet, "/developer/app.test.mjs"},
			{http.MethodGet, "/developer/unknown"},
			{http.MethodPost, "/developer/"},
		} {
			resp := do(c.method, c.path)
			if resp.StatusCode != http.StatusNotFound && resp.StatusCode != http.StatusMethodNotAllowed {
				t.Fatalf("%s %s：%d，想要 404 或 405", c.method, c.path, resp.StatusCode)
			}
			if c.method == http.MethodGet {
				var body problem
				if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
					t.Fatalf("%s 解码 problem+json：%v", c.path, err)
				}
				if body.Code != "not_found" {
					t.Fatalf("%s 的 code = %q，想要 not_found", c.path, body.Code)
				}
			}
		}
	})
}

func assertWebSecurityHeaders(t *testing.T, resp *http.Response, wantCT string) {
	t.Helper()
	if got := resp.Header.Get("Content-Type"); got != wantCT {
		t.Fatalf("Content-Type = %q，想要 %q", got, wantCT)
	}
	if got := resp.Header.Get("Cache-Control"); got != "no-store" {
		t.Fatalf("Cache-Control = %q，想要 no-store", got)
	}
	if got := resp.Header.Get("X-Content-Type-Options"); got != "nosniff" {
		t.Fatalf("X-Content-Type-Options = %q，想要 nosniff", got)
	}
	if got := resp.Header.Get("X-Frame-Options"); got != "DENY" {
		t.Fatalf("X-Frame-Options = %q，想要 DENY", got)
	}
	if got := resp.Header.Get("Content-Security-Policy"); got != webCSP {
		t.Fatalf("Content-Security-Policy = %q，想要 %q", got, webCSP)
	}
}
