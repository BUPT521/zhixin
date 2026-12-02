package pg

import (
	"context"
	"encoding/json"
	"os"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

// TestMigrateRejectsBlankDatabase 守住 Z10/Z12：面对既无 schema_migrations 也无
// app_user 的全空库，Migrate 直接报错退出，不默默建表导致后续误对账。
func TestMigrateRejectsBlankDatabase(t *testing.T) {
	dsn := strings.TrimSpace(os.Getenv("ZHIXIN_TEST_DATABASE_URL"))
	if dsn == "" {
		t.Skip("未设置 ZHIXIN_TEST_DATABASE_URL，跳过 PostgreSQL 用例")
	}
	ctx := context.Background()
	st, err := Open(ctx, dsn, Options{Objects: objectstore.NewMemory()})
	if err != nil {
		t.Fatalf("open: %v", err)
	}
	t.Cleanup(st.Close)
	if _, err := st.pool.Exec(ctx, dropSchemaTables); err != nil {
		t.Fatalf("drop: %v", err)
	}
	if _, err := st.Migrate(ctx); err == nil {
		t.Fatal("空白库未设置 ApplySchema 时 Migrate 应返回错误")
	}
}

// TestMigrateFromV34DatabasePreservesDataAndPassesCheckSchema 模拟在存量 schema 34
// 线上库（尚无 schema_migrations、server_install、sync_asset_ref 及批 5 新增列）上
// 执行 Migrate，验证数据保留、bytes_used 与 protocol_version 回填准确且后续 CheckSchema 通过。
func TestMigrateFromV34DatabasePreservesDataAndPassesCheckSchema(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()

	// 先在现行结构上准备数据，再退回 schema 34 状态。
	if _, err := st.pool.Exec(ctx, `INSERT INTO app_user (id, password_hash) VALUES ('u-mig', 'h')`); err != nil {
		t.Fatalf("seed user: %v", err)
	}
	changes := json.RawMessage(`[{"table":"memory","row_key":"k1","op":"insert","after":{}}]`)
	if _, err := st.pool.Exec(ctx,
		`INSERT INTO sync_state (user_id, head, trimmed_through) VALUES ('u-mig', 1, 0)`); err != nil {
		t.Fatalf("seed sync_state: %v", err)
	}
	if _, err := st.pool.Exec(ctx,
		`INSERT INTO sync_commit (user_id, seq, uid, kind, device_id, schema_version, actor, action, created_at, changes)
		 VALUES ('u-mig', 1, 'uid-1', 'write', 'd1', 34, 'user', '记录', '2026-12-01 10:00:00', $1)`,
		changes); err != nil {
		t.Fatalf("seed commit: %v", err)
	}
	if _, err := st.pool.Exec(ctx,
		`INSERT INTO sync_commit_seen (user_id, uid, seq) VALUES ('u-mig', 'uid-1', 1)`); err != nil {
		t.Fatalf("seed seen: %v", err)
	}

	// 回退到批 5 之前的 schema 34 形态。
	for _, ddl := range []string{
		`DROP TABLE IF EXISTS sync_asset_ref, server_install, schema_migrations`,
		`DROP INDEX IF EXISTS sync_commit_seen_by_seen_at`,
		`ALTER TABLE sync_commit_seen DROP COLUMN IF EXISTS seen_at`,
		`ALTER TABLE sync_state DROP COLUMN IF EXISTS bytes_used, DROP COLUMN IF EXISTS protocol_version, DROP COLUMN IF EXISTS generation`,
		`ALTER TABLE llm_route DROP COLUMN IF EXISTS cached_input_price, DROP COLUMN IF EXISTS input_price, DROP COLUMN IF EXISTS output_price`,
		`ALTER TABLE llm_route_usage DROP COLUMN IF EXISTS cost_micro_yuan`,
	} {
		if _, err := st.pool.Exec(ctx, ddl); err != nil {
			t.Fatalf("rollback DDL %q: %v", ddl, err)
		}
	}

	ran, err := st.Migrate(ctx)
	if err != nil {
		t.Fatalf("Migrate: %v", err)
	}
	if ran != 2 {
		t.Fatalf("应应用 2 个新迁移（0002、0003），实际 %d", ran)
	}
	if err := st.CheckSchema(ctx); err != nil {
		t.Fatalf("迁移之后 CheckSchema 应通过: %v", err)
	}
	ok, err := st.HasInstallMarker(ctx)
	if err != nil || !ok {
		t.Fatalf("迁移之后应写入 server_install 标记: ok=%v err=%v", ok, err)
	}
	var bytesUsed int64
	var proto int
	if err := st.pool.QueryRow(ctx,
		`SELECT bytes_used, protocol_version FROM sync_state WHERE user_id = 'u-mig'`,
	).Scan(&bytesUsed, &proto); err != nil {
		t.Fatalf("read sync_state: %v", err)
	}
	if bytesUsed <= 0 || proto != 34 {
		t.Fatalf("回填失败: bytesUsed=%d proto=%d", bytesUsed, proto)
	}
	// 第二次执行应幂等无操作。
	if again, err := st.Migrate(ctx); err != nil || again != 0 {
		t.Fatalf("重复执行 Migrate 应幂等返回 0: again=%d err=%v", again, err)
	}
}

// TestMigrate0003RoutePricingPreservesDataAndPassesCheckSchema 验证批 5 库升级到
// 0003（ADR-0072 第一步）时保留已有路由与用量行，且 CheckSchema 通过。
func TestMigrate0003RoutePricingPreservesDataAndPassesCheckSchema(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()

	if _, err := st.pool.Exec(ctx,
		`INSERT INTO llm_provider (id, base_url) VALUES ('p1', 'https://api.example.test/v1')`); err != nil {
		t.Fatalf("seed provider: %v", err)
	}
	if _, err := st.pool.Exec(ctx,
		`INSERT INTO llm_model (name, kind) VALUES ('zhixin-chat', 'chat')`); err != nil {
		t.Fatalf("seed model: %v", err)
	}
	if _, err := st.pool.Exec(ctx,
		`INSERT INTO llm_route (model, provider_id, upstream_model, position) VALUES ('zhixin-chat', 'p1', 'm1', 0)`); err != nil {
		t.Fatalf("seed route: %v", err)
	}
	if _, err := st.pool.Exec(ctx,
		`INSERT INTO llm_route_usage (
			day, kind, model, provider_id, upstream_model,
			attempts, first_attempts, failover_attempts, successes, truncated_attempts, canceled_attempts,
			tokens, estimated_tokens, input_tokens, cached_tokens,
			first_input_tokens, first_cached_tokens, failover_input_tokens, failover_cached_tokens,
			first_input_reports, first_cached_reports, failover_input_reports, failover_cached_reports
		) VALUES (
			'2026-12-01', 'chat', 'zhixin-chat', 'p1', 'm1',
			1, 1, 0, 1, 0, 0,
			100, 0, 60, 20,
			60, 20, 0, 0,
			1, 1, 0, 0
		)`); err != nil {
		t.Fatalf("seed route usage: %v", err)
	}

	for _, ddl := range []string{
		`DELETE FROM schema_migrations WHERE version = 3`,
		`ALTER TABLE llm_route DROP COLUMN IF EXISTS cached_input_price, DROP COLUMN IF EXISTS input_price, DROP COLUMN IF EXISTS output_price`,
		`ALTER TABLE llm_route_usage DROP COLUMN IF EXISTS cost_micro_yuan`,
	} {
		if _, err := st.pool.Exec(ctx, ddl); err != nil {
			t.Fatalf("rollback DDL %q: %v", ddl, err)
		}
	}

	ran, err := st.Migrate(ctx)
	if err != nil {
		t.Fatalf("Migrate: %v", err)
	}
	if ran != 1 {
		t.Fatalf("应应用 1 个迁移（0003），实际 %d", ran)
	}
	if err := st.CheckSchema(ctx); err != nil {
		t.Fatalf("CheckSchema: %v", err)
	}
	var cost int64
	if err := st.pool.QueryRow(ctx,
		`SELECT cost_micro_yuan FROM llm_route_usage WHERE day = '2026-12-01' AND model = 'zhixin-chat'`,
	).Scan(&cost); err != nil || cost != 0 {
		t.Fatalf("existing route usage cost = %d, err = %v", cost, err)
	}
}
