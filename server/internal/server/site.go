package server

import (
	_ "embed"
	"net/http"

	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// homePage 是站点根路径的介绍页，单文件、样式与脚本内联、不引用外部资源，
// 随二进制发布，取舍见 ADR-0160。
//
//go:embed site/index.html
var homePage []byte

// homeCacheSeconds 与协议页相同：同一版本的页面对所有访客相同，发版之后十分钟
// 内都能拿到新页面。
const homeCacheSeconds = legalCacheSeconds

// registerHome 只接管根路径本身；"/{$}" 不匹配任何子路径，其余未知路径仍落到
// 兜底的 problem 404。GET 模式同时匹配 HEAD。
func registerHome(mux *http.ServeMux) {
	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, r *http.Request) {
		httpx.Cacheable(w, homeCacheSeconds)
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.WriteHeader(http.StatusOK)
		if r.Method == http.MethodHead {
			return
		}
		_, _ = w.Write(homePage)
	})
}
