// Command zhixin-api is the 知新 API backend. Configuration comes from app_setting and
// ZHIXIN_* environment variables; see server/README.md.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"runtime"
	"strings"
	"sync"
	"syscall"
	"time"
	_ "time/tzdata" // the container image may not ship zoneinfo

	"github.com/BUPT521/zhixin/server/internal/admin"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/metrics"
	"github.com/BUPT521/zhixin/server/internal/nowpay"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/retention"
	"github.com/BUPT521/zhixin/server/internal/server"
	"github.com/BUPT521/zhixin/server/internal/store/pg"
)

func main() {
	// legacy-report 与 reencrypt-provider-keys 把 JSON 统计写到标准输出，日志改
	// 写标准错误，脚本读到的结果里不会混进日志行。
	logOut := io.Writer(os.Stdout)
	if len(os.Args) > 1 && isMigrationCommand(os.Args[1]) {
		logOut = os.Stderr
	}
	log := slog.New(slog.NewJSONHandler(logOut, nil))
	if err := run(log, os.Args[1:]); err != nil {
		log.Error("exit", slog.String("error", err.Error()))
		os.Exit(1)
	}
}

// isMigrationCommand 报告子命令是否是输出 JSON 统计的存量迁移命令。
func isMigrationCommand(name string) bool {
	return name == "legacy-report" || name == "reencrypt-provider-keys"
}

func run(log *slog.Logger, args []string) error {
	const usage = "usage: zhixin-api [configure-models|migrate|legacy-report|reencrypt-provider-keys]"
	var command string
	if len(args) == 1 {
		switch args[0] {
		case "configure-models", "migrate", "legacy-report", "reencrypt-provider-keys":
			command = args[0]
		default:
			return errors.New(usage)
		}
	} else if len(args) != 0 {
		return errors.New(usage)
	}
	setup := command == "configure-models"
	migrateOnly := command == "migrate"
	// 子命令不对外提供更新检查：迁移、后台装配与存量迁移不需要发布清单，也不该
	// 因为部署账号没有可信密钥文件或状态文件的读写权限而失败。主服务仍按环境变量
	// 完整加载并校验清单。
	getenv := os.Getenv
	if command != "" {
		getenv = func(key string) string {
			if strings.HasPrefix(key, "ZHIXIN_RELEASE_") {
				return ""
			}
			return os.Getenv(key)
		}
	}
	cfg, err := config.Load(getenv)
	if err != nil {
		return err
	}
	if cfg.DatabaseURL == "" {
		return errors.New("ZHIXIN_DATABASE_URL is required")
	}
	// 存量迁移命令只读库或按条件改写来源密钥，不跑迁移核对，也不启动服务。
	if isMigrationCommand(command) {
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		defer stop()
		pgStore, err := pg.Open(ctx, cfg.DatabaseURL, pg.Options{
			Objects: objectstore.NewMemory(), Log: log,
		})
		if err != nil {
			return err
		}
		defer pgStore.Close()
		if command == "legacy-report" {
			return reportLegacy(ctx, pgStore, cfg, os.Stdout)
		}
		return reencryptProviderKeys(ctx, pgStore, cfg, os.Stdout)
	}
	if migrateOnly {
		ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
		defer stop()
		pgStore, err := pg.Open(ctx, cfg.DatabaseURL, pg.Options{
			Objects: objectstore.NewMemory(), Log: log,
		})
		if err != nil {
			return err
		}
		defer pgStore.Close()
		applied, err := pgStore.Migrate(ctx)
		if err != nil {
			return err
		}
		checkCtx, cancel := context.WithTimeout(ctx, 8*time.Second)
		err = pgStore.CheckSchema(checkCtx)
		if err == nil {
			err = pgStore.CheckQuotaSchema(checkCtx)
		}
		cancel()
		if err != nil {
			return err
		}
		log.Info("database migration check passed", slog.Int("applied", applied))
		return nil
	}
	if setup {
		if cfg.AdminToken == "" {
			return errors.New("ZHIXIN_ADMIN_TOKEN is required for configure-models")
		}
		_, port, err := net.SplitHostPort(cfg.Addr)
		if err != nil {
			return fmt.Errorf("ZHIXIN_ADDR: %w", err)
		}
		cfg.Addr = net.JoinHostPort("127.0.0.1", port)
		cfg.NowPay = nil
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	// meter 是即刻收的积分核销执行器；没有配置商品时保持为空，结算之后不产生核销。
	var meter *nowpay.Meter
	// settlementFailures 是结算失败之后的补退入口（ADR-0086）。
	var settlementFailures llmproxy.SettlementFailureStore
	// nowpayClient 是购买接口的调用入口，与 meter 共用同一个客户端。
	var nowpayClient *nowpay.Client
	// nowpayMaintenance 是补查与保留期用的存储，配置了即刻收商品时才有值。
	var nowpayMaintenance nowpay.MaintenanceStore
	// chargePending 是结算之后还没有申请核销的用量，配置了即刻收商品时才有值。
	var chargePending nowpay.PendingChargeStore
	objects, err := openObjects(cfg, log)
	if err != nil {
		return err
	}
	pgStore, err := pg.Open(ctx, cfg.DatabaseURL, pg.Options{
		Objects:                objects,
		MaxConns:               cfg.DBMaxConns,
		MinConns:               cfg.DBMinConns,
		MaxConnLifetime:        cfg.DBMaxConnLifetime,
		MaxConnIdleTime:        cfg.DBMaxConnIdleTime,
		HealthCheckPeriod:      cfg.DBHealthCheckPeriod,
		StatementTimeout:       cfg.DBStatementTimeout,
		LockTimeout:            cfg.DBLockTimeout,
		IdleInTxSessionTimeout: cfg.DBIdleInTxSessionTimeout,
		Log:                    log,
	})
	if err != nil {
		return err
	}
	defer pgStore.Close()
	// 后台清理与周期任务会读取或写入连接池。run 可能因监听失败、内部端口占用或
	// 停机超时等路径返回；这些返回路径都要先取消 ctx 并等待后台任务退出，再执行
	// 先登记的 pgStore.Close，避免在途任务使用已经关闭的连接池。
	var waitBG func(context.Context) error
	var auxWG sync.WaitGroup
	defer func() {
		stop()
		waitShutdown(waitBG, &auxWG, 10*time.Second, log)
	}()
	if cfg.ApplySchema {
		if err := pgStore.ApplySchema(ctx); err != nil {
			return err
		}
	}
	// Z12：启动时先在 PostgreSQL 咨询锁下按顺序执行未应用的 SQL 迁移，再把库里的
	// 表、列类型、可空性、默认值、索引与约束同 schema.sql 核对一遍；迁移或核对
	// 失败时拒绝启动，由部署流程换回上一份可执行文件（ADR-0096、ADR-0102）。
	if !setup {
		migrateCtx, migrateCancel := context.WithTimeout(ctx, 30*time.Second)
		if _, err := pgStore.Migrate(migrateCtx); err != nil {
			migrateCancel()
			return err
		}
		migrateCancel()
		checkCtx, checkCancel := context.WithTimeout(ctx, 8*time.Second)
		err = pgStore.CheckSchema(checkCtx)
		if err == nil {
			err = pgStore.CheckQuotaSchema(checkCtx)
		}
		checkCancel()
		if err != nil {
			return err
		}
		settlementFailures = pgStore
	}
	cfg, serviceSettings, err := admin.LoadServiceSettings(ctx, cfg, pgStore, getenv, log)
	if err != nil {
		return fmt.Errorf("load service settings: %w", err)
	}
	if cfg.NowPay != nil {
		nowpayClient, err = nowpay.NewClient(cfg.Alipay, cfg.NowPay.ProductID)
		if err != nil {
			return err
		}
	}
	stores, err := server.ProductionStores(ctx, cfg, pgStore, objects, nowpayClient, log)
	if err != nil {
		return err
	}
	stores.ServiceSettings = serviceSettings
	if nowpayClient != nil {
		meter, err = nowpay.NewMeter(nowpayClient, pgStore, cfg.LLM.MicroYuanPerPoint, log)
		if err != nil {
			return err
		}
		pgStore.SetNowPay(meter)
		nowpayMaintenance = pgStore
		chargePending = pgStore
	}
	log.Info("using PostgreSQL stores")
	if cfg.AdminToken == "" {
		log.Info("ZHIXIN_ADMIN_TOKEN is empty: the admin page and /admin/v1 answer 404")
	}
	if len(cfg.Releases) == 0 {
		log.Warn("ZHIXIN_RELEASE_FILE is empty or lists no release: the update check returns an empty list")
	} else {
		log.Info("loaded the release manifest", slog.Int("releases", len(cfg.Releases)))
	}

	var reg *metrics.Registry
	if !setup {
		reg = metrics.New(metrics.BuildInfo{
			GoVersion:              runtime.Version(),
			SchemaVersion:          server.ClientSchemaVersion,
			MinClientSchemaVersion: server.MinClientSchemaVersion,
			SyncProtocolVersion:    server.SyncProtocolVersion,
			BackupSchemaVersion:    server.ClientSchemaVersion,
		})
		reg.SetDBStats(func() metrics.DBStats {
			st := pgStore.PoolStats()
			return metrics.DBStats{
				AcquireCount:      st.AcquireCount(),
				AcquiredConns:     st.AcquiredConns(),
				IdleConns:         st.IdleConns(),
				TotalConns:        st.TotalConns(),
				MaxConns:          st.MaxConns(),
				ConstructingConns: st.ConstructingConns(),
				EmptyAcquireCount: st.EmptyAcquireCount(),
				AcquireDuration:   st.AcquireDuration(),
			}
		})
		stores.Metrics = reg
	}

	var handler http.Handler
	if setup {
		handler, err = server.BuildModelSetup(ctx, cfg, stores, log)
	} else {
		handler, waitBG, err = server.BuildManaged(ctx, cfg, stores, log)
	}
	if err != nil {
		return err
	}
	internalServers, err := startInternalServers(cfg, reg, log, setup)
	if err != nil {
		return err
	}
	defer func() {
		shutdownCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		for _, isrv := range internalServers {
			if err := isrv.Shutdown(shutdownCtx); err != nil && !errors.Is(err, http.ErrServerClosed) {
				log.Warn("internal server shutdown", slog.String("addr", isrv.Addr), slog.String("error", err.Error()))
			}
		}
	}()
	// 核销协程与后台清理循环统一纳入 auxWG，确保停机阶段等待它们退出之后再关闭
	// 数据库连接池，避免优雅重启时出现对已关闭连接池的在途写入。
	startAux := func(fn func()) {
		auxWG.Add(1)
		go func() {
			defer auxWG.Done()
			fn()
		}()
	}
	if meter != nil {
		// 商品能力可在运行期间变化，临时查询失败仍由购买接口重试。
		probeCtx, probeCancel := context.WithTimeout(ctx, 5*time.Second)
		if _, err := nowpayClient.Charge(probeCtx); err != nil {
			log.Error("查询即刻收商品失败，购买入口会在请求时再试",
				"product_id", cfg.NowPay.ProductID, "error", err)
		}
		probeCancel()
		meter.SetMetrics(reg)
		if reg != nil {
			reg.SetNowPayQueueStats(func() metrics.NowPayQueueStats {
				qDepth, qCap, rDepth, rCap, inFlight := meter.QueueStats()
				return metrics.NowPayQueueStats{
					ChargeDepth:  qDepth,
					ChargeCap:    qCap,
					RefreshDepth: rDepth,
					RefreshCap:   rCap,
					InFlight:     inFlight,
				}
			})
		}
		meter.Start(ctx)
		startAux(meter.Wait)
		startAux(func() { nowpay.SweepLoop(ctx, meter, log) })
		startAux(func() { nowpay.ChargeSweepLoop(ctx, chargePending, log) })
		startAux(func() { nowpay.MaintenanceLoop(ctx, nowpayMaintenance, cfg.Location, cfg.LLM.MicroYuanPerPoint, log) })
	} else if !setup {
		// Retain the deletion schedule even if the product has been disabled.
		startAux(func() { nowpay.MaintenanceLoop(ctx, pgStore, cfg.Location, 0, log) })
	}
	// 结算失败留下的预留每十分钟补退一次、每天清一次两天之前的在途预留；它不依赖
	// 收款配置，配了数据库就启用（ADR-0086）。
	if !setup {
		startAux(func() { llmproxy.SettlementSweepLoop(ctx, settlementFailures, log) })
		// 匿名活跃按保留期滚动删除：启动时清一次，之后每天一次。
		startAux(func() { retention.PruneLoop(ctx, stores.Retention, cfg.Location, log) })
	}

	drain, interrupt := context.WithCancel(context.Background())
	defer interrupt()
	srv := &http.Server{
		BaseContext: func(net.Listener) context.Context {
			return llmproxy.WithStreamDrain(context.Background(), drain)
		},
		Addr:              cfg.Addr,
		Handler:           handler,
		ReadHeaderTimeout: 10 * time.Second,
		// No WriteTimeout: model streams and backup downloads can run for
		// minutes. Idle connections are still reaped.
		IdleTimeout: 120 * time.Second,
	}
	// 监听失败、Shutdown 超时或 Serve 意外退出时先关闭剩余连接，再等后台任务；
	// 保证没有请求处理器在随后关闭连接池时继续使用它。
	defer func() { _ = srv.Close() }()

	errc := make(chan error, 1)
	go func() {
		log.Info("listening", slog.String("addr", cfg.Addr))
		errc <- srv.ListenAndServe()
	}()

	select {
	case err := <-errc:
		return err
	case <-ctx.Done():
	}
	log.Info("shutting down")
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	var drainTimer *time.Timer
	var drainMu sync.Mutex
	// Shutdown 先关闭监听器，普通请求仍可使用完整的 20 秒窗口。
	srv.RegisterOnShutdown(func() {
		drainMu.Lock()
		drainTimer = time.AfterFunc(cfg.LLM.StreamDrainTimeout, interrupt)
		drainMu.Unlock()
	})
	defer func() {
		drainMu.Lock()
		if drainTimer != nil {
			drainTimer.Stop()
		}
		drainMu.Unlock()
	}()
	if err := srv.Shutdown(shutdownCtx); err != nil {
		return err
	}
	if err := <-errc; !errors.Is(err, http.ErrServerClosed) {
		return err
	}
	return nil
}

// waitShutdown 在总时限内等待 server 内部与 main 启动的全部后台协程退出。
func waitShutdown(waitBG func(context.Context) error, auxWG *sync.WaitGroup, timeout time.Duration, log *slog.Logger) {
	waitCtx, waitCancel := context.WithTimeout(context.Background(), timeout)
	defer waitCancel()
	if waitBG != nil {
		if err := waitBG(waitCtx); err != nil {
			log.Warn("background tasks did not finish before shutdown timeout", slog.String("error", err.Error()))
		}
	}
	done := make(chan struct{})
	go func() {
		auxWG.Wait()
		close(done)
	}()
	select {
	case <-done:
	case <-waitCtx.Done():
		log.Warn("auxiliary background tasks did not finish before shutdown timeout", slog.String("error", waitCtx.Err().Error()))
	}
}

// legacyReport 是 legacy-report 输出的 JSON 统计。密码摘要按旧参数与当前参数
// 分开计数，来源密钥按密文版本分开计数；deadline 为空表示没有配置升级截止。
type legacyReport struct {
	PasswordHashes              passwordHashReport `json:"password_hashes"`
	ProviderKeys                providerKeyReport  `json:"provider_keys"`
	LegacyPasswordDeadline      *string            `json:"legacy_password_deadline"`
	PreviousSecretKeyConfigured bool               `json:"previous_secret_key_configured"`
}

type passwordHashReport struct {
	Legacy  int64 `json:"legacy"`
	Current int64 `json:"current"`
	Total   int64 `json:"total"`
}

type providerKeyReport struct {
	V1    int64 `json:"v1"`
	V2    int64 `json:"v2"`
	Other int64 `json:"other"`
	Empty int64 `json:"empty"`
	Total int64 `json:"total"`
}

// reportLegacy 统计存量密码摘要与来源密钥版本，结果以一行 JSON 写到标准输出。
// 它不要求配置 ZHIXIN_SECRET_KEY，也不解密任何密文。
func reportLegacy(ctx context.Context, store *pg.Store, cfg config.Config, out io.Writer) error {
	hashes, err := store.CountPasswordHashes(ctx)
	if err != nil {
		return fmt.Errorf("count password hashes: %w", err)
	}
	keys, err := store.CountProviderKeyVersions(ctx)
	if err != nil {
		return fmt.Errorf("count provider keys: %w", err)
	}
	report := legacyReport{
		PasswordHashes: passwordHashReport{
			Legacy: hashes.Legacy, Current: hashes.Current, Total: hashes.Legacy + hashes.Current,
		},
		ProviderKeys: providerKeyReport{
			V1: keys.V1, V2: keys.V2, Other: keys.Other, Empty: keys.Empty,
			Total: keys.V1 + keys.V2 + keys.Other + keys.Empty,
		},
		PreviousSecretKeyConfigured: len(cfg.SecretKeyPrevious) > 0,
	}
	if !cfg.LegacyPasswordDeadline.IsZero() {
		deadline := cfg.LegacyPasswordDeadline.UTC().Format(time.RFC3339)
		report.LegacyPasswordDeadline = &deadline
	}
	return writeReport(out, report)
}

// reencryptReport 是 reencrypt-provider-keys 输出的 JSON 统计。Failures 只列来源
// 编号与原因，不含任何明文或密文。
type reencryptReport struct {
	Scanned        int      `json:"scanned"`
	Reencrypted    int      `json:"reencrypted"`
	AlreadyCurrent int      `json:"already_current"`
	Empty          int      `json:"empty"`
	Failed         int      `json:"failed"`
	Failures       []string `json:"failures,omitempty"`
}

// reencryptProviderKeys 用当前主密钥逐个重加密来源密钥。当前密钥的 v2 密文保持
// 不动；v1 密文与只能被上一把密钥解开的 v2 密文用当前密钥重新写一遍，并按 id
// 与旧密文条件更新，写后从库里读回再用当前密钥解密核对。任何一条失败都继续处理
// 其余来源，最后输出统计并以非零状态退出。
func reencryptProviderKeys(ctx context.Context, store *pg.Store, cfg config.Config, out io.Writer) error {
	if len(cfg.SecretKey) == 0 {
		return errors.New("ZHIXIN_SECRET_KEY is required for reencrypt-provider-keys")
	}
	current, err := config.New(cfg.SecretKey)
	if err != nil {
		return fmt.Errorf("ZHIXIN_SECRET_KEY is unusable: %w", err)
	}
	box, err := config.NewWithPrevious(cfg.SecretKey, cfg.SecretKeyPrevious)
	if err != nil {
		return fmt.Errorf("configured secret keys are unusable: %w", err)
	}
	providers, err := store.Providers(ctx)
	if err != nil {
		return fmt.Errorf("list providers: %w", err)
	}
	report := reencryptReport{}
	for _, p := range providers {
		report.Scanned++
		if p.APIKeySealed == "" {
			report.Empty++
			continue
		}
		aad := llmproxy.KeyAAD(p.ID, p.BaseURL)
		// 只有当前密钥写出的 v2 密文可以原样保留；v1 即使当前密钥能解开，也要
		// 转成 v2。
		if strings.HasPrefix(p.APIKeySealed, "v2:") {
			if _, err := current.Open(p.APIKeySealed, aad); err == nil {
				report.AlreadyCurrent++
				continue
			}
		}
		plain, err := box.Open(p.APIKeySealed, aad)
		if err != nil {
			report.Failed++
			report.Failures = append(report.Failures, p.ID+": cannot decrypt with current or previous key")
			continue
		}
		sealed, err := current.Seal(plain, aad)
		if err != nil {
			report.Failed++
			report.Failures = append(report.Failures, p.ID+": seal failed")
			continue
		}
		updated, err := store.ReencryptProviderKey(ctx, p.ID, p.APIKeySealed, sealed)
		if err != nil {
			report.Failed++
			report.Failures = append(report.Failures, p.ID+": update failed: "+err.Error())
			continue
		}
		if !updated {
			report.Failed++
			report.Failures = append(report.Failures, p.ID+": ciphertext changed during reencryption; rerun the command")
			continue
		}
		// 写后核对从库里读回新密文，用当前密钥解开必须得到同一份明文。
		back, err := store.Provider(ctx, p.ID)
		if err != nil {
			report.Failed++
			report.Failures = append(report.Failures, p.ID+": reread after update failed: "+err.Error())
			continue
		}
		verified, err := current.Open(back.APIKeySealed, aad)
		if err != nil || verified != plain {
			report.Failed++
			report.Failures = append(report.Failures, p.ID+": verification after update failed")
			continue
		}
		report.Reencrypted++
	}
	if err := rotateServiceSettings(ctx, store, current, box); err != nil {
		return fmt.Errorf("rotate service settings: %w", err)
	}
	if err := writeReport(out, report); err != nil {
		return err
	}
	if report.Failed > 0 {
		return fmt.Errorf("reencrypt-provider-keys: %d of %d providers failed", report.Failed, report.Scanned)
	}
	return nil
}

// writeReport 把统计写成一行 JSON，供脚本或人工核对。
func writeReport(out io.Writer, v any) error {
	enc := json.NewEncoder(out)
	enc.SetEscapeHTML(false)
	return enc.Encode(v)
}

// startInternalServers starts optional dedicated listeners for Prometheus
// /metrics and loopback-only pprof endpoints. Neither is exposed on the public
// API mux.
func startInternalServers(cfg config.Config, reg *metrics.Registry, log *slog.Logger, setup bool) ([]*http.Server, error) {
	if setup {
		return nil, nil
	}
	type spec struct {
		name        string
		addr        string
		withMetrics bool
		withPprof   bool
	}
	var specs []spec
	switch {
	case cfg.MetricsAddr != "" && cfg.PprofAddr == cfg.MetricsAddr:
		specs = append(specs, spec{name: "metrics+pprof", addr: cfg.MetricsAddr, withMetrics: true, withPprof: true})
	default:
		if cfg.MetricsAddr != "" {
			specs = append(specs, spec{name: "metrics", addr: cfg.MetricsAddr, withMetrics: true})
		}
		if cfg.PprofAddr != "" {
			specs = append(specs, spec{name: "pprof", addr: cfg.PprofAddr, withPprof: true})
		}
	}
	var servers []*http.Server
	closeAll := func() {
		for _, s := range servers {
			_ = s.Close()
		}
	}
	for _, sp := range specs {
		var mreg *metrics.Registry
		if sp.withMetrics {
			mreg = reg
		}
		srv := &http.Server{
			Addr:              sp.addr,
			Handler:           metrics.NewInternalMux(mreg, sp.withPprof),
			ReadHeaderTimeout: 5 * time.Second,
			IdleTimeout:       60 * time.Second,
		}
		ln, err := net.Listen("tcp", sp.addr)
		if err != nil {
			closeAll()
			return nil, fmt.Errorf("listen %s (%s): %w", sp.name, sp.addr, err)
		}
		servers = append(servers, srv)
		log.Info("listening internal", slog.String("role", sp.name), slog.String("addr", ln.Addr().String()))
		go func(name string, s *http.Server, l net.Listener) {
			if err := s.Serve(l); err != nil && !errors.Is(err, http.ErrServerClosed) {
				log.Error("internal server failed", slog.String("role", name), slog.String("error", err.Error()))
			}
		}(sp.name, srv, ln)
	}
	return servers, nil
}

// openObjects 选择字节的存放位置：配置了 S3 兼容存储就用它，否则用
// ZHIXIN_BLOB_DIR 指定的本地目录，保证没有对象存储的开发环境也能跑。
func openObjects(cfg config.Config, log *slog.Logger) (objectstore.Store, error) {
	if cfg.S3.Configured() {
		objects, err := objectstore.NewS3(cfg.S3)
		if err != nil {
			return nil, err
		}
		log.Info("using S3-compatible object storage",
			slog.String("endpoint", cfg.S3.Endpoint), slog.String("bucket", cfg.S3.Bucket))
		return objects, nil
	}
	objects, err := objectstore.NewDir(cfg.BlobDir)
	if err != nil {
		return nil, err
	}
	log.Info("using a local directory for backup and attachment bytes", slog.String("blob_dir", cfg.BlobDir))
	return objects, nil
}

func rotateServiceSettings(ctx context.Context, store *pg.Store, current, box *config.Box) error {
	const key = admin.SettingServiceOverrides
	raw, ok, err := store.GetSetting(ctx, key)
	if err != nil || !ok {
		return err
	}
	if _, err = current.Open(raw, key); err == nil {
		return nil
	}
	plain, err := box.Open(raw, key)
	if err != nil {
		return err
	}
	sealed, err := current.Seal(plain, key)
	if err != nil {
		return err
	}
	updated, err := store.ReencryptServiceSetting(ctx, raw, sealed)
	if err != nil {
		return err
	}
	if !updated {
		return errors.New("settings changed during reencryption; rerun the command")
	}
	return nil
}
