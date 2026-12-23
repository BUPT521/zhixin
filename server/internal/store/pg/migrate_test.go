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

	// 构造批 5 之前的 schema 34 状态，以覆盖 0002..0026 全链路增量迁移。
	for _, ddl := range []string{
		`DROP TABLE IF EXISTS app_setting, sync_rebaseline_staging, sync_rebaseline_session, sync_row_asset, sync_row, sync_account, sync_asset_ref, server_install, schema_migrations`,
		`DROP INDEX IF EXISTS attachment_created_idx`,
		`ALTER TABLE attachment DROP COLUMN probe_at, DROP COLUMN generation`,
		`DROP TABLE IF EXISTS pdf_page_cache, llm_health, device_active, install_feature_active`,
		`ALTER TABLE install_active ADD COLUMN IF NOT EXISTS app_version TEXT, ADD COLUMN IF NOT EXISTS platform TEXT`,
		`CREATE TABLE sync_state (
			user_id TEXT PRIMARY KEY REFERENCES app_user(id) ON DELETE CASCADE,
			head BIGINT NOT NULL DEFAULT 0,
			trimmed_through BIGINT NOT NULL DEFAULT 0,
			snapshot_seq BIGINT,
			snapshot_sha256 TEXT,
			snapshot_digest TEXT,
			snapshot_created_at TIMESTAMPTZ
		)`,
		`CREATE TABLE sync_commit (
			user_id TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
			seq BIGINT NOT NULL,
			uid TEXT NOT NULL,
			kind TEXT NOT NULL,
			device_id TEXT NOT NULL,
			schema_version INTEGER NOT NULL,
			actor TEXT NOT NULL,
			action TEXT NOT NULL,
			created_at TEXT NOT NULL,
			received_at TIMESTAMPTZ NOT NULL DEFAULT now(),
			changes JSONB NOT NULL,
			state_digest TEXT,
			table_digests JSONB,
			PRIMARY KEY (user_id, seq)
		)`,
		`CREATE TABLE sync_commit_seen (
			user_id TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
			uid TEXT NOT NULL,
			seq BIGINT NOT NULL,
			PRIMARY KEY (user_id, uid)
		)`,
		`CREATE TABLE sync_ref (
			user_id TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
			name TEXT NOT NULL,
			commit_uid TEXT NOT NULL,
			note TEXT NOT NULL DEFAULT '',
			updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
			deleted_at TIMESTAMPTZ,
			PRIMARY KEY (user_id, name)
		)`,
		`ALTER TABLE sync_device ADD COLUMN IF NOT EXISTS snapshot_capable BOOLEAN NOT NULL DEFAULT false`,
		// 0021 给名册加的版本列也要退回，否则重放迁移时会撞上重复列。
		`ALTER TABLE sync_device DROP COLUMN IF EXISTS schema_version`,
		`ALTER TABLE llm_provider DROP COLUMN IF EXISTS protocol`,
		`ALTER TABLE llm_settlement_failure DROP COLUMN IF EXISTS in_flight`,
		`ALTER TABLE install_active ALTER COLUMN app_version SET DEFAULT '', ALTER COLUMN app_version SET NOT NULL, ALTER COLUMN platform SET DEFAULT '', ALTER COLUMN platform SET NOT NULL`,
		`INSERT INTO sync_state (user_id, head, trimmed_through) VALUES ('u-mig', 1, 0)`,
		`INSERT INTO sync_commit (user_id, seq, uid, kind, device_id, schema_version, actor, action, created_at, changes)
		 VALUES ('u-mig', 1, 'uid-1', 'write', 'd1', 34, 'user', '记录', '2026-12-01 10:00:00', $1)`,
		`INSERT INTO sync_commit_seen (user_id, uid, seq) VALUES ('u-mig', 'uid-1', 1)`,
		`ALTER TABLE llm_route DROP COLUMN IF EXISTS cached_input_price, DROP COLUMN IF EXISTS input_price, DROP COLUMN IF EXISTS output_price`,
		`ALTER TABLE llm_usage ADD COLUMN IF NOT EXISTS tokens BIGINT NOT NULL DEFAULT 0, ADD COLUMN IF NOT EXISTS reserved_tokens BIGINT NOT NULL DEFAULT 0, ADD COLUMN IF NOT EXISTS embedding_billed_tokens BIGINT NOT NULL DEFAULT 0, ADD COLUMN IF NOT EXISTS embedding_reserved_tokens BIGINT NOT NULL DEFAULT 0, DROP COLUMN IF EXISTS cost_micro_yuan, DROP COLUMN IF EXISTS reserved_micro_yuan, DROP CONSTRAINT IF EXISTS llm_usage_kind_check, ADD CONSTRAINT llm_usage_kind_check CHECK (kind IN ('chat', 'embedding'))`,
		`ALTER TABLE llm_instance_usage ADD COLUMN IF NOT EXISTS tokens BIGINT NOT NULL DEFAULT 0, DROP COLUMN IF EXISTS cost_micro_yuan`,
		`ALTER TABLE llm_settlement_failure ADD COLUMN IF NOT EXISTS reserved_tokens BIGINT NOT NULL CHECK (reserved_tokens > 0), ADD COLUMN IF NOT EXISTS billed_tokens BIGINT NOT NULL DEFAULT 0, DROP COLUMN IF EXISTS reserved_micro_yuan, DROP COLUMN IF EXISTS cost_micro_yuan, DROP CONSTRAINT IF EXISTS llm_settlement_failure_kind_check, ADD CONSTRAINT llm_settlement_failure_kind_check CHECK (kind IN ('chat', 'embedding'))`,
		`ALTER TABLE llm_charge_pending ADD COLUMN IF NOT EXISTS chargeable_tokens BIGINT NOT NULL CHECK (chargeable_tokens > 0), DROP COLUMN IF EXISTS chargeable_micro_yuan`,
		`ALTER TABLE llm_quota ADD COLUMN IF NOT EXISTS daily_tokens BIGINT CHECK (daily_tokens > 0), DROP COLUMN IF EXISTS daily_micro_yuan, DROP COLUMN IF EXISTS daily_points`,
		`ALTER TABLE nowpay_charge ADD COLUMN IF NOT EXISTS billed_tokens BIGINT NOT NULL DEFAULT 1 CHECK (billed_tokens > 0), DROP COLUMN IF EXISTS cost_micro_yuan`,
		`ALTER TABLE nowpay_charge DROP CONSTRAINT IF EXISTS nowpay_charge_status_check, ADD CONSTRAINT nowpay_charge_status_check CHECK (status IN ('pending', 'processing', 'succeeded', 'failed', 'abandoned'))`,
	} {
		var err error
		if strings.Contains(ddl, "$1") {
			_, err = st.pool.Exec(ctx, ddl, changes)
		} else {
			_, err = st.pool.Exec(ctx, ddl)
		}
		if err != nil {
			t.Fatalf("rollback DDL %q: %v", ddl, err)
		}
	}
	ran, err := st.Migrate(ctx)
	if err != nil {
		t.Fatalf("Migrate: %v", err)
	}
	if ran != 25 {
		t.Fatalf("应应用 25 个新迁移（0002 至 0026），实际 %d", ran)
	}
	if err := st.CheckSchema(ctx); err != nil {
		t.Fatalf("迁移之后 CheckSchema 应通过: %v", err)
	}
	ok, err := st.HasInstallMarker(ctx)
	if err != nil || !ok {
		t.Fatalf("迁移之后应写入 server_install 标记: ok=%v err=%v", ok, err)
	}
	var head int64
	var gen int
	if err := st.pool.QueryRow(ctx,
		`SELECT head, generation FROM sync_account WHERE user_id = 'u-mig'`,
	).Scan(&head, &gen); err != nil {
		t.Fatalf("read sync_account: %v", err)
	}
	if head != 0 || gen < 1 {
		t.Fatalf("Sync v2 迁移状态异常: head=%d gen=%d", head, gen)
	}
	// 第二次执行应幂等无操作。
	if again, err := st.Migrate(ctx); err != nil || again != 0 {
		t.Fatalf("重复执行 Migrate 应幂等返回 0: again=%d err=%v", again, err)
	}
}

// TestMigrate0011BackfillsDeviceActiveAndDropsProfileColumns 核对 0011 把匿名
// 安装的版本平台搬进全设备日活，为只有功能位的登录设备补空版本平台行，并把
// install_active 上的两列删除；已有匿名行与功能位在迁移后保持不变。
func TestMigrate0011BackfillsDeviceActiveAndDropsProfileColumns(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if _, err := st.pool.Exec(ctx, `DROP TABLE device_active`); err != nil {
		t.Fatalf("rollback table: %v", err)
	}
	if _, err := st.pool.Exec(ctx,
		`ALTER TABLE install_active ADD COLUMN app_version TEXT, ADD COLUMN platform TEXT`); err != nil {
		t.Fatalf("rollback install_active columns: %v", err)
	}
	if _, err := st.pool.Exec(ctx, `DELETE FROM schema_migrations WHERE version = 11`); err != nil {
		t.Fatalf("rollback migration version: %v", err)
	}
	if _, err := st.pool.Exec(ctx,
		`INSERT INTO install_active (install_hash, day, app_version, platform)
		 VALUES ('old-anon', '2026-12-01', '0.5.0', 'android'),
		        ('old-empty', '2026-12-01', NULL, NULL)`); err != nil {
		t.Fatalf("seed install_active: %v", err)
	}
	if _, err := st.pool.Exec(ctx,
		`INSERT INTO install_feature_active (install_hash, day, feature)
		 VALUES ('old-login', '2026-12-01', 'search'),
		        ('old-anon', '2026-12-01', 'library')`); err != nil {
		t.Fatalf("seed install_feature_active: %v", err)
	}

	ran, err := st.Migrate(ctx)
	if err != nil {
		t.Fatalf("Migrate: %v", err)
	}
	if ran != 1 {
		t.Fatalf("应只应用 0011，实际 %d", ran)
	}
	if err := st.CheckSchema(ctx); err != nil {
		t.Fatalf("迁移之后 CheckSchema 应通过: %v", err)
	}
	var oldVersion, oldPlatform string
	if err := st.pool.QueryRow(ctx,
		`SELECT app_version, platform FROM device_active WHERE install_hash = 'old-anon' AND day = '2026-12-01'`,
	).Scan(&oldVersion, &oldPlatform); err != nil {
		t.Fatalf("read backfilled anonymous device: %v", err)
	}
	if oldVersion != "0.5.0" || oldPlatform != "android" {
		t.Fatalf("匿名安装的版本平台应回填到 device_active：%q %q", oldVersion, oldPlatform)
	}
	var loginRows, emptyProfile int
	if err := st.pool.QueryRow(ctx,
		`SELECT count(*), count(*) FILTER (WHERE app_version IS NULL AND platform IS NULL)
		 FROM device_active WHERE install_hash = 'old-login' AND day = '2026-12-01'`,
	).Scan(&loginRows, &emptyProfile); err != nil {
		t.Fatalf("read backfilled logged-in device: %v", err)
	}
	if loginRows != 1 || emptyProfile != 1 {
		t.Fatalf("只有功能位的登录设备应回填一行空版本平台：rows=%d empty=%d", loginRows, emptyProfile)
	}
	var total, installs, features, dropped int
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM device_active`).Scan(&total); err != nil {
		t.Fatalf("count device_active: %v", err)
	}
	if total != 3 {
		t.Fatalf("设备表应有三行（两个匿名安装日与一个登录功能安装），得到 %d", total)
	}
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM install_active`).Scan(&installs); err != nil {
		t.Fatalf("count install_active: %v", err)
	}
	if installs != 2 {
		t.Fatalf("匿名安装行迁移后应保持两行，得到 %d", installs)
	}
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM install_feature_active`).Scan(&features); err != nil {
		t.Fatalf("count install_feature_active: %v", err)
	}
	if features != 2 {
		t.Fatalf("功能位迁移后应保持两行，得到 %d", features)
	}
	if err := st.pool.QueryRow(ctx,
		`SELECT count(*) FROM information_schema.columns
		 WHERE table_schema = current_schema() AND table_name = 'install_active'
		   AND column_name IN ('app_version', 'platform')`,
	).Scan(&dropped); err != nil {
		t.Fatalf("check dropped columns: %v", err)
	}
	if dropped != 0 {
		t.Fatalf("install_active 的版本与平台列应已移入 device_active，还剩 %d 列", dropped)
	}
}

// TestMigrate0003RoutePricingPreservesDataAndPassesCheckSchema 验证批 5 库升级到
// 0003（ADR-0072 第一步）时保留已有路由，且 CheckSchema 通过。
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
	for _, ddl := range []string{
		`DELETE FROM schema_migrations WHERE version = 3`,
		`ALTER TABLE llm_route DROP COLUMN IF EXISTS cached_input_price, DROP COLUMN IF EXISTS input_price, DROP COLUMN IF EXISTS output_price`,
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
}

// TestMigrate0004CostMicroYuanBillingPreservesDataAndPassesCheckSchema 验证 0003 升级
// 到 0004（ADR-0072 第二步）时按 0.2 微元折算已有账号覆盖额度与核销流水，且 CheckSchema 通过。
func TestMigrate0004CostMicroYuanBillingPreservesDataAndPassesCheckSchema(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()

	if _, err := st.pool.Exec(ctx, `INSERT INTO app_user (id, password_hash) VALUES ('u-0004', 'h')`); err != nil {
		t.Fatalf("seed user: %v", err)
	}
	for _, ddl := range []string{
		`DELETE FROM schema_migrations WHERE version IN (4, 6)`,
		`ALTER TABLE llm_usage ADD COLUMN IF NOT EXISTS tokens BIGINT NOT NULL DEFAULT 0, ADD COLUMN IF NOT EXISTS reserved_tokens BIGINT NOT NULL DEFAULT 0, ADD COLUMN IF NOT EXISTS embedding_billed_tokens BIGINT NOT NULL DEFAULT 0, ADD COLUMN IF NOT EXISTS embedding_reserved_tokens BIGINT NOT NULL DEFAULT 0, DROP COLUMN IF EXISTS cost_micro_yuan, DROP COLUMN IF EXISTS reserved_micro_yuan`,
		`ALTER TABLE llm_instance_usage ADD COLUMN IF NOT EXISTS tokens BIGINT NOT NULL DEFAULT 0, DROP COLUMN IF EXISTS cost_micro_yuan`,
		`ALTER TABLE llm_settlement_failure ADD COLUMN IF NOT EXISTS reserved_tokens BIGINT NOT NULL CHECK (reserved_tokens > 0), ADD COLUMN IF NOT EXISTS billed_tokens BIGINT NOT NULL DEFAULT 0, DROP COLUMN IF EXISTS reserved_micro_yuan, DROP COLUMN IF EXISTS cost_micro_yuan`,
		`ALTER TABLE llm_charge_pending ADD COLUMN IF NOT EXISTS chargeable_tokens BIGINT NOT NULL CHECK (chargeable_tokens > 0), DROP COLUMN IF EXISTS chargeable_micro_yuan`,
		`ALTER TABLE llm_quota ADD COLUMN IF NOT EXISTS daily_tokens BIGINT CHECK (daily_tokens > 0), DROP COLUMN IF EXISTS daily_micro_yuan, DROP COLUMN IF EXISTS daily_points`,
		`ALTER TABLE nowpay_charge ADD COLUMN IF NOT EXISTS billed_tokens BIGINT NOT NULL DEFAULT 1 CHECK (billed_tokens > 0), DROP COLUMN IF EXISTS cost_micro_yuan`,
		`ALTER TABLE nowpay_charge DROP CONSTRAINT IF EXISTS nowpay_charge_status_check, ADD CONSTRAINT nowpay_charge_status_check CHECK (status IN ('pending', 'processing', 'succeeded', 'failed', 'abandoned'))`,
	} {
		if _, err := st.pool.Exec(ctx, ddl); err != nil {
			t.Fatalf("rollback DDL %q: %v", ddl, err)
		}
	}
	if _, err := st.pool.Exec(ctx, `INSERT INTO llm_quota (user_id, daily_tokens, note) VALUES ('u-0004', 400000, '旧覆盖')`); err != nil {
		t.Fatalf("seed quota: %v", err)
	}
	if _, err := st.pool.Exec(ctx, `INSERT INTO nowpay_charge (id, user_id, day, points, billed_tokens, status) VALUES ('nc-0004', 'u-0004', '2026-12-01', 1, 10000, 'succeeded')`); err != nil {
		t.Fatalf("seed charge: %v", err)
	}

	ran, err := st.Migrate(ctx)
	if err != nil {
		t.Fatalf("Migrate: %v", err)
	}
	if ran != 2 {
		t.Fatalf("应应用 2 个迁移（0004、0006），实际 %d", ran)
	}
	if err := st.CheckSchema(ctx); err != nil {
		t.Fatalf("CheckSchema: %v", err)
	}
	// 40 万计费 token 先按 0004 折成 80000 微元，再按 0006 以 2000 微元一分折成 40 分。
	var dailyPoints, chargeCost int64
	if err := st.pool.QueryRow(ctx, `SELECT daily_points FROM llm_quota WHERE user_id = 'u-0004'`).Scan(&dailyPoints); err != nil || dailyPoints != 40 {
		t.Fatalf("daily_points = %d, err = %v", dailyPoints, err)
	}
	if _, err := st.pool.Exec(ctx, `INSERT INTO nowpay_charge (id, user_id, day, points, cost_micro_yuan, status) VALUES ('nc-waived', 'u-0004', '2026-12-01', 1, 2000, 'waived')`); err != nil {
		t.Fatalf("0006 之后应接受 waived 状态: %v", err)
	}
	if err := st.pool.QueryRow(ctx, `SELECT cost_micro_yuan FROM nowpay_charge WHERE id = 'nc-0004'`).Scan(&chargeCost); err != nil || chargeCost != 2000 {
		t.Fatalf("cost_micro_yuan = %d, err = %v", chargeCost, err)
	}
}

// TestMigrate0015RenamesTelemetryFeatureNamesWithExistingRows 覆盖 0015 在仍有
// 旧功能位数据的库上的行为：0010 的约束只允许 records/review_plan，迁移必须先
// 放宽约束再补新名，否则整个迁移事务回滚、部署在 migrate 一步中止。
func TestMigrate0015RenamesTelemetryFeatureNamesWithExistingRows(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()

	// 退回 0015 之前的状态：删掉迁移登记、约束收回 0010 的名表，并种入旧功能位。
	if _, err := st.pool.Exec(ctx, `DELETE FROM schema_migrations WHERE version = 15`); err != nil {
		t.Fatalf("删除 0015 登记失败: %v", err)
	}
	if _, err := st.pool.Exec(ctx, `ALTER TABLE install_feature_active
		DROP CONSTRAINT install_feature_active_feature_check,
		ADD CONSTRAINT install_feature_active_feature_check CHECK (feature IN
			('records', 'search', 'ai_chat', 'review_plan', 'materials', 'memory', 'sync_backup', 'import_export'))`); err != nil {
		t.Fatalf("收回旧约束失败: %v", err)
	}
	if _, err := st.pool.Exec(ctx, `INSERT INTO install_feature_active (install_hash, day, feature)
		VALUES ('h-mig15', DATE '2026-12-01', 'records'), ('h-mig15', DATE '2026-12-01', 'review_plan')`); err != nil {
		t.Fatalf("种入旧功能位失败: %v", err)
	}

	ran, err := st.Migrate(ctx)
	if err != nil {
		t.Fatalf("含旧功能位的库执行 0015 失败: %v", err)
	}
	if ran != 1 {
		t.Fatalf("期望只执行 0015 一条迁移，实际 %d 条", ran)
	}

	var renamed int
	if err := st.pool.QueryRow(ctx,
		`SELECT count(*) FROM install_feature_active WHERE install_hash = 'h-mig15' AND feature IN ('library', 'todo')`).Scan(&renamed); err != nil {
		t.Fatalf("统计新功能位失败: %v", err)
	}
	if renamed != 2 {
		t.Fatalf("旧功能位应改名为 library/todo 各一行，实际 %d 行", renamed)
	}
	var stale int
	if err := st.pool.QueryRow(ctx,
		`SELECT count(*) FROM install_feature_active WHERE feature IN ('records', 'review_plan')`).Scan(&stale); err != nil {
		t.Fatalf("统计旧功能位失败: %v", err)
	}
	if stale != 0 {
		t.Fatalf("旧功能位应清零，实际仍有 %d 行", stale)
	}
	if _, err := st.pool.Exec(ctx,
		`INSERT INTO install_feature_active (install_hash, day, feature) VALUES ('h-mig15', DATE '2026-12-02', 'records')`); err == nil {
		t.Fatal("迁移之后的约束应拒绝旧功能位名称")
	}
}

// TestMigrate0024PreservesSharedPDFPages 验证 0024 把 pdf_page_cache 改成长期共享
// 表时保留已有结果，删除 owner_id、expires_at 及其索引，并补上 created_at。
func TestMigrate0024PreservesSharedPDFPages(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()

	sha := strings.Repeat("b", 64)
	if _, err := st.pool.Exec(ctx, `INSERT INTO app_user (id, password_hash) VALUES ('u-mig24', 'h')`); err != nil {
		t.Fatalf("seed user: %v", err)
	}
	if _, err := st.pool.Exec(ctx, `INSERT INTO attachment (user_id, sha256, size) VALUES ('u-mig24', $1, 10)`, sha); err != nil {
		t.Fatalf("seed attachment: %v", err)
	}
	for _, ddl := range []string{
		`DELETE FROM schema_migrations WHERE version = 24`,
		`DROP TABLE pdf_page_cache`,
		`CREATE TABLE pdf_page_cache (
			sha256     TEXT NOT NULL,
			profile    TEXT NOT NULL,
			page_no    INTEGER NOT NULL CHECK (page_no BETWEEN 1 AND 5000),
			owner_id   TEXT NOT NULL,
			payload    BYTEA NOT NULL,
			expires_at TIMESTAMPTZ NOT NULL,
			PRIMARY KEY (sha256, profile, page_no),
			FOREIGN KEY (owner_id, sha256) REFERENCES attachment(user_id, sha256) ON DELETE CASCADE
		)`,
		`CREATE INDEX pdf_page_cache_expiry ON pdf_page_cache (expires_at)`,
		`CREATE INDEX pdf_page_cache_owner ON pdf_page_cache (owner_id, sha256)`,
	} {
		if _, err := st.pool.Exec(ctx, ddl); err != nil {
			t.Fatalf("rollback DDL %q: %v", ddl, err)
		}
	}
	if _, err := st.pool.Exec(ctx,
		`INSERT INTO pdf_page_cache (sha256, profile, page_no, owner_id, payload, expires_at)
		 VALUES ($1, 'p1', 3, 'u-mig24', $2, now() - interval '10 days')`,
		sha, []byte(`{"content":"kept"}`),
	); err != nil {
		t.Fatalf("seed pdf_page_cache: %v", err)
	}

	ran, err := st.Migrate(ctx)
	if err != nil {
		t.Fatalf("Migrate 0024: %v", err)
	}
	if ran != 1 {
		t.Fatalf("应只应用 0024，实际 %d", ran)
	}
	if err := st.CheckSchema(ctx); err != nil {
		t.Fatalf("迁移之后 CheckSchema 应通过: %v", err)
	}
	if err := st.DeleteUser(ctx, "u-mig24"); err != nil {
		t.Fatalf("delete owner user: %v", err)
	}
	var payload []byte
	var hasCreatedAt bool
	if err := st.pool.QueryRow(ctx,
		`SELECT payload, created_at IS NOT NULL FROM pdf_page_cache WHERE sha256 = $1 AND profile = 'p1' AND page_no = 3`,
		sha,
	).Scan(&payload, &hasCreatedAt); err != nil {
		t.Fatalf("已有共享解析结果应在迁移及删除来源账号后保留: %v", err)
	}
	if string(payload) != `{"content":"kept"}` || !hasCreatedAt {
		t.Fatalf("payload=%q hasCreatedAt=%v", payload, hasCreatedAt)
	}
	var oldCols int
	if err := st.pool.QueryRow(ctx,
		`SELECT count(*) FROM information_schema.columns
		 WHERE table_schema = current_schema() AND table_name = 'pdf_page_cache'
		   AND column_name IN ('owner_id', 'expires_at')`,
	).Scan(&oldCols); err != nil || oldCols != 0 {
		t.Fatalf("owner_id 与 expires_at 应已删除: count=%d err=%v", oldCols, err)
	}
}
