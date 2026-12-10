package server

import (
	"html"
	"io"
	"net/http"
	"strings"

	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/legal"
)

// legalCacheSeconds 是两个协议页面的缓存时长。正文随二进制发布，同一版本的
// 响应对所有调用者都相同，十分钟的缓存省掉客户端每次启动的往返，发版之后也能
// 很快拿到新正文。
const legalCacheSeconds = 600

// registerLegal 把用户须知与隐私政策挂在 mux 上，不经过生成的路由与鉴权
// 中间件。这两个页面公开、没有账号数据，客户端首次启动与设置页会直接请求；
// 路径之外（包括 /legal/ 下的未知路径与非 GET 请求）仍由兜底 404 处理。
func registerLegal(mux *http.ServeMux) {
	mux.HandleFunc("GET /legal/terms", serveLegal(legal.Terms))
	mux.HandleFunc("GET /legal/privacy", serveLegal(legal.Privacy))
}

// serveLegal 按 Accept 返回同一条正文的两种格式：应用内带 text/markdown 取原文
// 自己渲染，浏览器默认得到完整页面。
func serveLegal(document func() legal.Document) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		doc := document()
		// 可缓存要在写响应头之前声明：SecurityHeaders 默认 no-store，只有明确
		// 调用过 Cacheable 的响应才保留 public, max-age。
		httpx.Cacheable(w, legalCacheSeconds)
		// 同一路径按 Accept 返回两种内容，共享缓存必须按 Accept 分开存放。
		w.Header().Set("Vary", "Accept")
		if acceptsMarkdown(r) {
			w.Header().Set("Content-Type", "text/markdown; charset=utf-8")
			w.WriteHeader(http.StatusOK)
			_, _ = io.WriteString(w, doc.Markdown)
			return
		}
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.WriteHeader(http.StatusOK)
		_, _ = io.WriteString(w, legalPage(doc))
	}
}

// acceptsMarkdown 判断客户端是否明确要 Markdown：只比较媒体类型本身，忽略
// q 值与其它参数；Accept 里没有它（浏览器通常发 */*）时按 HTML 处理。
func acceptsMarkdown(r *http.Request) bool {
	for _, value := range r.Header.Values("Accept") {
		for _, part := range strings.Split(value, ",") {
			mediaType, _, _ := strings.Cut(part, ";")
			if strings.EqualFold(strings.TrimSpace(mediaType), "text/markdown") {
				return true
			}
		}
	}
	return false
}

// legalPage 把正文片段套进完整页面。样式内联、不引用外部资源与脚本：这两个
// 页面会在浏览器里直接打开，也会被应用内的 WebView 加载，少一次请求就少一处
// 打不开的地方。
func legalPage(doc legal.Document) string {
	return legalPageHead + html.EscapeString(doc.Title) + legalPageStyle + doc.HTML() + legalPageTail
}

const legalPageHead = `<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>`

const legalPageStyle = ` · 知新</title>
<style>
main { max-width: 46rem; margin: 0 auto; padding: 2rem 1.25rem 4rem; }
body { margin: 0; background: #fff; color: #1f2329;
	font: 16px/1.75 -apple-system, "Segoe UI", "PingFang SC", "Microsoft YaHei", sans-serif; }
h1 { font-size: 1.6rem; margin: 0 0 1rem; }
h2 { font-size: 1.2rem; margin: 2rem 0 0.75rem; }
p, li { margin: 0 0 0.75rem; }
ul, ol { padding-left: 1.5rem; }
table { width: 100%; margin: 1rem 0; border-collapse: collapse; font-size: 0.92rem; }
th, td { padding: 0.5rem 0.6rem; border: 1px solid #d0d5dd; text-align: left; vertical-align: top; }
th { background: #f5f6f8; }
blockquote { margin: 1rem 0; padding: 0.25rem 1rem; border-left: 3px solid #d0d5dd; color: #4a5058; }
code { padding: 0.1rem 0.3rem; border-radius: 3px; background: #f5f6f8;
	font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; }
hr { margin: 1.5rem 0; border: 0; border-top: 1px solid #d0d5dd; }
a { color: #1a5fb4; }
</style>
</head>
<body>
<main>
`

const legalPageTail = `</main>
</body>
</html>
`
