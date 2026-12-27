// Package ui 提供随服务端一起发布的管理后台页面和静态文件。
package ui

import (
	"embed"
	"net/http"
	"path"
)

//go:embed index.html mark.png *.css *.js
var assets embed.FS

// Register 为每个发布文件注册独立路由。管理接口继续由业务处理器接管。
func Register(mux *http.ServeMux, guard func(http.Handler) http.Handler) {
	mux.Handle("GET /admin", guard(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "/admin/", http.StatusMovedPermanently)
	})))
	entries, err := assets.ReadDir(".")
	if err != nil {
		panic(err)
	}
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		name := entry.Name()
		route := name
		if name == "index.html" {
			route = "{$}"
		}
		mux.Handle("GET /admin/"+route, guard(serve(name)))
	}
}

func serve(name string) http.HandlerFunc {
	body, err := assets.ReadFile(name)
	if err != nil {
		panic(err)
	}
	var contentType string
	switch path.Ext(name) {
	case ".html":
		contentType = "text/html; charset=utf-8"
	case ".css":
		contentType = "text/css; charset=utf-8"
	case ".js":
		contentType = "text/javascript; charset=utf-8"
	case ".png":
		contentType = "image/png"
	default:
		panic("unsupported admin asset: " + name)
	}
	return func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", contentType)
		w.Header().Set("Content-Security-Policy",
			"default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")

		_, _ = w.Write(body)
	}
}
