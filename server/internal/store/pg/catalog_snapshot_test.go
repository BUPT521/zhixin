package pg

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/store/db"
)

// 在读取来源和模型之间安排另一个连接提交，不依赖并发执行的先后或休眠时间。
type catalogWriteBetweenReads struct {
	write func()
}

func (c *catalogWriteBetweenReads) TraceQueryStart(ctx context.Context, _ *pgx.Conn, data pgx.TraceQueryStartData) context.Context {
	if c.write != nil && strings.Contains(data.SQL, "ListLLMModels") {
		c.write()
		c.write = nil
	}
	return ctx
}

func (*catalogWriteBetweenReads) TraceQueryEnd(context.Context, *pgx.Conn, pgx.TraceQueryEndData) {}

func TestLoadCatalogReadsOneSnapshot(t *testing.T) {
	writer := newTestStore(t)
	ctx := t.Context()
	at := time.Now().UTC()
	hook := &catalogWriteBetweenReads{write: func() {
		provider := llmproxy.ProviderRecord{ID: "source", Name: "来源", BaseURL: "https://example.test/v1", Enabled: true, UpdatedAt: at}
		if err := writer.PutProvider(ctx, provider, nil); err != nil {
			t.Fatal(err)
		}
		model := llmproxy.ModelRecord{Name: "chat", Kind: llmproxy.KindChat, Enabled: true, UpdatedAt: at, Routes: []llmproxy.Route{
			{ProviderID: provider.ID, UpstreamModel: "chat", Weight: 1, Enabled: true},
		}}
		if err := writer.PutModel(ctx, model, nil); err != nil {
			t.Fatal(err)
		}
	}}

	cfg := writer.pool.Config()
	cfg.ConnConfig.Tracer = hook
	pool, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	reader := &Store{pool: pool, q: db.New(pool)}
	providers, models, err := reader.LoadCatalog(ctx)
	if err != nil || hook.write != nil || len(providers) != 0 || len(models) != 0 {
		t.Fatalf("目录读取混入了并发写入的记录：来源 %d，模型 %d，错误 %v", len(providers), len(models), err)
	}
	providers, models, err = reader.LoadCatalog(ctx)
	if err != nil || len(providers) != 1 || len(models) != 1 || len(models[0].Routes) != 1 || models[0].Routes[0].ProviderID != providers[0].ID {
		t.Fatalf("重新读取应同时看到新来源和路由：来源 %d，模型 %d，错误 %v", len(providers), len(models), err)
	}
}
