package pg

import (
	"context"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/store"
)

// TestParseSchemaReadsEveryTable 核对启动核对能读懂 schema.sql：表数、带约束的表
// 与旧列都不误读。它不需要数据库，改 schema.sql 时立刻能发现解析失败。
func TestParseSchemaReadsEveryTable(t *testing.T) {
	tables, err := parseSchema(store.Schema)
	if err != nil {
		t.Fatalf("parseSchema: %v", err)
	}
	if len(tables) != 30 {
		t.Fatalf("应有 30 张表，实际 %d", len(tables))
	}
	columns := strings.Join(tables["session_refresh_used"], ",")
	if !strings.Contains(columns, "replaced_refresh_hash") {
		t.Fatalf("session_refresh_used 没读出 replaced_refresh_hash: %s", columns)
	}
	if strings.Contains(columns, "replaced_access_hash") {
		t.Fatalf("session_refresh_used 读出了已经删除的 replaced_access_hash: %s", columns)
	}
	// 约束写在两个空格之后，不能被当成列名。
	if strings.Contains(strings.Join(tables["sync_commit"], ","), "primary") {
		t.Fatalf("sync_commit 的 PRIMARY KEY 被当成了列: %v", tables["sync_commit"])
	}
	if len(tables["nowpay_charge"]) == 0 {
		t.Fatal("nowpay_charge 没有读出列")
	}
}

func TestCheckSchemaAcceptsCurrentSchema(t *testing.T) {
	st := newTestStore(t)
	if err := st.CheckSchema(context.Background()); err != nil {
		t.Fatalf("CheckSchema: %v", err)
	}
}

func TestCheckSchemaRejectsMissingColumn(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if _, err := st.pool.Exec(ctx, `ALTER TABLE session_refresh_used DROP COLUMN request_id`); err != nil {
		t.Fatalf("drop column: %v", err)
	}
	err := st.CheckSchema(ctx)
	if err == nil {
		t.Fatal("缺列时 CheckSchema 没有报错")
	}
	if !strings.Contains(err.Error(), "session_refresh_used") || !strings.Contains(err.Error(), "request_id") {
		t.Fatalf("错误没有指出缺的列: %v", err)
	}
}

// TestCheckSchemaRejectsExtraRequiredColumn 复现 Issue #20：11-27 的审查删掉了
// session_refresh_used.replaced_access_hash，库里这一列还在、不允许空且没有默认值，
// 刷新接口因此一直返回 500。启动核对要在此时拒绝启动。
func TestCheckSchemaRejectsExtraRequiredColumn(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if _, err := st.pool.Exec(ctx,
		`ALTER TABLE session_refresh_used ADD COLUMN replaced_access_hash TEXT NOT NULL`); err != nil {
		t.Fatalf("add column: %v", err)
	}
	err := st.CheckSchema(ctx)
	if err == nil {
		t.Fatal("多出必填旧列时 CheckSchema 没有报错")
	}
	if !strings.Contains(err.Error(), "replaced_access_hash") {
		t.Fatalf("错误没有指出旧列: %v", err)
	}
	// 补默认值之后这一列不再挡住写入，核对放行。
	if _, err := st.pool.Exec(ctx,
		`ALTER TABLE session_refresh_used ALTER COLUMN replaced_access_hash SET DEFAULT ''`); err != nil {
		t.Fatalf("set default: %v", err)
	}
	if err := st.CheckSchema(ctx); err != nil {
		t.Fatalf("有默认值之后 CheckSchema 仍报错: %v", err)
	}
}
