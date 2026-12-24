package pg

import (
	"context"
	"strings"
	"testing"
)

// TestParseSchemaReadsEveryTable 核对启动核对能读懂 schema.sql：表数、列类型、空性、
// 默认值、索引与约束（主键、唯一、外键、CHECK）都不误读。它不需要数据库，改
// schema.sql 时立刻能发现解析失败。
func TestParseSchemaReadsEveryTable(t *testing.T) {
	spec, err := parseSchema(Schema)
	if err != nil {
		t.Fatalf("parseSchema: %v", err)
	}
	if len(spec.tables) != 36 {
		t.Fatalf("应有 36 张表，实际 %d", len(spec.tables))
	}
	colNames := func(table string) []string {
		tbl := spec.tables[table]
		out := make([]string, 0, len(tbl.columns))
		for _, c := range tbl.columns {
			out = append(out, c.name)
		}
		return out
	}
	columns := strings.Join(colNames("session_refresh_used"), ",")
	if !strings.Contains(columns, "replaced_refresh_hash") {
		t.Fatalf("session_refresh_used 没读出 replaced_refresh_hash: %s", columns)
	}
	if strings.Contains(columns, "replaced_access_hash") {
		t.Fatalf("session_refresh_used 读出了已经删除的 replaced_access_hash: %s", columns)
	}
	// 约束写在两个空格之后，不能被当成列名。
	if strings.Contains(strings.Join(colNames("sync_row"), ","), "primary") {
		t.Fatalf("sync_row 的 PRIMARY KEY 被当成了列: %v", colNames("sync_row"))
	}
	nowpayTbl := spec.tables["nowpay_charge"]
	if nowpayTbl == nil || len(nowpayTbl.columns) == 0 {
		t.Fatal("nowpay_charge 没有读出列")
	}
	// 验证 CHECK 约束、外键与索引均被准确解析（Z12）。
	checkBlob := strings.Join(nowpayTbl.checks, " | ")
	if !strings.Contains(checkBlob, "abandoned") {
		t.Fatalf("nowpay_charge CHECK 约束未读出 abandoned: %s", checkBlob)
	}
	if len(nowpayTbl.fks) != 1 || nowpayTbl.fks[0].refTable != "app_user" || nowpayTbl.fks[0].onDelete != "n" {
		t.Fatalf("nowpay_charge 外键解析异常: %+v", nowpayTbl.fks)
	}
	if len(spec.indexes) < 20 {
		t.Fatalf("schema.sql 应至少读出 20 条索引定义，实际 %d", len(spec.indexes))
	}
	var seenRetry, seenCursor bool
	for _, idx := range spec.indexes {
		if idx.name == "nowpay_charge_retry_idx" && idx.where != "" && !idx.unique {
			seenRetry = true
		}
		if idx.name == "idx_sync_row_cursor" && idx.table == "sync_row" {
			seenCursor = true
		}
	}
	if !seenRetry || !seenCursor {
		t.Fatalf("未读出预期索引: retry=%v cursor=%v", seenRetry, seenCursor)
	}
}

// TestParseSchemaRejectsUnparsedCreate 守住核对范围不会被写法悄悄缩小：认不出的
// CREATE 语句（例如 IF NOT EXISTS）应当直接报错，而不是跳过之后漏掉整张表。
func TestParseSchemaRejectsUnparsedCreate(t *testing.T) {
	_, err := parseSchema("CREATE TABLE IF NOT EXISTS app_user (id text PRIMARY KEY);")
	if err == nil || !strings.Contains(err.Error(), "无法解析") {
		t.Fatalf("认不出的 CREATE 语句应报错，得到 %v", err)
	}
}

// TestCanonicalCheckMatchesPostgresForms 核对 CHECK 归一能读懂 PostgreSQL 的四种
// 改写：单值 IN 变等号、多值 IN 变 = ANY (ARRAY[...])、BETWEEN 展开、字面量带
// 类型转换。这里不连数据库，改 schema.sql 的写法时立刻能发现。
func TestCanonicalCheckMatchesPostgresForms(t *testing.T) {
	for _, tc := range []struct {
		name  string
		want  string
		live  string
		match bool
	}{
		{name: "single_in", want: "kind IN ('email')", live: "CHECK ((kind = 'email'::text))", match: true},
		{name: "multi_in", want: "purpose IN ('verify_contact', 'reset_password')",
			live: "CHECK ((purpose = ANY (ARRAY['verify_contact'::text, 'reset_password'::text])))", match: true},
		{name: "between", want: "dimensions BETWEEN 1 AND 8192",
			live: "CHECK (((dimensions >= 1) AND (dimensions <= 8192)))", match: true},
		{name: "regex", want: `sha256 ~ '^[0-9a-f]{64}$'`,
			live: `CHECK ((sha256 ~ '^[0-9a-f]{64}$'::text))`, match: true},
		{name: "comparison", want: "version > 0", live: "CHECK ((version > 0))", match: true},
		{name: "flipped_operator", want: "size <= 100", live: "CHECK ((size > 100))", match: false},
		{name: "different_value", want: "id = 1", live: "CHECK ((id = 2))", match: false},
		{name: "missing_value", want: "status IN ('pending', 'failed')",
			live: "CHECK ((status = ANY (ARRAY['pending'::text])))", match: false},
		{name: "and_or_direction", want: "a >= 1 AND b <= 2", live: "CHECK (((a <= 1) AND (b >= 2)))", match: false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got := matchesAnyCheck(tc.want, []string{tc.live})
			if got != tc.match {
				t.Fatalf("matchesAnyCheck(%q, %q) = %v，期望 %v（规范化：want=%q live=%q）",
					tc.want, tc.live, got, tc.match, canonicalCheck(tc.want), canonicalCheck(tc.live))
			}
		})
	}
}

// TestParseSchemaReadsExpressionIndex 核对表达式索引与谓词能被读出来：列清单借用
// CHECK 的规范化，括号不参与比较，表达式与排序方向都保留。
func TestParseSchemaReadsExpressionIndex(t *testing.T) {
	spec, err := parseSchema(`
		CREATE TABLE t (id TEXT);
		CREATE UNIQUE INDEX t_lower ON t ((lower(id)) DESC) WHERE id <> '';
	`)
	if err != nil {
		t.Fatalf("parseSchema: %v", err)
	}
	if len(spec.indexes) != 1 {
		t.Fatalf("应读出 1 条索引，得到 %d", len(spec.indexes))
	}
	idx := spec.indexes[0]
	if !idx.unique || idx.columns != "lower id desc" || idx.where == "" {
		t.Fatalf("表达式索引解析异常: %+v", idx)
	}
	if !matchesAnyCheck(`id <> ''`, []string{"CHECK ((id <> ''::text))"}) {
		t.Fatal("索引谓词应能按 CHECK 的规范化比对")
	}
}

func TestCheckSchemaAcceptsCurrentSchema(t *testing.T) {
	st := newTestStore(t)
	if err := st.CheckSchema(context.Background()); err != nil {
		t.Fatalf("CheckSchema: %v", err)
	}
}

func TestCheckSchemaRejectsUnmarkedDatabaseWithoutWriting(t *testing.T) {
	st := newTestStore(t)
	ctx := t.Context()
	if _, err := st.pool.Exec(ctx, "DELETE FROM server_install"); err != nil {
		t.Fatal(err)
	}
	if err := st.CheckSchema(ctx); err == nil || !strings.Contains(err.Error(), "建库标记") {
		t.Fatalf("缺少建库标记时应拒绝启动：%v", err)
	}
	if err := st.ApplySchema(ctx); err == nil {
		t.Fatal("已有表时不应重新初始化")
	}
	if exists, err := st.HasInstallMarker(ctx); err != nil || exists {
		t.Fatalf("不应补写建库标记：%v %v", exists, err)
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
	// 有默认值的额外列仍然与当前结构不符。
	if _, err := st.pool.Exec(ctx,
		`ALTER TABLE session_refresh_used ALTER COLUMN replaced_access_hash SET DEFAULT ''`); err != nil {
		t.Fatalf("set default: %v", err)
	}
	if err := st.CheckSchema(ctx); err == nil {
		t.Fatal("有默认值的额外列应拒绝启动")
	}
}

// TestCheckSchemaRejectsTypeNullabilityDefaultIndexAndConstraints 验证 Z12 扩展后的
// 启动核对：列类型、可空性、默认值、索引与约束（外键、CHECK）漂移时均拒绝启动。
func TestCheckSchemaRejectsTypeNullabilityDefaultIndexAndConstraints(t *testing.T) {
	t.Run("type_and_nullability", func(t *testing.T) {
		st := newTestStore(t)
		ctx := context.Background()
		if _, err := st.pool.Exec(ctx, `ALTER TABLE backup ALTER COLUMN size DROP NOT NULL`); err != nil {
			t.Fatalf("drop not null: %v", err)
		}
		if err := st.CheckSchema(ctx); err == nil || !strings.Contains(err.Error(), "可空性") {
			t.Fatalf("可空性变化应拒绝: %v", err)
		}
		if _, err := st.pool.Exec(ctx, `ALTER TABLE backup ALTER COLUMN size SET NOT NULL, ALTER COLUMN size TYPE TEXT USING size::text`); err != nil {
			t.Fatalf("alter type: %v", err)
		}
		if err := st.CheckSchema(ctx); err == nil || !strings.Contains(err.Error(), "类型不一致") {
			t.Fatalf("列类型变化应拒绝: %v", err)
		}
	})

	t.Run("default", func(t *testing.T) {
		st := newTestStore(t)
		ctx := context.Background()
		if _, err := st.pool.Exec(ctx, `ALTER TABLE sync_account ALTER COLUMN generation DROP DEFAULT`); err != nil {
			t.Fatalf("drop default: %v", err)
		}
		if err := st.CheckSchema(ctx); err == nil || !strings.Contains(err.Error(), "默认值") {
			t.Fatalf("缺少默认值应拒绝: %v", err)
		}
	})

	t.Run("index", func(t *testing.T) {
		st := newTestStore(t)
		ctx := context.Background()
		if _, err := st.pool.Exec(ctx, `DROP INDEX nowpay_charge_retry_idx`); err != nil {
			t.Fatalf("drop index: %v", err)
		}
		if err := st.CheckSchema(ctx); err == nil || !strings.Contains(err.Error(), "nowpay_charge_retry_idx") {
			t.Fatalf("缺索引应拒绝: %v", err)
		}
	})

	// 同名索引建在别的列上、谓词不同或排序方向不同都要拒绝：旧实现只比名字、
	// 表与唯一性。
	t.Run("index_columns", func(t *testing.T) {
		st := newTestStore(t)
		ctx := context.Background()
		if _, err := st.pool.Exec(ctx, `DROP INDEX nowpay_charge_user_day_idx`); err != nil {
			t.Fatalf("drop index: %v", err)
		}
		if _, err := st.pool.Exec(ctx, `CREATE INDEX nowpay_charge_user_day_idx ON nowpay_charge (created_at)`); err != nil {
			t.Fatalf("create index: %v", err)
		}
		if err := st.CheckSchema(ctx); err == nil || !strings.Contains(err.Error(), "列不一致") {
			t.Fatalf("索引列不同应拒绝，得到 %v", err)
		}
	})

	t.Run("index_where", func(t *testing.T) {
		st := newTestStore(t)
		ctx := context.Background()
		if _, err := st.pool.Exec(ctx, `DROP INDEX nowpay_charge_unsettled_idx`); err != nil {
			t.Fatalf("drop index: %v", err)
		}
		if _, err := st.pool.Exec(ctx, `CREATE INDEX nowpay_charge_unsettled_idx
			ON nowpay_charge (user_id, created_at) WHERE status = 'pending'`); err != nil {
			t.Fatalf("create index: %v", err)
		}
		if err := st.CheckSchema(ctx); err == nil || !strings.Contains(err.Error(), "条件不一致") {
			t.Fatalf("索引谓词不同应拒绝，得到 %v", err)
		}
	})

	t.Run("index_direction", func(t *testing.T) {
		st := newTestStore(t)
		ctx := context.Background()
		if _, err := st.pool.Exec(ctx, `DROP INDEX session_by_user`); err != nil {
			t.Fatalf("drop index: %v", err)
		}
		if _, err := st.pool.Exec(ctx, `CREATE INDEX session_by_user ON session (user_id, created_at)`); err != nil {
			t.Fatalf("create index: %v", err)
		}
		if err := st.CheckSchema(ctx); err == nil || !strings.Contains(err.Error(), "列不一致") {
			t.Fatalf("索引排序方向不同应拒绝，得到 %v", err)
		}
	})

	t.Run("check_constraint", func(t *testing.T) {
		st := newTestStore(t)
		ctx := context.Background()
		if _, err := st.pool.Exec(ctx, `ALTER TABLE nowpay_charge DROP CONSTRAINT nowpay_charge_status_check`); err != nil {
			t.Fatalf("drop check: %v", err)
		}
		if _, err := st.pool.Exec(ctx, `ALTER TABLE nowpay_charge ADD CONSTRAINT nowpay_charge_status_check CHECK (status IN ('pending', 'processing', 'succeeded', 'failed'))`); err != nil {
			t.Fatalf("add narrow check: %v", err)
		}
		if err := st.CheckSchema(ctx); err == nil || !strings.Contains(err.Error(), "CHECK") {
			t.Fatalf("CHECK 缺少取值 abandoned 时应拒绝: %v", err)
		}
	})

	// 运算符方向反过来时也要拒绝：旧实现只比标识符与字面量，bytes_used >= 0
	// 与 bytes_used <= 0 能互相通过。
	t.Run("check_operator_direction", func(t *testing.T) {
		st := newTestStore(t)
		ctx := context.Background()
		if _, err := st.pool.Exec(ctx, `ALTER TABLE attachment DROP CONSTRAINT attachment_size_check`); err != nil {
			t.Fatalf("drop check: %v", err)
		}
		if _, err := st.pool.Exec(ctx, `ALTER TABLE attachment ADD CONSTRAINT attachment_size_check CHECK (size <= 0)`); err != nil {
			t.Fatalf("add flipped check: %v", err)
		}
		if err := st.CheckSchema(ctx); err == nil || !strings.Contains(err.Error(), "CHECK") {
			t.Fatalf("运算符方向相反时应拒绝，得到 %v", err)
		}
	})

	t.Run("foreign_key", func(t *testing.T) {
		st := newTestStore(t)
		ctx := context.Background()
		if _, err := st.pool.Exec(ctx, `ALTER TABLE backup DROP CONSTRAINT backup_user_id_fkey`); err != nil {
			t.Fatalf("drop fk: %v", err)
		}
		if err := st.CheckSchema(ctx); err == nil || !strings.Contains(err.Error(), "外键") {
			t.Fatalf("缺外键应拒绝: %v", err)
		}
	})
}
