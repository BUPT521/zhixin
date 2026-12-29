package server

import (
	"encoding/json"
	"net/http"
	"strings"
	"testing"
)

func TestHomePage(t *testing.T) {
	h := newHarness(t, nil)

	t.Run("根路径", func(t *testing.T) {
		resp := h.do(http.MethodGet, "/", "", nil, nil)
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("/：%d，想要 200", resp.StatusCode)
		}
		if got := resp.Header.Get("Content-Type"); got != "text/html; charset=utf-8" {
			t.Fatalf("/ 的 Content-Type = %q", got)
		}
		if got := resp.Header.Get("Cache-Control"); got != "public, max-age=600" {
			t.Fatalf("/ 的 Cache-Control = %q，想要 public, max-age=600", got)
		}
		if got := resp.Header.Get("X-Content-Type-Options"); got != "nosniff" {
			t.Fatalf("/ 少了统一安全头，X-Content-Type-Options = %q", got)
		}
		body := string(testutilReadBody(t, resp))
		for _, want := range []string{"<!doctype html>", `<html lang="zh-CN">`, "知新", `href="/legal/terms"`, `href="/legal/privacy"`, "/v1/app/releases", "对话 Token 折算表", "500,000 Token", "每日免费额度仅供知新应用内调用"} {
			if !strings.Contains(body, want) {
				t.Fatalf("/ 的 HTML 里缺少 %q", want)
			}
		}
		// 页面只能用内联资源：外链的脚本、样式与字体在国内网络下可能打不开。
		for _, banned := range []string{`<script src=`, `<link rel="stylesheet"`, "@import", "fonts.googleapis"} {
			if strings.Contains(body, banned) {
				t.Fatalf("/ 的页面引用了外部资源 %q", banned)
			}
		}
	})

	t.Run("HEAD 不带正文", func(t *testing.T) {
		resp := h.do(http.MethodHead, "/", "", nil, nil)
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("HEAD /：%d，想要 200", resp.StatusCode)
		}
		if body := testutilReadBody(t, resp); len(body) != 0 {
			t.Fatalf("HEAD / 返回了 %d 字节正文", len(body))
		}
	})

	t.Run("子路径与其他方法仍是 404", func(t *testing.T) {
		for _, c := range []struct{ method, path string }{
			{http.MethodGet, "/index.html"},
			{http.MethodGet, "/nope"},
			{http.MethodPost, "/"},
		} {
			resp := h.do(c.method, c.path, "", nil, nil)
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
