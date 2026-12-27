// Package server wires configuration, stores and handlers into one http.Handler.
package server

import (
	"context"
	"crypto/rand"
	"errors"
	"log/slog"
	"net/http"
	"strings"
	"sync"
	"time"

	"golang.org/x/time/rate"

	"github.com/BUPT521/zhixin/server/internal/admin"
	adminui "github.com/BUPT521/zhixin/server/internal/admin/ui"
	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/backup"
	"github.com/BUPT521/zhixin/server/internal/blobs"
	"github.com/BUPT521/zhixin/server/internal/cloudpurge"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/feedback"
	"github.com/BUPT521/zhixin/server/internal/glitchtip"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/metrics"
	"github.com/BUPT521/zhixin/server/internal/nowpay"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/periodic"
	"github.com/BUPT521/zhixin/server/internal/release"
	"github.com/BUPT521/zhixin/server/internal/retention"
	"github.com/BUPT521/zhixin/server/internal/routepolicy"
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

// attachmentRowPruneInterval 是核对“附件索引行在、对象存储里没有字节”的周期。
// 这类行只在一次上传中断时留下一两条，六小时一轮足够，也让对象存储指错桶时
// 的误判落不到太多行上。
const attachmentRowPruneInterval = 6 * time.Hour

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
	handler, _, err := buildManagedWithMailer(ctx, cfg, st, log, false, nil)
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

func build(ctx context.Context, cfg config.Config, st Stores, log *slog.Logger, setup bool) (http.Handler, error) {
	handler, _, err := buildManagedWithMailer(ctx, cfg, st, log, setup, nil)
	return handler, err
}

// buildWithMailer 与 build 相同，另外允许调用方替换发信通道：邮件内容由它自己
// 收下，注册需要邮箱验证码的用例据此取回验证码。传 nil 时用配置装配出来的发信器。
func buildWithMailer(ctx context.Context, cfg config.Config, st Stores, log *slog.Logger, setup bool, mailer auth.Mailer) (http.Handler, error) {
	handler, _, err := buildManagedWithMailer(ctx, cfg, st, log, setup, mailer)
	return handler, err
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
	mux := http.NewServeMux()

	authSvc := auth.NewService(st.Auth, cfg.AccessTTL, cfg.RefreshTTL)
	// Argon2 并发受内存预算约束；会话数有上限；重放事件只记 user_id、session_id
	// 与 request_id，不含令牌。
	authSvc.SetPasswordBudget(cfg.Argon2MemoryBudgetMiB)
	authSvc.SetMaxSessions(cfg.MaxSessionsPerUser)
	// 内测期间注册只接受配置的邮箱后缀（ADR-0085）；空清单表示不限制，装配处
	// 不再额外判断，服务层按清单精确匹配。
	domains := cfg.RegisterEmailDomains
	if st.Settings != nil {
		if raw, ok, err := st.Settings.GetSetting(ctx, admin.SettingRegisterEmailDomains); err != nil {
			log.Warn("load register_email_domains from settings", slog.String("error", err.Error()))
		} else if ok {
			if parsed, parseErr := config.ParseRegisterEmailDomains(raw); parseErr != nil {
				log.Warn("invalid register_email_domains in settings; keeping env fallback", slog.String("error", parseErr.Error()))
			} else {
				domains = parsed
			}
		}
	}
	authSvc.SetRegisterEmailDomains(domains)
	if len(domains) > 0 {
		log.Info("registration is limited to email domains",
			slog.String("domains", strings.Join(domains, ",")))
	}
	authSvc.SetSecurityLog(log)

	// 路由由 api/openapi.yaml 生成：路径、方法与路径参数由生成代码约束，改了契约
	// 而这里没跟上时编译失败（ADR-0015 第 4 条）。
	//
	// 每个进程内限流器都带桶数量上限（cfg.RateLimitKeys）：按来源地址分桶的表
	// 本来会随不同地址无限增长，到上限之后先清理空闲桶、再淘汰最久未用的键。
	// 速率非正表示关闭，newLimiter 返回 nil，中间件与处理器按“一律放行”处理。
	byAddr := newLimiter(cfg.AuthRatePerSecond, cfg.AuthBurst, cfg.RateLimitKeys)
	loginFails := newLimiter(cfg.LoginFailRatePerSecond, cfg.LoginFailBurst, cfg.RateLimitKeys)
	refreshLimits := newLimiter(cfg.RefreshRatePerSecond, cfg.RefreshBurst, cfg.RateLimitKeys)
	uploadLimits := newLimiter(cfg.UploadRatePerSecond, cfg.UploadBurst, cfg.RateLimitKeys)
	codeLimits := newLimiter(cfg.CodeRatePerSecond, cfg.CodeBurst, cfg.RateLimitKeys)
	feedbackLimits := newLimiter(cfg.FeedbackRatePerSecond, cfg.FeedbackBurst, cfg.RateLimitKeys)
	telemetryLimits := newLimiter(cfg.TelemetryRatePerSecond, cfg.TelemetryBurst, cfg.RateLimitKeys)
	// 注册除按来源地址限流外还设有实例级上限（ADR-0037）。
	registerGlobal := newLimiter(cfg.RegisterGlobalRatePerSecond, cfg.RegisterGlobalBurst, cfg.RateLimitKeys)
	// 反馈与匿名上报除按地址限流外还有全局写入上限，换地址也刷不满表。
	feedbackGlobal := newLimiter(cfg.FeedbackGlobalRatePerSecond, cfg.FeedbackGlobalBurst, cfg.RateLimitKeys)
	telemetryGlobal := newLimiter(cfg.TelemetryGlobalRatePerSecond, cfg.TelemetryGlobalBurst, cfg.RateLimitKeys)
	// 管理接口的令牌校验也有失败预算，与其余限流器同一段构造。
	adminLimits := newLimiter(cfg.AdminRatePerSecond, cfg.AdminBurst, cfg.RateLimitKeys)
	// 开放门的按键限流与应用门分开：外部脚本的突发流量不挤占应用内的请求
	// （ADR-0156 决定 3）。速率非正时 newLimiter 返回 nil，开放门据此关闭独立限流。
	openLimits := newLimiter(cfg.LLM.OpenRatePerSecond, cfg.LLM.OpenBurst, cfg.RateLimitKeys)
	// 发信按登录方式分发：现在只有邮箱走 SMTP，手机号与微信没有对应发送方时
	// 请求返回 501（ADR-0038）。
	authSvc.ConfigureCodes(auth.NewSenders(startup.mailer), startup.codeSecret, cfg.CodeTTL, cfg.CodeCooldown)
	// 收信预算的键是 kind:identifier：同一地址每 24 小时补充 4 枚，最多积存 4 枚。
	authSvc.SetSendLimiter(httpx.New(rate.Limit(4/(24*time.Hour).Seconds()), 4, 48*time.Hour, cfg.RateLimitKeys))
	// 实例级的发信总量：换地址与换收件地址都绕不过去，给 SMTP 服务商的配额兜底。
	authSvc.SetGlobalSendLimiter(httpx.NewGlobal(httpx.Limit{
		PerSecond: cfg.MailGlobalRatePerSecond,
		Burst:     cfg.MailGlobalBurst,
	}))

	retentionSvc := retention.NewService(st.Retention, startup.telemetrySecret, cfg.Location)
	authSvc.SetActivityRecorder(retentionSvc)
	// 后台的留存视图与写入共用同一份存储，时区也共用，读出来的自然日因此与
	// 写入时落库的日子一致。
	retentionReporter := retention.NewReporter(st.Retention, cfg.Location)

	clientHost := httpx.NewClientHost(cfg.TrustedProxies)

	authHandler := auth.NewHandler(authSvc, log, cfg.MaxJSONBytes, byAddr, refreshLimits, codeLimits, clientHost)
	// 登录与删号的密码失败共用一个按账号的失败预算；不配置速率时关闭。
	authHandler.SetLoginFailLimiter(loginFails)
	// 注册的实例级上限与按地址的桶同时生效；没有配置时传 nil，处理器内部换成
	// 一律放行的实现（ADR-0037）。
	authHandler.SetRegisterGlobalLimiter(registerGlobal)

	syncSvc := syncsvc.NewService(st.Sync, SyncProtocolVersion, ClientSchemaVersion).
		SetMaxPullBytes(cfg.SyncPullMaxBytes).
		SetAttachmentGrace(cfg.AttachmentOrphanGrace).
		SetLogger(log)
	// 同步写接口的请求体上限用按语义命名的常量，不再用 16*MaxJSONBytes 另写一个
	// 表达式：后者默认恰好等于 16 MiB，调整 MaxJSONBytes 之后请求体上限与推送上限
	// 会给出不同结论（S27）。
	syncHandler := syncsvc.NewHandler(syncSvc, log, syncsvc.MaxRequestBytes).
		SetMetrics(st.Metrics).SetEventStream(ctx.Done(), authSvc)

	// 备份的元数据与字节分两步写，中断会留下没有元数据的对象：按周期对账一次，
	// 删掉库里查不到、且写于一小时之前的遗留字节移入隔离区（ADR-0037、Z10）。
	// 附件前缀的遗留字节由 blobs 包的对账负责，备份包只管备份。
	backupSvc := backup.NewService(st.Backups, st.Objects, cfg.MaxBackupBytes, cfg.BackupsKept, ClientSchemaVersion)
	backupSvc.SetReconcileInterval(cfg.BackupReconcileInterval)
	backupSvc.SetReconcileEnabled(cfg.ReconcileEnabled)
	backupSvc.SetLogger(log)
	backupSvc.SetMetrics(st.Metrics)
	if checker, ok := st.Auth.(interface {
		HasAnyUser(context.Context) (bool, error)
	}); ok {
		backupSvc.SetAccountChecker(checker.HasAnyUser)
	}
	if marker, ok := st.Auth.(interface {
		HasInstallMarker(context.Context) (bool, error)
	}); ok {
		backupSvc.SetInstallMarkerChecker(marker.HasInstallMarker)
	}
	backupHandler := backup.NewHandler(backupSvc, log)

	// 账号附件总量上限必须显式设置，否则只受单附件上限约束。
	blobSvc := blobs.NewService(st.Blobs, cfg.MaxAttachmentBytes).SetAccountBytes(cfg.MaxAccountAttachmentBytes)
	if marker, ok := st.Auth.(interface {
		HasInstallMarker(context.Context) (bool, error)
	}); ok {
		blobSvc.SetInstallMarkerChecker(marker.HasInstallMarker)
	}
	blobSvc.SetObjectStore(st.Objects)
	blobSvc.SetReconcileInterval(cfg.BackupReconcileInterval)
	blobSvc.SetReconcileEnabled(cfg.ReconcileEnabled)
	blobSvc.SetMetrics(st.Metrics)
	if checker, ok := st.Auth.(interface {
		HasAnyUser(context.Context) (bool, error)
	}); ok {
		blobSvc.SetAccountChecker(checker.HasAnyUser)
	}
	blobUploads := blobs.NewUploadManager(st.Blobs, blobSvc, cfg.UploadTempBudgetBytes, log)
	blobHandler := blobs.NewHandler(st.Blobs, blobSvc, log)
	blobUploads.SetBackups(backupSvc)
	stats := newTransferStats()
	blobHandler.SetTransferObserver(stats.recordEvent)
	blobHandler.SetUploads(blobUploads)
	directBudget := func(direction string, limit, global int64) blobs.DownloadBudget {
		return func(ctx context.Context, userID string, size int64) (int64, bool, error) {
			day := time.Now().UTC().Truncate(24 * time.Hour)
			retry := max(1, day.Add(24*time.Hour).Unix()-time.Now().Unix())
			if size > min(limit, global) {
				return retry, false, nil
			}
			allowed, err := st.Transfers.ReserveTransfer(ctx, userID, direction, day, size, limit, global)
			if err != nil {
				return 0, false, err
			}
			if !allowed {
				return retry, false, nil
			}
			return 0, true, nil
		}
	}
	if presigner, ok := st.Blobs.(blobs.Presigner); ok && cfg.S3.PublicEndpoint != "" {
		blobHandler.SetDirectDownload(presigner, directBudget("download", cfg.TransferDownloadBytes, cfg.TransferDownloadGlobalBytes))
	}
	if cfg.S3.DirectUpload {
		signer, ok := st.Objects.(objectstore.UploadSigner)
		if !ok {
			return nil, nil, errors.New("direct upload requires object store signing support")
		}
		blobUploads.SetDirectUpload(signer, directBudget("upload", cfg.TransferUploadBytes, cfg.TransferUploadGlobalBytes))
	}
	if !setup {
		if err := blobUploads.Restore(cfg.UploadSessionDir); err != nil {
			return nil, nil, err
		}
		if err := blobHandler.RestoreTickets(cfg.UploadSessionDir); err != nil {
			return nil, nil, err
		}
	}
	authSvc.SetAccountDataDeleter(func(ctx context.Context, userID string) error {
		if err := blobUploads.PurgeUser(userID); err != nil {
			return err
		}
		blobHandler.PurgeTickets(userID)
		if st.DeleteAccount == nil {
			return nil
		}
		return st.DeleteAccount(ctx, userID)
	})

	// 云端清除编排备份、提交序列、附件与遗留对象；清除与写请求的互斥、清除
	// 期间写请求的 409 由进程内的 cloudOperations 中间件保证（审查 9.3 的 V10）。
	// 管理后台注销账号与清除共用同一个对象：两条路径都按前缀删对象存储里的字节，
	// 都要独占这个账号的云端写入。
	purgeSvc := cloudpurge.New(st.Backups, syncSvc, st.Blobs, st.Objects)
	cloudOps := newCloudOperations(cfg.DatabaseURL != "")
	purgeHandler := cloudpurge.NewHandler(purgeSvc, log)

	adminGuard := admin.Middleware(admin.Options{Token: cfg.AdminToken, Limiter: adminLimits, ClientHost: clientHost})

	llmProxy := llmproxy.NewRoutedHandler(cfg.LLM, startup.router, st.Quota, st.Quota, cfg.Location, log)
	llmProxy.SetPDFParser(st.Blobs, blobSvc, nil)
	if st.ServiceSettings != nil {
		st.ServiceSettings.ApplyPDF = llmProxy.UpdatePDF
	}
	llmProxy.SetConcurrencyLimit(cfg.LLM.ConcurrentPerUser)
	llmProxy.SetOpenLimiter(openLimits)
	llmProxy.SetMetrics(st.Metrics)
	if cfg.LLM.RequireVerifiedContact {
		llmProxy.SetContactVerifier(func(ctx context.Context, _ string) (bool, error) {
			return auth.MustPrincipal(ctx).ContactVerified, nil
		})
	}

	feedbackSvc := feedback.NewService(st.Feedback)
	feedbackSvc.SetKeepDays(cfg.FeedbackKeepDays)
	feedbackHandler := feedback.NewHandler(feedbackSvc, log, cfg.MaxJSONBytes, feedbackLimits, clientHost)
	feedbackHandler.SetGlobalLimiter(feedbackGlobal)

	retentionHandler := retention.NewHandler(retentionSvc, log, cfg.MaxJSONBytes, telemetryLimits, clientHost)
	retentionHandler.SetGlobalLimiter(telemetryGlobal)

	var glitchTipClient *glitchtip.Client
	if cfg.GlitchTipURL != "" {
		client, err := glitchtip.New(cfg.GlitchTipURL, cfg.GlitchTipToken, 5*time.Second)
		if err != nil {
			return nil, nil, err
		}
		glitchTipClient = client
	}

	handlers := routes{
		transferStats: stats,
		auth:          authHandler,
		sync:          syncHandler,
		backups:       backupHandler,
		blobs:         blobHandler,
		llm:           llmProxy,
		speech:        speech.New(ctx, cfg.SpeechAPIKey, cfg.SpeechResourceID, cfg.LLM.RequireVerifiedContact, cfg.RateLimitKeys),
		payments:      st.payments,
		llmAdmin:      llmproxy.NewAdmin(llmProxy, st.Catalog, startup.box, cfg.MaxJSONBytes),
		accounts: admin.NewAccountAdmin(st.Auth, st.Quota, st.Quota, st.Quota,
			cloudOps.exclusiveAccount(authSvc.DeleteAccountByID),
			cfg.LLM.DailyFreePoints, cfg.Location, log, cfg.MaxJSONBytes),
		feedback:        feedbackHandler,
		feedbackAdmin:   admin.NewFeedbackAdmin(st.Feedback, log),
		release:         release.NewHandler(&release.Document{Manifest: cfg.ReleaseManifest, Releases: cfg.Releases}),
		retention:       retentionHandler,
		retentionAdmin:  admin.NewRetentionAdmin(retentionReporter, log),
		errorsAdmin:     admin.NewErrorsAdmin(glitchTipClient, log),
		serviceSettings: st.ServiceSettings,
		settingsAdmin:   admin.NewSettingsAdmin(st.Settings, authSvc, cfg.MaxJSONBytes, log),
		cloud: func(w http.ResponseWriter, r *http.Request) {
			userID := auth.MustPrincipal(r.Context()).UserID
			if err := blobUploads.PurgeUser(userID); err != nil {
				httpx.WriteInternal(w, r, log, err)
				return
			}
			blobHandler.PurgeTickets(userID)
			purgeHandler.Purge(w, r)
		},
		schemaVersion: ClientSchemaVersion,
		ready:         cachedReadiness(ctx, st.Ready),
	}

	// 协议页面是公开的纯文本与 HTML，不经过生成的路由与鉴权，直接挂在 mux 上；
	// 必须在兜底之前注册，未知的 /legal/* 才落得到下面的 404。
	registerLegal(mux)
	registerHome(mux)

	// 契约之外的路径给 problem 体，而不是默认的文本 404。
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "")
	})

	adminui.Register(mux, adminGuard)
	accountGuard := auth.Middleware(authSvc, log)
	// 生成代码把 Middlewares 逐个套上，列表最后一个在最外层。运行起来依次是
	// 记录路由 → 校验身份（管理路由走管理鉴权）→ 按账号限流 → 云端写入互斥
	// → 临时文件预算 → 同步并发槽 → 标记可缓存 → 处理器。记录路由在最外层，
	// 访问日志能拿到注册模式；鉴权与限流在业务判断之前，未认证的请求不占账号
	// 额度，未验证账号的 403 与清除期间的 409 一样耗掉一次上传额度，不能拿这
	// 两条路径无限重试；云端写入互斥在临时文件预算与同步并发槽之外，被它拒绝
	// 的请求不占临时空间与同步槽；可缓存标记在最内层，只有真正要进处理器的
	// 公开响应才会被标记。
	api.HandlerWithOptions(handlers, api.StdHTTPServerOptions{
		BaseRouter: mux,
		Middlewares: []api.MiddlewareFunc{
			cachePublic,
			syncConcurrency(cfg.SyncMaxConcurrent),
			temporaryUploadBudget(blobUploads.TempBudget(), cfg.MaxBackupBytes, cfg.MaxAttachmentBytes),
			cloudOps.middleware,
			transferLimits(st.Transfers, transferConfig{
				stats:       stats,
				UploadBytes: cfg.TransferUploadBytes, DownloadBytes: cfg.TransferDownloadBytes,
				UploadGlobalBytes: cfg.TransferUploadGlobalBytes, DownloadGlobalBytes: cfg.TransferDownloadGlobalBytes,
				PerAccount: cfg.TransferPerAccount, PerIP: cfg.TransferPerIP, Global: cfg.TransferGlobal, RateLimitKeys: cfg.RateLimitKeys,
			}, clientHost),
			uploadLimitsByOperation(uploadLimiters{
				regular:  uploadLimits,
				syncPush: newLimiter(8, 32, cfg.RateLimitKeys),
				blobs:    newLimiter(4, 16, cfg.RateLimitKeys),
				chunks:   newLimiter(16, 64, cfg.RateLimitKeys),
			}),
			func(next http.Handler) http.Handler {
				account := accountGuard(next)
				management := adminGuard(next)
				return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
					if admin.IsAdminRoute(r) {
						management.ServeHTTP(w, r)
						return
					}
					account.ServeHTTP(w, r)
				})
			},
			httpx.RecordPattern,
		},
		ErrorHandlerFunc: func(w http.ResponseWriter, r *http.Request, err error) {
			if admin.IsAdminRoute(r) {
				adminGuard(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
					httpx.BindingErrorHandler(w, r, err)
				})).ServeHTTP(w, r)
				return
			}
			httpx.BindingErrorHandler(w, r, err)
		},
	})

	var bg sync.WaitGroup
	startBG := func(fn func()) {
		bg.Add(1)
		go func() {
			defer bg.Done()
			fn()
		}()
	}
	if !setup {
		startBG(func() {
			periodic.Run(ctx, 6*time.Hour, func() {
				runCtx, cancel := context.WithTimeout(ctx, time.Minute)
				defer cancel()
				if err := st.Transfers.PruneTransfers(runCtx, time.Now().UTC().AddDate(0, 0, -1)); err != nil && ctx.Err() == nil {
					log.Error("prune transfer counters", "error", err)
				}
			})
		})
		startBG(func() { authSvc.PruneLoop(ctx, st.Auth, log) })
		startBG(func() { syncSvc.PruneLoop(ctx, log) })
		startBG(func() { feedbackSvc.PruneLoop(ctx, log) })
		startBG(func() { backupSvc.ReconcileLoop(ctx, log) })
		startBG(func() { blobSvc.ReconcileLoop(ctx, log) })
		startBG(func() { blobUploads.SweepLoop(ctx) })
		// 附件索引行在、对象存储里没有字节的行按对象存在性核对并删行释放配额；
		// 与对象对账共用同一个总开关（Z10）。
		if cfg.ReconcileEnabled {
			if sampler, ok := st.Backups.(interface{ CheckObjectSample(context.Context) error }); ok {
				startBG(func() {
					periodic.Run(ctx, 6*time.Hour, func() {
						run, cancel := context.WithTimeout(ctx, 5*time.Minute)
						defer cancel()
						if err := sampler.CheckObjectSample(run); err != nil && ctx.Err() == nil {
							log.Error("object integrity check", "error", err)
						}
					})
				})
			}
			startBG(func() {
				periodic.Run(ctx, attachmentRowPruneInterval, func() {
					runCtx, cancel := context.WithTimeout(ctx, 5*time.Minute)
					defer cancel()
					if _, err := blobSvc.PruneMissingRows(runCtx, log); err != nil {
						log.Error("prune attachment rows without bytes", slog.String("error", err.Error()))
					}
				})
			})
		}
	}
	waitBG := func(waitCtx context.Context) error {
		done := make(chan struct{})
		go func() {
			bg.Wait()
			authHandler.Wait()
			close(done)
		}()
		select {
		case <-done:
			return nil
		case <-waitCtx.Done():
			return waitCtx.Err()
		}
	}

	// 外层顺序从外到内：先分配 request_id 并回写响应头，再记访问日志（401/404/429
	// 也因此有编号并进日志），然后统一响应头，再恢复 panic，最后设置请求体读取
	// 期限。统一响应头在恢复 panic 之外，panic 转成的 500 也带 no-store 与
	// nosniff；鉴权与限流已经移进生成的中间件链，这里不再包一层。
	return httpx.Chain(mux,
		httpx.RequestID,
		httpx.AccessLogWithObserver(log, st.Metrics),
		httpx.SecurityHeaders,
		httpx.Gzip,
		httpx.Recover(log),
		httpx.BodyReadTimeout(cfg.BodyIdleTimeout, cfg.BodyTotalTimeout),
	), waitBG, nil
}

// limiterIdleTimeout 是按键限流器回收空闲键的时间窗口：15 分钟没用到的桶在下一次
// 全表回收时删掉，所有按账号或来源地址分桶的限流器共用同一个窗口。
const limiterIdleTimeout = 15 * time.Minute

// newLimiter 按配置构造一个按键限流器，速率非正表示关闭并返回 nil。调用方沿用
// 既有约定：nil 由中间件与处理器按“一律放行”处理。
func newLimiter(ratePerSecond float64, burst, keys int) *httpx.Limiter {
	if ratePerSecond <= 0 {
		return nil
	}
	return httpx.New(rate.Limit(ratePerSecond), burst, limiterIdleTimeout, keys)
}

// cachePublic 给明确可缓存的公开响应覆盖默认的 no-store，目前只有发布清单。
// 其余响应保持默认，账号数据不会被中间层缓存。放在生成链的最内层：鉴权、
// 限流与云端写入互斥都在它之外，只有真正要进处理器的响应才会被标记。
func cachePublic(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if seconds, ok := routepolicy.CacheSeconds(r.Pattern); ok {
			httpx.Cacheable(w, seconds)
		}
		next.ServeHTTP(w, r)
	})
}
