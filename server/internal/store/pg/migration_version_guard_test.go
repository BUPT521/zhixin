package pg

import (
	"context"
	"os"
	"strings"
	"testing"
)

// TestMigrateRejectsVersionNameMismatch 守住迁移的版本判定：库里同一个版本号
// 登记的名字与当前迁移文件不一致时直接中止，不跳过也不覆盖，避免部署时把两套
// 不同的迁移当成同一条。
func TestMigrateRejectsVersionNameMismatch(t *testing.T) {
	dsn := strings.TrimSpace(os.Getenv("ZHIXIN_TEST_DATABASE_URL"))
	if dsn == "" {
		t.Skip("未设置 ZHIXIN_TEST_DATABASE_URL，跳过 PostgreSQL 用例")
	}
	st := newTestStore(t)
	ctx := context.Background()

	var original string
	if err := st.pool.QueryRow(ctx, `SELECT name FROM schema_migrations WHERE version = 2`).Scan(&original); err != nil {
		t.Fatalf("读取基线迁移名: %v", err)
	}
	if _, err := st.pool.Exec(ctx, `UPDATE schema_migrations SET name = 'renamed_by_hand' WHERE version = 2`); err != nil {
		t.Fatalf("改名: %v", err)
	}
	ran, err := st.Migrate(ctx)
	if err == nil {
		t.Fatal("版本号对应的名字不一致时应报错")
	}
	if ran != 0 {
		t.Fatalf("中止时不应报告已执行的迁移数：%d", ran)
	}
	if !strings.Contains(err.Error(), original) || !strings.Contains(err.Error(), "renamed_by_hand") {
		t.Fatalf("错误里应同时给出库里的名字与文件里的名字：%v", err)
	}
	// 改名的那一行原样留在库里，后续版本不受影响。
	var kept string
	if err := st.pool.QueryRow(ctx, `SELECT name FROM schema_migrations WHERE version = 2`).Scan(&kept); err != nil || kept != "renamed_by_hand" {
		t.Fatalf("中止之后不应改动库里的登记：%q %v", kept, err)
	}
	if _, err := st.pool.Exec(ctx, `UPDATE schema_migrations SET name = $1 WHERE version = 2`, original); err != nil {
		t.Fatalf("恢复名字: %v", err)
	}
	if ran, err = st.Migrate(ctx); err != nil || ran != 0 {
		t.Fatalf("恢复之后应幂等返回 0：ran=%d err=%v", ran, err)
	}
}

// TestMigrateBackfillsBaselineOnExistingSchema 核对存量库的基线补齐：已经有
// app_user 但迁移表是空的时候，Migrate 先登记基线版本 1 再顺序执行后续迁移；
// 后续迁移在现行结构上失败时基线记录保留，下一次执行从版本 1 之后接着来。
func TestMigrateBackfillsBaselineOnExistingSchema(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	migrations, err := Migrations()
	if err != nil || len(migrations) == 0 {
		t.Fatalf("读取迁移清单: %v", err)
	}
	if _, err := st.pool.Exec(ctx, `TRUNCATE schema_migrations`); err != nil {
		t.Fatalf("清空迁移登记: %v", err)
	}

	ran, err := st.Migrate(ctx)
	if err == nil {
		t.Fatal("现行结构上重放清空之后的迁移应当失败，而不是静默通过")
	}
	if ran != 0 {
		t.Fatalf("失败发生在第一条增量迁移，已执行数应为 0：%d", ran)
	}
	var name string
	if err := st.pool.QueryRow(ctx, `SELECT name FROM schema_migrations WHERE version = $1`, migrations[0].Version).Scan(&name); err != nil {
		t.Fatalf("基线记录应已补齐：%v", err)
	}
	if name != migrations[0].Name {
		t.Fatalf("基线名应为 %q，得到 %q", migrations[0].Name, name)
	}
	var count int
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM schema_migrations`).Scan(&count); err != nil || count != 1 {
		t.Fatalf("失败之后只应留下基线一行：%d %v", count, err)
	}
}
