package server

import (
	"encoding/json"
	"net/http"
	"strings"
	"testing"
)

// TestLegalPages 核对两个公开协议页面的两种返回格式、缓存声明与未知路径的兜底：
// 应用内带 text/markdown 取原文，浏览器默认拿到完整页面，两者都允许缓存十分钟。
func TestLegalPages(t *testing.T) {
	h := newHarness(t, nil)
	pages := []struct {
		path     string
		title    string
		sentence string
		updated  string
	}{
		{"/legal/terms", "用户须知", "账号是可选的", legalUpdatedAt},
		{"/legal/privacy", "隐私政策", "知新本地优先", legalUpdatedAt},
	}
	for _, page := range pages {
		t.Run(page.title+"-markdown", func(t *testing.T) {
			resp := h.do(http.MethodGet, page.path, "", nil,
				map[string]string{"Accept": "text/markdown"})
			if resp.StatusCode != http.StatusOK {
				t.Fatalf("%s：%d，想要 200", page.path, resp.StatusCode)
			}
			if got := resp.Header.Get("Content-Type"); got != "text/markdown; charset=utf-8" {
				t.Fatalf("%s 的 Content-Type = %q", page.path, got)
			}
			if got := resp.Header.Get("Cache-Control"); got != "public, max-age=600" {
				t.Fatalf("%s 的 Cache-Control = %q，想要 public, max-age=600", page.path, got)
			}
			if got := resp.Header.Get("X-Content-Type-Options"); got != "nosniff" {
				t.Fatalf("%s 少了统一安全头，X-Content-Type-Options = %q", page.path, got)
			}
			body := string(testutilReadBody(t, resp))
			if !strings.HasPrefix(body, "# "+page.title+"\n") {
				t.Fatalf("%s 的正文开头不是一级标题：%q", page.path, firstLine(body))
			}
			for _, want := range []string{"最后更新：" + page.updated, page.sentence} {
				if !strings.Contains(body, want) {
					t.Fatalf("%s 的 Markdown 里缺少 %q", page.path, want)
				}
			}
		})

		t.Run(page.title+"-html", func(t *testing.T) {
			resp := h.do(http.MethodGet, page.path, "", nil, nil)
			if resp.StatusCode != http.StatusOK {
				t.Fatalf("%s：%d，想要 200", page.path, resp.StatusCode)
			}
			if got := resp.Header.Get("Content-Type"); got != "text/html; charset=utf-8" {
				t.Fatalf("%s 的 Content-Type = %q", page.path, got)
			}
			if got := resp.Header.Get("Cache-Control"); got != "public, max-age=600" {
				t.Fatalf("%s 的 Cache-Control = %q，想要 public, max-age=600", page.path, got)
			}
			body := string(testutilReadBody(t, resp))
			for _, want := range []string{
				"<!doctype html>",
				`<html lang="zh-CN">`,
				`<meta charset="utf-8">`,
				`<meta name="viewport"`,
				"<title>" + page.title + " · 知新</title>",
				"<style>",
				"<h1>" + page.title + "</h1>",
				page.sentence,
			} {
				if !strings.Contains(body, want) {
					t.Fatalf("%s 的 HTML 里缺少 %q", page.path, want)
				}
			}
			// 正文里的 Markdown 标题与表格分隔行不能原样漏进页面。
			for _, leftover := range []string{"\n# ", "|---"} {
				if strings.Contains(body, leftover) {
					t.Fatalf("%s 的 HTML 里残留 Markdown 标记 %q", page.path, leftover)
				}
			}
			if strings.Contains(body, "<script") {
				t.Fatalf("%s 的页面里不应出现脚本", page.path)
			}
		})
	}

	t.Run("未知路径", func(t *testing.T) {
		resp := h.do(http.MethodGet, "/legal/unknown", "", nil, nil)
		if resp.StatusCode != http.StatusNotFound {
			t.Fatalf("/legal/unknown：%d，想要 404", resp.StatusCode)
		}
		if ct := resp.Header.Get("Content-Type"); ct != "application/problem+json" {
			t.Fatalf("/legal/unknown 的 Content-Type = %q", ct)
		}
		var body problem
		if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
			t.Fatalf("解码 problem+json：%v", err)
		}
		if body.Code != "not_found" {
			t.Fatalf("/legal/unknown 的 code = %q，想要 not_found", body.Code)
		}
	})
}

func firstLine(text string) string {
	if i := strings.IndexByte(text, '\n'); i >= 0 {
		return text[:i]
	}
	return text
}
