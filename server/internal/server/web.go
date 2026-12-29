package server

import (
	"embed"
	"io/fs"
	"net/http"
)

//go:embed web/index.html web/app.css web/app.js
var webFiles embed.FS

// webCSP 禁用内联脚本、内联样式与外部资源，所有交互逻辑与样式都由同源静态文件提供。
const webCSP = "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"

// registerWeb 挂载 /web/ 网页端页面与静态资源。页面不含任何账号数据，所有数据都在
// 浏览器登录后通过既有 /v1/* 接口读取；响应保持默认的 Cache-Control: no-store，
// 确保发版后刷新即可拿到新页面。
func registerWeb(mux *http.ServeMux) {
	sub, err := fs.Sub(webFiles, "web")
	if err != nil {
		panic(err)
	}
	serve := func(name, contentType string) http.HandlerFunc {
		body, err := fs.ReadFile(sub, name)
		if err != nil {
			panic(err)
		}
		return func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Type", contentType)
			w.Header().Set("X-Frame-Options", "DENY")
			w.Header().Set("Referrer-Policy", "no-referrer")
			w.Header().Set("Content-Security-Policy", webCSP)
			w.WriteHeader(http.StatusOK)
			if r.Method == http.MethodHead {
				return
			}
			_, _ = w.Write(body)
		}
	}
	mux.HandleFunc("GET /web", func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "/web/", http.StatusMovedPermanently)
	})
	mux.HandleFunc("GET /web/{$}", serve("index.html", "text/html; charset=utf-8"))
	mux.HandleFunc("GET /web/app.css", serve("app.css", "text/css; charset=utf-8"))
	mux.HandleFunc("GET /web/app.js", serve("app.js", "text/javascript; charset=utf-8"))
}
