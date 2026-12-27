package server

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/nowpay"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/store/pg"
	"github.com/BUPT521/zhixin/server/internal/testutil/pgtest"
)

// quietConfig 读出一份不开管理后台、不连 PostgreSQL 的最小配置，装配用例在它之上
// 覆盖单个变量，不依赖用例执行顺序。
func quietConfig(t *testing.T, env map[string]string) config.Config {
	t.Helper()
	merged := map[string]string{"ZHIXIN_REGISTER_EMAIL_DOMAINS": "*"}
	for k, v := range env {
		merged[k] = v
	}
	cfg, err := config.Load(func(key string) string { return merged[key] })
	if err != nil {
		t.Fatalf("config: %v", err)
	}
	return cfg
}

func quietLogger() *slog.Logger { return slog.New(slog.NewTextHandler(io.Discard, nil)) }

// TestBuildManagedWaitsForBackgroundTasks 核对优雅停机路径：BuildManaged 额外返回
// 等待后台周期任务的函数，任务还没停时按调用方的截止时间返回超时，撤掉上下文
// 之后正常返回，进程退出因此不会在清理任务执行中途关掉连接池。
func TestBuildManagedWaitsForBackgroundTasks(t *testing.T) {
	cfg := quietConfig(t, nil)
	log := quietLogger()
	stores := testStores(t, cfg, log)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()

	handler, waitBG, err := BuildManaged(ctx, cfg, stores, log)
	if err != nil {
		t.Fatalf("build managed: %v", err)
	}
	if handler == nil || waitBG == nil {
		t.Fatal("BuildManaged 应返回处理器与等待函数")
	}

	// 周期任务随上下文结束才退出，此时用一个很短的截止时间等待必然超时。
	shortCtx, cancelShort := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancelShort()
	if err := waitBG(shortCtx); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("后台任务仍在运行时等待应超时，得到 %v", err)
	}

	cancel()
	waitCtx, cancelWait := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancelWait()
	if err := waitBG(waitCtx); err != nil {
		t.Fatalf("上下文结束之后后台任务应退出，得到 %v", err)
	}
}

// TestBuildModelSetupRejectsMissingConfiguration 核对建模模式的两道装配检查：没有
// 管理令牌时拒绝启动；配置了即刻收商品却没有数据库连接串时同样拒绝，不能带着
// 半套存储对外服务。
func TestBuildModelSetupRejectsMissingConfiguration(t *testing.T) {
	cfg := quietConfig(t, nil)
	stores := testStores(t, cfg, quietLogger())
	if _, err := BuildModelSetup(t.Context(), cfg, stores, quietLogger()); err == nil ||
		!strings.Contains(err.Error(), "ZHIXIN_ADMIN_TOKEN") {
		t.Fatalf("没有管理令牌时应拒绝建模模式，得到 %v", err)
	}

	withToken := quietConfig(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken})
	tokenStores := testStores(t, withToken, quietLogger())
	nowPayCfg := withToken
	nowPayCfg.NowPay = &config.NowPayConfig{ProductID: "prod-1"}
	nowPayCfg.DatabaseURL = ""
	if _, err := BuildModelSetup(t.Context(), nowPayCfg, tokenStores, quietLogger()); err == nil ||
		!strings.Contains(err.Error(), "PostgreSQL") {
		t.Fatalf("即刻收商品没有数据库时应拒绝建模模式，得到 %v", err)
	}
}

// TestProductionStoresRequiresDependencies 核对生产存储装配的必填依赖：没有
// PostgreSQL 或对象存储时直接报错，不返回一个缺半边依赖的 Stores 让服务带病启动。
func TestProductionStoresRequiresDependencies(t *testing.T) {
	cfg := config.Config{}
	if _, err := ProductionStores(t.Context(), cfg, nil, objectstore.NewMemory(), nil, quietLogger()); err == nil ||
		!strings.Contains(err.Error(), "PostgreSQL") {
		t.Fatalf("缺少数据库时应报错，得到 %v", err)
	}
	if _, err := ProductionStores(t.Context(), cfg, &pg.Store{}, nil, nil, quietLogger()); err == nil {
		t.Fatal("缺少对象存储时应报错")
	}
}

// payCaller 是即刻收网关的替身：装配只构造客户端，不发请求。
type payCaller struct{}

func (payCaller) Call(context.Context, string, map[string]any) ([]byte, error) {
	return nil, errors.New("not called during assembly")
}

// TestProductionStoresConfiguresNowPayHandler 核对配置了即刻收商品时的装配：表结构
// 核对通过就装出购买处理器；表结构不可用（这里是连接池已关闭）时拒绝启动，由自动
// 部署回滚到上一份可执行文件。
func TestProductionStoresConfiguresNowPayHandler(t *testing.T) {
	cfg := config.Config{NowPay: &config.NowPayConfig{ProductID: "prod-1"}}
	f := pgtest.New(t)
	client, err := nowpay.NewClient(payCaller{}, "prod-1")
	if err != nil {
		t.Fatalf("nowpay client: %v", err)
	}

	stores, err := ProductionStores(t.Context(), cfg, f.DB, f.Objects, client, quietLogger())
	if err != nil {
		t.Fatalf("即刻收表结构齐全时应装配成功: %v", err)
	}
	if stores.payments == nil {
		t.Fatal("配置了商品时应装出购买处理器")
	}
	if err := stores.Ready(t.Context()); err != nil {
		t.Fatalf("依赖都可用时就绪检查应通过：%v", err)
	}

	// 连接池关闭之后表结构核对失败，装配拒绝继续。
	f.DB.Close()
	if err := stores.Ready(t.Context()); err == nil {
		t.Fatal("数据库不可达时就绪检查应报错")
	}
	if _, err := ProductionStores(t.Context(), cfg, f.DB, f.Objects, client, quietLogger()); err == nil {
		t.Fatal("核对不到即刻收表结构时应拒绝启动")
	}
}

// failingCatalog 让读取模型目录失败；启动时只会读取整份目录。
type failingCatalog struct{ err error }

func (c failingCatalog) LoadCatalog(context.Context) ([]llmproxy.ProviderRecord, []llmproxy.ModelRecord, error) {
	return nil, nil, c.err
}

func (c failingCatalog) Provider(context.Context, string) (llmproxy.ProviderRecord, error) {
	return llmproxy.ProviderRecord{}, c.err
}

func (c failingCatalog) PutProvider(context.Context, llmproxy.ProviderRecord, *time.Time) error {
	return c.err
}

func (c failingCatalog) DeleteProvider(context.Context, string, *time.Time) error { return c.err }

func (c failingCatalog) Models(context.Context) ([]llmproxy.ModelRecord, error) {
	return nil, c.err
}

func (c failingCatalog) PutModel(context.Context, llmproxy.ModelRecord, *time.Time) error {
	return c.err
}

func (c failingCatalog) DeleteModel(context.Context, string, *time.Time) error { return c.err }

// TestBuildRejectsUnreadableModelCatalog 核对模型目录读不出来时的启动行为：装配
// 失败并指出是加载模型目录，而不是带着空路由对外服务、让所有托管请求在运行期
// 才失败。
func TestBuildRejectsUnreadableModelCatalog(t *testing.T) {
	cfg := quietConfig(t, nil)
	log := quietLogger()
	stores := testStores(t, cfg, log)
	stores.Catalog = failingCatalog{err: errors.New("catalog unavailable")}

	_, _, err := buildManagedWithMailer(t.Context(), cfg, stores, log, false, nil)
	if err == nil || !strings.Contains(err.Error(), "load model catalog") {
		t.Fatalf("模型目录不可用时应拒绝启动，得到 %v", err)
	}
}
