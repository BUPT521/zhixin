// Package server wires configuration, stores and handlers into one http.Handler.
package server

import (
	"context"
	"crypto/rand"
	"errors"
	"log/slog"
	"net/http"
	"sync"
	"time"

	"github.com/BUPT521/zhixin/server/internal/admin"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/backup"
	"github.com/BUPT521/zhixin/server/internal/blobs"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/feedback"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/metrics"
	"github.com/BUPT521/zhixin/server/internal/nowpay"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/release"
	"github.com/BUPT521/zhixin/server/internal/retention"
	"github.com/BUPT521/zhixin/server/internal/speech"
	"github.com/BUPT521/zhixin/server/internal/store/pg"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

const (
	// SyncProtocolVersion 是服务端 Sync v2 同步协议版本（ADR-0125）。
	SyncProtocolVersion = 2
	// ClientSchemaVersion 是同步和备份要求的客户端结构版本。
	ClientSchemaVersion = syncsvc.ClientSchemaVersion
)

// RetentionStore 既写入活跃数据（公开上报与鉴权中间件），也读取管理后台的
// 留存视图。
type RetentionStore interface {
	retention.Store
	retention.SnapshotSource
}

// Stores groups the PostgreSQL and object storage dependencies.
type Stores struct {
	Transfers *pg.Store
	Auth      auth.Store
	Sync      syncsvc.Store
	Backups   backup.Store
	Blobs     blobs.Store
	Quota     llmproxy.QuotaStore
	payments  *nowpay.Handler
	// Catalog 保存管理后台配置的模型来源与路由（ADR-0029）。
	Catalog         llmproxy.Catalog
	Feedback        feedback.Repository
	Retention       RetentionStore
	Settings        admin.SettingStore
	ServiceSettings *admin.ServiceSettings
	// Objects 与备份、附件共用同一份对象存储，清除云端数据时按账号前缀兜底
	// 清理遗留对象。
	Objects objectstore.Store
	// DeleteAccount removes per-account data owned outside the auth store.
	// It runs once before the account row disappears.
	DeleteAccount auth.AccountDeleter
	// Ready reports whether external dependencies are reachable.
	Ready func(ctx context.Context) error
	// Metrics optionally records HTTP request counters, bytes, latency and
	// in-flight gauges via httpx.AccessLogWithObserver.
	Metrics *metrics.Registry
}

// ProductionStores assembles PostgreSQL, shared object storage and the payment
// handler. An enabled product always uses PostgreSQL for purchases and balances.
func ProductionStores(ctx context.Context, cfg config.Config, db *pg.Store, objects objectstore.Store, client *nowpay.Client, log *slog.Logger) (Stores, error) {
	if db == nil || objects == nil {
		return Stores{}, errors.New("production stores require PostgreSQL and object storage")
	}
	if (cfg.NowPay != nil) != (client != nil) {
		return Stores{}, errors.New("ZHIXIN_NOWPAY_PRODUCT_ID and the NowPay client must be configured together")
	}
	var payments *nowpay.Handler
	if cfg.NowPay != nil {
		checkCtx, cancel := context.WithTimeout(ctx, 8*time.Second)
		defer cancel()
		if err := db.CheckNowPaySchema(checkCtx); err != nil {
			return Stores{}, err
		}
		payments = nowpay.NewHandler(client, db, db, cfg.NowPay.CallbackURL, log, cfg.RateLimitKeys)
	} else {
		payments = nowpay.NewDisabledHandler(log, cfg.RateLimitKeys)
	}
	// PostgreSQL owns metadata, while backups and attachments share the object
	// store for their bytes. Account deletion must remove those objects too.
	blobStore := pg.NewBlobStore(db)
	return Stores{
		Transfers:     db,
		Auth:          db,
		Sync:          db,
		Backups:       db,
		Blobs:         blobStore,
		Quota:         db,
		payments:      payments,
		Catalog:       db,
		Feedback:      db,
		Retention:     db,
		Settings:      db,
		Objects:       objects,
		DeleteAccount: DeleteAccountData(db.DeleteUserObjects, blobStore.DeleteUser),
		Ready: func(ctx context.Context) error {
			if err := db.Ping(ctx); err != nil {
				return err
			}
			return objects.Ping(ctx)
		},
	}, nil
}

// DeleteAccountData 把各存储的账号清理合成一次操作：auth.Service 在删除账号行
// 之前调用它，任何一步失败都返回错误，整体可以重试。
func DeleteAccountData(deleters ...func(ctx context.Context, userID string) error) auth.AccountDeleter {
	return func(ctx context.Context, userID string) error {
		errs := make([]error, len(deleters))
		for i, delete := range deleters {
			errs[i] = delete(ctx, userID)
		}
		return errors.Join(errs...)
	}
}

// Build 组装服务，返回完整的处理器。ctx 用于随进程退出的周期任务：会话与
// 验证码的过期行、反馈保留期、备份与附件对象对账都在启动时先跑一次，之后按
// 各自周期重跑，进程退出时随 ctx 一起停止。
//
// 模型路由快照只在启动时读一次，之后由管理后台保存配置时整体换新（ADR-0029）；
// 直接改库或多实例部署的修改要经后台保存一次或重启本进程才会生效。
func Build(ctx context.Context, cfg config.Config, st Stores, log *slog.Logger) (http.Handler, error) {
	handler, _, err := BuildManaged(ctx, cfg, st, log)
	return handler, err
}

// BuildManaged 与 Build 相同，额外返回等待后台周期任务退出的函数：优雅停机时
// 应在取消 ctx 并结束 HTTP 服务后调用它，避免数据库连接池在清理任务执行中途关闭。
func BuildManaged(ctx context.Context, cfg config.Config, st Stores, log *slog.Logger) (http.Handler, func(context.Context) error, error) {
	return buildManagedWithMailer(ctx, cfg, st, log, false, nil)
}

// BuildModelSetup serves the management UI and API for initial setup and key
// repair. The command must serve this handler on a loopback listener.
func BuildModelSetup(ctx context.Context, cfg config.Config, st Stores, log *slog.Logger) (http.Handler, error) {
	if cfg.AdminToken == "" {
		return nil, errors.New("ZHIXIN_ADMIN_TOKEN is required for configure-models")
	}
	handler, _, err := buildManagedWithMailer(ctx, cfg, st, log, true, nil)
	if err != nil {
		return nil, err
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !admin.IsAdminPath(r) {
			http.NotFound(w, r)
			return
		}
		handler.ServeHTTP(w, r)
	}), nil
}

// assembly 只在装配期间共用配置、存储、日志和可信代理规则。每个入口单独创建限流器。
type assembly struct {
	cfg        *config.Config
	stores     Stores
	log        *slog.Logger
	clientHost func(*http.Request) string
}

func buildManagedWithMailer(ctx context.Context, cfg config.Config, st Stores, log *slog.Logger, setup bool, mailer auth.Mailer) (http.Handler, func(context.Context) error, error) {
	if cfg.NowPay != nil && cfg.DatabaseURL == "" {
		return nil, nil, errors.New("ZHIXIN_NOWPAY_PRODUCT_ID requires PostgreSQL")
	}
	if st.Transfers == nil {
		return nil, nil, errors.New("transfer accounting requires PostgreSQL")
	}
	startup, err := prepareStartup(ctx, cfg, st.Catalog, log, rand.Reader, setup)
	if err != nil {
		return nil, nil, err
	}
	if mailer != nil {
		startup.mailer = mailer
	}

	a := assembly{cfg: &cfg, stores: st, log: log, clientHost: httpx.NewClientHost(cfg.TrustedProxies)}
	files, err := a.files(setup)
	if err != nil {
		return nil, nil, err
	}
	accounts, accountHandler := a.accounts(ctx, startup)
	activity := retention.NewService(st.Retention, startup.telemetrySecret, cfg.Location)
	accounts.SetActivityRecorder(activity)
	accounts.SetAccountDataDeleter(files.accountDeleter(st.DeleteAccount))
	syncService := syncsvc.NewService(st.Sync, SyncProtocolVersion, ClientSchemaVersion).
		SetMaxPullBytes(cfg.SyncPullMaxBytes).
		SetAttachmentGrace(cfg.AttachmentOrphanGrace).
		SetLogger(log)
	feedbackService := feedback.NewService(st.Feedback)
	feedbackService.SetKeepDays(cfg.FeedbackKeepDays)
	proxy := a.modelProxy(startup.router, files.attachments)

	// 管理员注销账号和用户清除云端都要独占同一账号的写入，直至文件清理完成。
	operations := newCloudOperations(cfg.DatabaseURL != "")
	handlers := routes{
		auth: accountHandler,
		sync: syncsvc.NewHandler(syncService, log, syncsvc.MaxRequestBytes).
			SetMetrics(st.Metrics).SetEventStream(ctx.Done(), accounts),
		backups:       backup.NewHandler(files.backups, log),
		blobs:         files.handler,
		cloud:         files.purgeHandler(st, syncService, log),
		transferStats: files.limits.stats,
		llm:           proxy,
		speech:        speech.New(ctx, cfg.SpeechAPIKey, cfg.SpeechResourceID, cfg.LLM.RequireVerifiedContact, cfg.RateLimitKeys),
		payments:      st.payments,
		feedback:      a.feedbackHandler(feedbackService),
		retention:     a.retentionHandler(activity),
		release:       release.NewHandler(&release.Document{Manifest: cfg.ReleaseManifest, Releases: cfg.Releases}),
		llmAdmin:      llmproxy.NewAdmin(proxy, st.Catalog, startup.box, cfg.MaxJSONBytes),
		accounts: admin.NewAccountAdmin(st.Auth, st.Quota, st.Quota, st.Quota,
			operations.exclusiveAccount(accounts.DeleteAccountByID),
			cfg.LLM.DailyFreePoints, cfg.Location, log, cfg.MaxJSONBytes),
		feedbackAdmin:   admin.NewFeedbackAdmin(st.Feedback, log),
		retentionAdmin:  admin.NewRetentionAdmin(retention.NewReporter(st.Retention, cfg.Location), log),
		errorsAdmin:     admin.NewErrorsAdmin(startup.glitchTip, log),
		serviceSettings: st.ServiceSettings,
		settingsAdmin:   admin.NewSettingsAdmin(st.Settings, accounts, cfg.MaxJSONBytes, log),
		schemaVersion:   ClientSchemaVersion,
		ready:           cachedReadiness(ctx, st.Ready),
	}
	handler := a.httpHandler(handlers, accounts, operations, files)

	var jobs sync.WaitGroup
	if !setup {
		jobs.Go(func() { accounts.PruneLoop(ctx, st.Auth, log) })
		jobs.Go(func() { syncService.PruneLoop(ctx, log) })
		jobs.Go(func() { feedbackService.PruneLoop(ctx, log) })
		a.startFileJobs(ctx, &jobs, files)
	}
	return handler, waitForShutdown(&jobs, accountHandler.Wait), nil
}
