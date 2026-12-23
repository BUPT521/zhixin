package pg

import (
	"slices"
	"strings"
	"testing"
)

// TestParseSchemaErrorAndEdgeCases 覆盖 parseSchema、parseTableBody 与
// canonicalPGType 的失败路径与边界输入，确认解析不会静默跳过异常 DDL。
func TestParseSchemaErrorAndEdgeCases(t *testing.T) {
	t.Run("no_tables", func(t *testing.T) {
		if _, err := parseSchema("-- 只有注释\nSELECT 1;"); err == nil || !strings.Contains(err.Error(), "没有读出任何表") {
			t.Fatalf("空 schema 应报错，得到 %v", err)
		}
	})

	t.Run("empty_table_columns", func(t *testing.T) {
		if _, err := parseSchema("CREATE TABLE t (PRIMARY KEY (id));"); err == nil || !strings.Contains(err.Error(), "没有读出任何列") {
			t.Fatalf("没有列的表应报错，得到 %v", err)
		}
	})

	t.Run("bad_index_tail", func(t *testing.T) {
		sql := "CREATE TABLE t (id TEXT PRIMARY KEY); CREATE INDEX bad_idx ON t no_parens;"
		if _, err := parseSchema(sql); err == nil || !strings.Contains(err.Error(), "无法解析") {
			t.Fatalf("缺少列清单的索引应报错，得到 %v", err)
		}
	})

	t.Run("bad_column_clause", func(t *testing.T) {
		if _, err := parseSchema("CREATE TABLE t (lone_token);"); err == nil || !strings.Contains(err.Error(), "无法解析列定义") {
			t.Fatalf("缺少类型的列定义应报错，得到 %v", err)
		}
	})

	t.Run("unknown_column_type", func(t *testing.T) {
		if _, err := parseSchema("CREATE TABLE t (id HSTORE PRIMARY KEY);"); err == nil || !strings.Contains(err.Error(), "无法识别") {
			t.Fatalf("未知列类型应报错，得到 %v", err)
		}
		if typ, ok := canonicalPGType("HSTORE"); ok || typ != "" {
			t.Fatalf("canonicalPGType(HSTORE) = (%q, %v)，期望 (\"\", false)", typ, ok)
		}
	})

	t.Run("table_level_check_and_ident_boundary", func(t *testing.T) {
		sql := `CREATE TABLE t (
			id TEXT PRIMARY KEY,
			precheck TEXT,
			checked TEXT,
			checksum TEXT,
			verified INTEGER CHECK (verified >= 0),
			CHECK (id <> '')
		);`
		spec, err := parseSchema(sql)
		if err != nil {
			t.Fatalf("parseSchema: %v", err)
		}
		tbl := spec.tables["t"]
		if len(tbl.columns) != 5 {
			t.Fatalf("期望 5 列，实际 %d: %+v", len(tbl.columns), tbl.columns)
		}
		wantChecks := []string{"verified >= 0", "id <> ''"}
		if !slices.Equal(tbl.checks, wantChecks) {
			t.Fatalf("checks = %v，期望 %v", tbl.checks, wantChecks)
		}
		if extracted := extractAllChecks("precheck checked_ok CHECK (a > 0) mycheck"); !slices.Equal(extracted, []string{"a > 0"}) {
			t.Fatalf("extractAllChecks 不应误匹配包含 CHECK 子串的标识符，得到 %v", extracted)
		}
	})

	t.Run("split_sql_without_trailing_semicolon", func(t *testing.T) {
		stmts := splitSQLStatements("SELECT 1; SELECT 2")
		if len(stmts) != 2 || strings.TrimSpace(stmts[1]) != "SELECT 2" {
			t.Fatalf("尾部无分号的语句应保留，得到 %q", stmts)
		}
	})
}

// TestCheckNormalizationAndHelpers 覆盖 fkDeleteMatches、matchesAnyCheck、
// readCheckList、readCheckAny、canonicalCheck 与括号解析的边界分支。
func TestCheckNormalizationAndHelpers(t *testing.T) {
	t.Run("fk_delete_matches", func(t *testing.T) {
		for _, tc := range []struct {
			actual, want string
			match        bool
		}{
			{"c", "c", true},
			{"a", "r", true},
			{"r", "a", true},
			{"a", "c", false},
			{"n", "c", false},
			{"n", "r", false},
		} {
			if got := fkDeleteMatches(tc.actual, tc.want); got != tc.match {
				t.Fatalf("fkDeleteMatches(%q, %q) = %v，期望 %v", tc.actual, tc.want, got, tc.match)
			}
		}
	})

	t.Run("matches_any_empty_want", func(t *testing.T) {
		if matchesAnyCheck("()", nil) {
			t.Fatal("liveDefs 为空时应返回 false")
		}
		if !matchesAnyCheck("()", []string{"CHECK (x > 0)"}) {
			t.Fatal("want 归一为空且 liveDefs 非空时应返回 true")
		}
	})

	t.Run("read_check_list_edges", func(t *testing.T) {
		if vals, _ := readCheckList([]string{"'a'"}, 0); vals != nil {
			t.Fatalf("缺少左括号应返回 nil，得到 %v", vals)
		}
		if vals, _ := readCheckList([]string{"(", "'a'", ","}, 0); vals != nil {
			t.Fatalf("缺少右括号应返回 nil，得到 %v", vals)
		}
		vals, next := readCheckList([]string{"(", "::", "character", "varying", "'a'", "::", "text", ",", "'b'", "::", "character", "varying", ")"}, 0)
		if !slices.Equal(vals, []string{"'a'", "'b'"}) || next != 13 {
			t.Fatalf("readCheckList 带类型转换结果异常: vals=%v next=%d", vals, next)
		}
	})

	t.Run("read_check_any_edges", func(t *testing.T) {
		for name, tokens := range map[string][]string{
			"missing_open_paren": {"=", "any", "array", "[", "'a'", "]"},
			"missing_array":      {"=", "any", "(", "[", "'a'", "]"},
			"missing_bracket":    {"=", "any", "(", "array", "'a'", ")"},
			"unclosed_bracket":   {"=", "any", "(", "array", "[", "'a'"},
		} {
			if vals, _ := readCheckAny(tokens, 0); vals != nil {
				t.Fatalf("%s 应返回 nil，得到 %v", name, vals)
			}
		}
		vals, next := readCheckAny([]string{"=", "any", "(", "array", "[", "::", "text", "'x'", "::", "character", "varying", ",", "'y'", "]", ")"}, 0)
		if !slices.Equal(vals, []string{"'x'", "'y'"}) || next != 15 {
			t.Fatalf("readCheckAny 带类型转换结果异常: vals=%v next=%d", vals, next)
		}
	})

	t.Run("canonical_check_malformed_keywords", func(t *testing.T) {
		if got := canonicalCheck("a in 1"); got != "a in 1" {
			t.Fatalf("bare IN 应保留原标记，得到 %q", got)
		}
		if got := canonicalCheck("a between 1"); got != "a between 1" {
			t.Fatalf("malformed BETWEEN 应保留原标记，得到 %q", got)
		}
	})

	t.Run("paren_helpers_unclosed_and_missing", func(t *testing.T) {
		if _, _, ok := extractBalancedParens("((a)", 0); ok {
			t.Fatal("未闭合括号应返回 ok=false")
		}
		if _, ok := extractParenAfterKeyword("CHECK no_paren", 5); ok {
			t.Fatal("没有左括号应返回 ok=false")
		}
		if _, ok := extractParenAfterKeyword("CHECK (a > 0", 5); ok {
			t.Fatal("未闭合 CHECK 括号应返回 ok=false")
		}
	})
}

// TestCheckSchemaRejectsMissingTableIndexUniquenessAndTrigger 覆盖 CheckSchema
// 在真实库上拒绝缺表、索引唯一性不一致以及同步附件触发器缺失/停用这几类漂移。
func TestCheckSchemaRejectsMissingTableIndexUniquenessAndTrigger(t *testing.T) {
	st := newTestStore(t)
	ctx := t.Context()

	// 1. 索引唯一性漂移：把唯一索引改成普通索引。
	if _, err := st.pool.Exec(ctx, `DROP INDEX nowpay_purchase_client_request_idx`); err != nil {
		t.Fatalf("drop index: %v", err)
	}
	if _, err := st.pool.Exec(ctx, `CREATE INDEX nowpay_purchase_client_request_idx
		ON nowpay_purchase (user_id, client_request_no)
		WHERE user_id IS NOT NULL AND client_request_no <> ''`); err != nil {
		t.Fatalf("recreate non-unique index: %v", err)
	}
	if err := st.CheckSchema(ctx); err == nil || !strings.Contains(err.Error(), "唯一性不一致") {
		t.Fatalf("索引唯一性不一致应被拒绝，得到 %v", err)
	}
	if _, err := st.pool.Exec(ctx, `DROP INDEX nowpay_purchase_client_request_idx`); err != nil {
		t.Fatalf("drop non-unique index: %v", err)
	}
	if _, err := st.pool.Exec(ctx, `CREATE UNIQUE INDEX nowpay_purchase_client_request_idx
		ON nowpay_purchase (user_id, client_request_no)
		WHERE user_id IS NOT NULL AND client_request_no <> ''`); err != nil {
		t.Fatalf("restore unique index: %v", err)
	}

	// 2. 停用 sync_row 附件引用触发器。
	if _, err := st.pool.Exec(ctx, `ALTER TABLE sync_row DISABLE TRIGGER sync_row_assets_after_write`); err != nil {
		t.Fatalf("disable trigger: %v", err)
	}
	if err := st.CheckSchema(ctx); err == nil || !strings.Contains(err.Error(), "触发器") {
		t.Fatalf("停用触发器应被拒绝，得到 %v", err)
	}
	if _, err := st.pool.Exec(ctx, `ALTER TABLE sync_row ENABLE TRIGGER sync_row_assets_after_write`); err != nil {
		t.Fatalf("enable trigger: %v", err)
	}

	// 3. 缺表：删除没有被其他表引用的 feedback 表。
	if _, err := st.pool.Exec(ctx, `DROP TABLE feedback`); err != nil {
		t.Fatalf("drop feedback: %v", err)
	}
	if err := st.CheckSchema(ctx); err == nil || !strings.Contains(err.Error(), "缺少表 feedback") {
		t.Fatalf("缺表应被拒绝，得到 %v", err)
	}
}
