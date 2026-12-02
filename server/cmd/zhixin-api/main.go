// Command zhixin-api is the 知新 API backend. Configuration comes only from
// ZHIXIN_* environment variables; see server/README.md.
package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"
	_ "time/tzdata" // the container image may not ship zoneinfo

	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/nowpay"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/retention"
	"github.com/BUPT521/zhixin/server/internal/server"
	"github.com/BUPT521/zhixin/server/internal/store/pg"
)

func main() {
	log := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	if err := run(log, os.Args[1:]); err != nil {
		log.Error("exit", slog.String("error", err.Error()))
		os.Exit(1)
	}
}

func run(log *slog.Logger, args []string) error {
	setup := len(args) == 1 && args[0] == "configure-models"
	migrateOnly := len(args) == 1 && args[0] == "migrate"
	if len(args) != 0 && !setup && !migrateOnly {
		return errors.New("usage: zhixin-api [configure-models|migrate]")
	}
	cfg, err := config.Load(os.Getenv)
	if err != nil {
		return err
	}
	if migrateOnly {
		if cfg.DatabaseURL == "" {
			return errors.New("ZHIXIN_DATABASE_URL is required for migrate")
		}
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

	var stores server.Stores
	// meter 是即刻收的积分核销执行器；没有配置商品时保持为空，结算之后不产生核销。
	var meter *nowpay.Meter
	// settlementFailures 是结算失败之后的补退入口，只有 PostgreSQL 实现；内存实现
	// 的结算不会失败，保持为空，补查循环直接返回（ADR-0086）。
	var settlementFailures llmproxy.SettlementFailureStore
	// nowpayClient 是购买接口的调用入口，与 meter 共用同一个客户端。
	var nowpayClient *nowpay.Client
	// nowpayMaintenance 是补查与保留期用的存储，配置了即刻收商品时才有值。
	var nowpayMaintenance nowpay.MaintenanceStore
	// chargePending 是结算之后还没有申请核销的用量，配置了即刻收商品时才有值。
	var chargePending nowpay.PendingChargeStore
	if cfg.DatabaseURL == "" {
		log.Warn("ZHIXIN_DATABASE_URL is empty: using in-memory stores, all data is lost on exit")
		stores = server.MemoryStores(cfg, log)
	} else {
		objects, err := openObjects(cfg, log)
		if err != nil {
			return err
		}
		pgStore, err := pg.Open(ctx, cfg.DatabaseURL, pg.Options{
			Objects: objects, Log: log,
		})
		if err != nil {
			return err
		}
		defer pgStore.Close()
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
		if cfg.NowPay != nil {
			nowpayClient, err = nowpay.NewClient(cfg.Alipay, cfg.NowPay.ProductID)
			if err != nil {
				return err
			}
		}
		stores, err = server.ProductionStores(ctx, cfg, pgStore, objects, nowpayClient, log)
		if err != nil {
			return err
		}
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
	}
	if cfg.AdminToken == "" {
		log.Info("ZHIXIN_ADMIN_TOKEN is empty: the admin page and /admin/v1 answer 404")
	}
	if len(cfg.Releases) == 0 {
		log.Warn("ZHIXIN_RELEASE_FILE is empty or lists no release: the update check returns an empty list")
	} else {
		log.Info("loaded the release manifest", slog.Int("releases", len(cfg.Releases)))
	}

	var handler http.Handler
	if setup {
		handler, err = server.BuildModelSetup(ctx, cfg, stores, log)
	} else {
		handler, err = server.Build(ctx, cfg, stores, log)
	}
	if err != nil {
		return err
	}
	// 核销协程跟着进程退出；队列里没有来得及处理的流水留在库里，下一轮请求前补查。
	// 全局补查每十分钟接手一次，保留期与对账日志每天一次，都在配置了即刻收商品时启用。
	if meter != nil {
		// 商品能力可在运行期间变化，临时查询失败仍由购买接口重试。
		probeCtx, probeCancel := context.WithTimeout(ctx, 5*time.Second)
		if _, err := nowpayClient.Charge(probeCtx); err != nil {
			log.Error("查询即刻收商品失败，购买入口会在请求时再试",
				"product_id", cfg.NowPay.ProductID, "error", err)
		}
		probeCancel()
		meter.Start(ctx)
		go nowpay.SweepLoop(ctx, meter, log)
		go nowpay.ChargeSweepLoop(ctx, chargePending, log)
		go nowpay.MaintenanceLoop(ctx, nowpayMaintenance, cfg.Location, cfg.LLM.MicroYuanPerPoint, log)
	}
	// 结算失败留下的预留每十分钟补退一次、每天清一次两天之前的在途预留；它不依赖
	// 收款配置，配了数据库就启用（ADR-0086）。
	if !setup {
		go llmproxy.SettlementSweepLoop(ctx, settlementFailures, log)
		// 匿名活跃按保留期滚动删除：启动时清一次，之后每天一次。
		go retention.PruneLoop(ctx, stores.Retention, cfg.Location, log)
	}

	srv := &http.Server{
		Addr:              cfg.Addr,
		Handler:           handler,
		ReadHeaderTimeout: 10 * time.Second,
		// No WriteTimeout: model streams and backup downloads can run for
		// minutes. Idle connections are still reaped.
		IdleTimeout: 120 * time.Second,
	}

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
	if err := srv.Shutdown(shutdownCtx); err != nil {
		return err
	}
	if err := <-errc; !errors.Is(err, http.ErrServerClosed) {
		return err
	}
	return nil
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
