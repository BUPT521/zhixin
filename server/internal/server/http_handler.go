package server

import (
	"net/http"
	"slices"

	"github.com/BUPT521/zhixin/server/internal/admin"
	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/routepolicy"
)

// 公开页面不经过生成的 API 处理器，后台页面与管理接口共用管理令牌的开关。
func (a *assembly) httpHandler(handlers routes, accounts *auth.Service, operations *cloudOps, files *fileServices) http.Handler {
	cfg := a.cfg
	adminGuard := admin.Middleware(admin.Options{
		Token:      cfg.AdminToken,
		Limiter:    a.limiter(cfg.AdminRatePerSecond, cfg.AdminBurst),
		ClientHost: a.clientHost,
	})
	mux := http.NewServeMux()
	registerLegal(mux)
	registerHome(mux)
	admin.RegisterUI(mux, adminGuard)
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
	})

	// 按请求到达的顺序列出。先鉴权再占用账号额度，未验证和清除中的写入
	// 也占用请求次数。互斥检查通过后才占用临时空间和同步并发槽。
	middlewares := []api.MiddlewareFunc{
		httpx.RecordPattern,
		routeGuard(auth.Middleware(accounts, a.log), adminGuard),
		uploadLimitsByOperation(uploadLimiters{
			regular:  a.limiter(cfg.UploadRatePerSecond, cfg.UploadBurst),
			syncPush: a.limiter(8, 32),
			blobs:    a.limiter(4, 16),
			chunks:   a.limiter(16, 64),
		}),
		transferLimits(a.stores.Transfers, files.limits, a.clientHost),
		operations.middleware,
		temporaryUploadBudget(files.uploads.TempBudget(), cfg.MaxBackupBytes, cfg.MaxAttachmentBytes),
		syncConcurrency(cfg.SyncMaxConcurrent),
		cachePublic,
	}
	// oapi-codegen 从内向外装配，最后一个中间件最先执行。
	slices.Reverse(middlewares)
	api.HandlerWithOptions(handlers, api.StdHTTPServerOptions{
		BaseRouter:  mux,
		Middlewares: middlewares,
		ErrorHandlerFunc: func(w http.ResponseWriter, r *http.Request, err error) {
			// 参数绑定在生成的中间件链之前。管理接口即使参数有误也先校验管理令牌。
			if admin.IsAdminRoute(r) {
				adminGuard(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
					httpx.BindingErrorHandler(w, r, err)
				})).ServeHTTP(w, r)
				return
			}
			httpx.BindingErrorHandler(w, r, err)
		},
	})

	// 请求编号、日志和安全响应头覆盖所有入口，包括未匹配路径与异常响应。
	return httpx.Chain(mux,
		httpx.RequestID,
		httpx.AccessLogWithObserver(a.log, a.stores.Metrics),
		httpx.SecurityHeaders,
		httpx.Gzip,
		httpx.Recover(a.log),
		httpx.BodyReadTimeout(cfg.BodyIdleTimeout, cfg.BodyTotalTimeout),
	)
}

func routeGuard(account, management api.MiddlewareFunc) api.MiddlewareFunc {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			guard := account
			if admin.IsAdminRoute(r) {
				guard = management
			}
			guard(next).ServeHTTP(w, r)
		})
	}
}

// 只有实际进入处理器的公开响应才允许覆盖默认的 no-store。
func cachePublic(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if seconds, ok := routepolicy.CacheSeconds(r.Pattern); ok {
			httpx.Cacheable(w, seconds)
		}
		next.ServeHTTP(w, r)
	})
}
