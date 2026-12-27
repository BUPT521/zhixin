// Package admin 是管理后台的入口：/admin/ 下的静态页面与 /admin/v1/ 管理接口
// 的令牌校验。管理接口的处理器在各业务包里。
//
// 管理令牌来自 ZHIXIN_ADMIN_TOKEN，为空时整个 /admin 返回 404，看不出后台是否
// 存在。令牌与账号体系无关：服务器只有一位管理员（docs/04 D7），单独的令牌
// 比在账号上加角色简单，也不会因为某个账号被盗而暴露后台。
package admin

import (
	"crypto/sha256"
	"crypto/subtle"
	"embed"
	"io/fs"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/BUPT521/zhixin/server/internal/httpx"
)

//go:embed ui
var uiFiles embed.FS

// Options 配置管理入口。
type Options struct {
	// Token 是管理令牌；为空时关闭后台。
	Token string
	// Limiter 限制令牌校验失败的次数，按来源地址计；nil 表示不限。
	Limiter *httpx.Limiter
	// ClientHost 取来源地址，与其余限流同一口径（ZHIXIN_TRUSTED_PROXIES）。
	ClientHost func(*http.Request) string
}

func requestPath(r *http.Request) string {
	_, path, matched := strings.Cut(r.Pattern, " ")
	if matched {
		return path
	}
	return r.URL.Path
}

// IsAdminRoute reports whether the request targets the management API.
func IsAdminRoute(r *http.Request) bool {
	path := requestPath(r)
	return path == "/admin/v1" || strings.HasPrefix(path, "/admin/v1/")
}

// IsAdminPath reports whether the request targets the management UI or API.
func IsAdminPath(r *http.Request) bool {
	path := requestPath(r)
	return path == "/admin" || strings.HasPrefix(path, "/admin/")
}

// Middleware 拦住 /admin 开头的请求：后台关闭时一律 404；/admin/v1/ 下的接口
// 要求 Authorization: Bearer <管理令牌>，凭据无效且来源超限时返回 429。页面本身不含
// 任何数据，不需要令牌，打开之后由页面向接口出示令牌。
func Middleware(opt Options) func(http.Handler) http.Handler {
	// 失败预算只影响错误令牌。另在校验前限制同一来源的总请求，容纳页面的并行加载。
	requests := httpx.New(20, 100, 15*time.Minute)
	want := sha256.Sum256([]byte(opt.Token))
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if !IsAdminPath(r) {
				next.ServeHTTP(w, r)
				return
			}
			if opt.Token == "" {
				httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
				return
			}
			w.Header().Set("Cache-Control", "no-store")
			w.Header().Set("X-Frame-Options", "DENY")
			w.Header().Set("X-Content-Type-Options", "nosniff")
			w.Header().Set("Referrer-Policy", "no-referrer")
			if IsAdminRoute(r) {
				tooMany := func(delay int64) {
					w.Header().Set("Retry-After", strconv.FormatInt(delay, 10))
					httpx.WriteProblem(w, r, http.StatusTooManyRequests, httpx.CodeRateLimited, "too many admin requests")
				}
				clientHost := opt.ClientHost
				if clientHost == nil {
					clientHost = httpx.RemoteHost
				}
				key := "admin:" + clientHost(r)
				if delay := requests.Take(key); delay > 0 {
					tooMany(delay)
					return
				}
				got, bearer := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
				sum := sha256.Sum256([]byte(got))
				if !bearer || got == "" || subtle.ConstantTimeCompare(sum[:], want[:]) != 1 {
					if opt.Limiter != nil {
						if delay := opt.Limiter.Take(key); delay > 0 {
							tooMany(delay)
							return
						}
					}
					w.Header().Set("WWW-Authenticate", `Bearer realm="zhixin-admin"`)
					httpx.WriteProblem(w, r, http.StatusUnauthorized, httpx.CodeUnauthorized, "admin token is missing or wrong")
					return
				}
			}
			next.ServeHTTP(w, r)
		})
	}
}

// RegisterUI 把后台页面挂到 mux 上。页面、脚本与样式都编进可执行文件，不依赖
// 外部 CDN，部署仍然只有一个文件。
func RegisterUI(mux *http.ServeMux, guard func(http.Handler) http.Handler) {
	sub, err := fs.Sub(uiFiles, "ui")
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
			w.Header().Set("Content-Security-Policy",
				"default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
			_, _ = w.Write(body)
		}
	}
	mux.Handle("GET /admin", guard(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "/admin/", http.StatusMovedPermanently)
	})))
	mux.Handle("GET /admin/{$}", guard(serve("index.html", "text/html; charset=utf-8")))
	for _, name := range []string{
		"app.js", "icons.js", "shared.js", "overview.js", "catalog.js", "key-usage.js", "statistics.js",
		"accounts.js", "retention.js", "feedback.js", "settings.js", "errors.js",
	} {
		mux.Handle("GET /admin/"+name, guard(serve(name, "text/javascript; charset=utf-8")))
	}
	for _, name := range []string{"app.css", "workspace.css"} {
		mux.Handle("GET /admin/"+name, guard(serve(name, "text/css; charset=utf-8")))
	}
	mux.Handle("GET /admin/mark.png", guard(serve("mark.png", "image/png")))
}
