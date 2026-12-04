package pg

import (
	"context"
	"fmt"
	"regexp"
	"slices"
	"sort"
	"strings"

	"github.com/BUPT521/zhixin/server/internal/store"
)

type schemaSpec struct {
	tables  map[string]*tableSpec
	indexes []indexSpec
}

type tableSpec struct {
	name       string
	columns    []columnSpec
	primaryKey []string
	unique     [][]string
	fks        []fkSpec
	checks     []string
}

type columnSpec struct {
	name       string
	dataType   string
	notNull    bool
	hasDefault bool
}

type fkSpec struct {
	column   string
	refTable string
	refCol   string
	onDelete string // "a"/"r" (NO ACTION), "c" (CASCADE), "n" (SET NULL)
}

type indexSpec struct {
	name    string
	table   string
	unique  bool
	partial bool
}

var (
	createTableHeaderRe = regexp.MustCompile(`(?is)^CREATE TABLE ([a-z_][a-z0-9_]*)\s*\((.*)\)$`)
	createIndexRe       = regexp.MustCompile(`(?is)^CREATE\s+(UNIQUE\s+)?INDEX\s+([a-z_][a-z0-9_]*)\s+ON\s+([a-z_][a-z0-9_]*)\s*\(`)
	pkConstraintRe      = regexp.MustCompile(`(?is)^PRIMARY\s+KEY\s*\(([^)]+)\)$`)
	uniqueConstraintRe  = regexp.MustCompile(`(?is)^UNIQUE\s*\(([^)]+)\)$`)
	fkRefRe             = regexp.MustCompile(`(?is)\bREFERENCES\s+([a-z_][a-z0-9_]*)\s*\(\s*([a-z_][a-z0-9_]*)\s*\)(?:\s+ON\s+DELETE\s+(CASCADE|SET NULL|RESTRICT|NO ACTION))?`)
	identTokenRe        = regexp.MustCompile(`'[^']*'|[a-z0-9_]+`)
)

// parseSchema 读出 schema.sql 的全部表、列类型/空性/默认值、索引与约束，供启动核对（Z12）。
func parseSchema(text string) (*schemaSpec, error) {
	cleaned := stripSQLComments(text)
	stmts := splitSQLStatements(cleaned)
	spec := &schemaSpec{tables: map[string]*tableSpec{}}

	for _, stmt := range stmts {
		trimmed := strings.TrimSpace(stmt)
		if trimmed == "" {
			continue
		}
		if match := createTableHeaderRe.FindStringSubmatch(trimmed); match != nil {
			tblName := strings.ToLower(match[1])
			body := match[2]
			tbl, err := parseTableBody(tblName, body)
			if err != nil {
				return nil, err
			}
			spec.tables[tblName] = tbl
			continue
		}
		if match := createIndexRe.FindStringSubmatch(trimmed); match != nil {
			idx := indexSpec{
				unique:  strings.TrimSpace(match[1]) != "",
				name:    strings.ToLower(match[2]),
				table:   strings.ToLower(match[3]),
				partial: containsOutsideQuotes(strings.ToUpper(trimmed), " WHERE "),
			}
			spec.indexes = append(spec.indexes, idx)
			continue
		}
		// 认不出的 CREATE 语句不能静默跳过：核对范围会随 schema.sql 的写法悄悄缩小，
		// 那张表或那条索引整体逃过启动核对（例如写成 CREATE TABLE IF NOT EXISTS）。
		if strings.HasPrefix(strings.ToUpper(trimmed), "CREATE ") {
			return nil, fmt.Errorf("schema.sql 里有无法解析的建表语句，核对会漏掉它: %.100s", trimmed)
		}
	}
	if len(spec.tables) == 0 {
		return nil, fmt.Errorf("schema.sql 里没有读出任何表")
	}
	for name, tbl := range spec.tables {
		if len(tbl.columns) == 0 {
			return nil, fmt.Errorf("schema.sql 里 %s 没有读出任何列", name)
		}
	}
	return spec, nil
}

func parseTableBody(tableName, body string) (*tableSpec, error) {
	clauses := splitTopLevelCommas(body)
	tbl := &tableSpec{name: tableName}
	inlinePK := ""
	for _, rawClause := range clauses {
		clause := normalizeSpaces(rawClause)
		if clause == "" {
			continue
		}
		if m := pkConstraintRe.FindStringSubmatch(clause); m != nil {
			tbl.primaryKey = parseIdentList(m[1])
			continue
		}
		if m := uniqueConstraintRe.FindStringSubmatch(clause); m != nil {
			tbl.unique = append(tbl.unique, parseIdentList(m[1]))
			continue
		}
		upper := strings.ToUpper(clause)
		if strings.HasPrefix(upper, "CHECK") || strings.HasPrefix(upper, "FOREIGN ") || strings.HasPrefix(upper, "CONSTRAINT ") || strings.HasPrefix(upper, "EXCLUDE ") {
			if strings.HasPrefix(upper, "CHECK") {
				if expr, ok := extractParenAfterKeyword(clause, 5); ok {
					tbl.checks = append(tbl.checks, expr)
				}
			}
			continue
		}

		// 列定义：<col> <type> ...
		fields := splitFields(clause)
		if len(fields) < 2 {
			return nil, fmt.Errorf("schema.sql 表 %s 无法解析列定义 %q", tableName, clause)
		}
		colName := strings.ToLower(fields[0])
		colType, ok := canonicalPGType(fields[1])
		if !ok {
			return nil, fmt.Errorf("schema.sql 表 %s 列 %s 类型 %q 无法识别", tableName, colName, fields[1])
		}
		rest := clause[len(fields[0]):]
		rest = strings.TrimSpace(rest)
		if len(rest) >= len(fields[1]) {
			rest = strings.TrimSpace(rest[len(fields[1]):])
		} else {
			rest = ""
		}
		restUpper := strings.ToUpper(rest)
		isPK := containsKeyword(restUpper, "PRIMARY KEY")
		notNull := containsKeyword(restUpper, "NOT NULL") || isPK
		hasDefault := containsKeyword(restUpper, "DEFAULT")
		if isPK {
			inlinePK = colName
		}
		if containsKeyword(restUpper, "UNIQUE") {
			tbl.unique = append(tbl.unique, []string{colName})
		}
		if fkMatch := fkRefRe.FindStringSubmatch(rest); fkMatch != nil {
			action := "a"
			switch strings.ToUpper(strings.TrimSpace(fkMatch[3])) {
			case "CASCADE":
				action = "c"
			case "SET NULL":
				action = "n"
			case "RESTRICT":
				action = "r"
			}
			tbl.fks = append(tbl.fks, fkSpec{
				column:   colName,
				refTable: strings.ToLower(fkMatch[1]),
				refCol:   strings.ToLower(fkMatch[2]),
				onDelete: action,
			})
		}
		for _, expr := range extractAllChecks(rest) {
			tbl.checks = append(tbl.checks, expr)
		}
		tbl.columns = append(tbl.columns, columnSpec{
			name:       colName,
			dataType:   colType,
			notNull:    notNull,
			hasDefault: hasDefault,
		})
	}
	if len(tbl.primaryKey) == 0 && inlinePK != "" {
		tbl.primaryKey = []string{inlinePK}
	}
	// 表级 PRIMARY KEY 中的列在 PG 里一律是 NOT NULL。
	for i := range tbl.columns {
		if slices.Contains(tbl.primaryKey, tbl.columns[i].name) {
			tbl.columns[i].notNull = true
		}
	}
	return tbl, nil
}

func canonicalPGType(raw string) (string, bool) {
	switch strings.ToUpper(strings.TrimSpace(raw)) {
	case "TEXT":
		return "text", true
	case "INTEGER", "INT", "INT4":
		return "integer", true
	case "BIGINT", "INT8":
		return "bigint", true
	case "BOOLEAN", "BOOL":
		return "boolean", true
	case "TIMESTAMPTZ", "TIMESTAMP WITH TIME ZONE":
		return "timestamp with time zone", true
	case "DATE":
		return "date", true
	case "JSONB":
		return "jsonb", true
	default:
		return "", false
	}
}

type liveColumn struct {
	dataType   string
	nullable   bool
	hasDefault bool
}

type liveIndex struct {
	table   string
	unique  bool
	partial bool
}

type liveConstraint struct {
	conType  string // "p", "u", "f", "c"
	onDelete string
	refTable string
	def      string
	cols     []string
	refCols  []string
}

// CheckSchema 在启动与迁移之后把当前库的表、列类型、可空性、默认值、索引与
// 约束（主键、唯一、外键、CHECK）同 schema.sql 核对一遍（Z12、ADR-0096、ADR-0102）。
func (s *Store) CheckSchema(ctx context.Context) error {
	spec, err := parseSchema(store.Schema)
	if err != nil {
		return fmt.Errorf("pg: 读 schema.sql 失败: %w", err)
	}
	liveCols, err := s.loadLiveColumns(ctx)
	if err != nil {
		return err
	}
	liveIndexes, err := s.loadLiveIndexes(ctx)
	if err != nil {
		return err
	}
	liveCons, err := s.loadLiveConstraints(ctx)
	if err != nil {
		return err
	}

	names := make([]string, 0, len(spec.tables))
	for name := range spec.tables {
		names = append(names, name)
	}
	sort.Strings(names)

	for _, table := range names {
		wantTbl := spec.tables[table]
		cols, ok := liveCols[table]
		if !ok {
			return fmt.Errorf("pg: 数据库缺少表 %s，检查迁移或按 schema.sql 补齐表结构之后再启动", table)
		}
		if err := verifyTableColumns(table, wantTbl, cols); err != nil {
			return err
		}
		if err := verifyTableConstraints(table, wantTbl, liveCons[table]); err != nil {
			return err
		}
	}

	for _, wantIdx := range spec.indexes {
		gotIdx, ok := liveIndexes[wantIdx.name]
		if !ok || gotIdx.table != wantIdx.table {
			return fmt.Errorf("pg: 数据库表 %s 缺少索引 %s", wantIdx.table, wantIdx.name)
		}
		if gotIdx.unique != wantIdx.unique {
			return fmt.Errorf("pg: 数据库索引 %s 唯一性不一致（期望 unique=%v，实际=%v）", wantIdx.name, wantIdx.unique, gotIdx.unique)
		}
		if wantIdx.partial && !gotIdx.partial {
			return fmt.Errorf("pg: 数据库索引 %s 缺少条件谓词 WHERE", wantIdx.name)
		}
	}
	return nil
}

func verifyTableColumns(table string, wantTbl *tableSpec, live map[string]liveColumn) error {
	wantNames := make([]string, 0, len(wantTbl.columns))
	for _, wantCol := range wantTbl.columns {
		wantNames = append(wantNames, wantCol.name)
		gotCol, ok := live[wantCol.name]
		if !ok {
			return fmt.Errorf("pg: 数据库表 %s 缺少列 %s，检查迁移或补齐表结构之后再启动", table, wantCol.name)
		}
		if gotCol.dataType != wantCol.dataType {
			return fmt.Errorf("pg: 数据库表 %s.%s 类型不一致（期望 %s，实际 %s）", table, wantCol.name, wantCol.dataType, gotCol.dataType)
		}
		gotNotNull := !gotCol.nullable
		if gotNotNull != wantCol.notNull {
			return fmt.Errorf("pg: 数据库表 %s.%s 可空性不一致（期望 notNull=%v，实际 notNull=%v）", table, wantCol.name, wantCol.notNull, gotNotNull)
		}
		if wantCol.hasDefault && !gotCol.hasDefault {
			return fmt.Errorf("pg: 数据库表 %s.%s 缺少默认值", table, wantCol.name)
		}
	}
	extra := make([]string, 0, len(live))
	for colName, state := range live {
		if state.nullable || state.hasDefault {
			continue
		}
		if slices.Contains(wantNames, colName) {
			continue
		}
		extra = append(extra, colName)
	}
	if len(extra) > 0 {
		sort.Strings(extra)
		return fmt.Errorf(
			"pg: 数据库表 %s 的列 %s 不允许空且没有默认值，schema.sql 里已经没有这一列；删除旧列或补默认值之后再启动",
			table, strings.Join(extra, "、"))
	}
	return nil
}

func verifyTableConstraints(table string, wantTbl *tableSpec, cons []liveConstraint) error {
	// 1. 主键
	var gotPK []string
	for _, c := range cons {
		if c.conType == "p" {
			gotPK = c.cols
			break
		}
	}
	if !slices.Equal(gotPK, wantTbl.primaryKey) {
		return fmt.Errorf("pg: 数据库表 %s 主键不一致（期望 %v，实际 %v）", table, wantTbl.primaryKey, gotPK)
	}

	// 2. 唯一约束
	for _, wantUnique := range wantTbl.unique {
		found := false
		for _, c := range cons {
			if c.conType == "u" && slices.Equal(c.cols, wantUnique) {
				found = true
				break
			}
		}
		if !found {
			return fmt.Errorf("pg: 数据库表 %s 缺少唯一约束 %v", table, wantUnique)
		}
	}

	// 3. 外键约束
	for _, wantFK := range wantTbl.fks {
		found := false
		for _, c := range cons {
			if c.conType != "f" {
				continue
			}
			if slices.Equal(c.cols, []string{wantFK.column}) &&
				c.refTable == wantFK.refTable &&
				slices.Equal(c.refCols, []string{wantFK.refCol}) &&
				fkDeleteMatches(c.onDelete, wantFK.onDelete) {
				found = true
				break
			}
		}
		if !found {
			return fmt.Errorf("pg: 数据库表 %s 缺少或外键不一致：%s -> %s(%s)", table, wantFK.column, wantFK.refTable, wantFK.refCol)
		}
	}

	// 4. CHECK 约束：按词法标记匹配，兼容 PostgreSQL 对 IN (...) -> = ANY(ARRAY[...]) 的规范化。
	var gotChecks []string
	for _, c := range cons {
		if c.conType == "c" {
			gotChecks = append(gotChecks, c.def)
		}
	}
	for _, wantCheck := range wantTbl.checks {
		if !matchesAnyCheck(wantCheck, gotChecks) {
			return fmt.Errorf("pg: 数据库表 %s 缺少或 CHECK 约束不一致：%s", table, wantCheck)
		}
	}
	return nil
}

func fkDeleteMatches(actual, want string) bool {
	if actual == want {
		return true
	}
	// PostgreSQL NO ACTION ("a") 与 RESTRICT ("r") 在无延迟时等同。
	return (actual == "a" || actual == "r") && (want == "a" || want == "r")
}

func matchesAnyCheck(wantExpr string, liveDefs []string) bool {
	wantTokens := checkTokens(wantExpr)
	if len(wantTokens) == 0 {
		return len(liveDefs) > 0
	}
	for _, def := range liveDefs {
		gotTokens := checkTokens(def)
		if allTokensPresent(wantTokens, gotTokens) {
			return true
		}
	}
	return false
}

func checkTokens(expr string) []string {
	matches := identTokenRe.FindAllString(strings.ToLower(expr), -1)
	out := make([]string, 0, len(matches))
	for _, tok := range matches {
		switch tok {
		case "check", "in", "between", "and", "or", "text", "bigint", "integer", "boolean":
			continue
		}
		out = append(out, tok)
	}
	return out
}

func allTokensPresent(want, got []string) bool {
	gotSet := make(map[string]bool, len(got))
	for _, tok := range got {
		gotSet[tok] = true
	}
	for _, tok := range want {
		if !gotSet[tok] {
			return false
		}
	}
	return true
}

func (s *Store) loadLiveColumns(ctx context.Context) (map[string]map[string]liveColumn, error) {
	rows, err := s.pool.Query(ctx, `SELECT table_name, column_name, data_type, is_nullable, coalesce(column_default, '')
		FROM information_schema.columns
		WHERE table_schema = current_schema()`)
	if err != nil {
		return nil, fmt.Errorf("pg: 读取数据库列结构失败: %w", err)
	}
	defer rows.Close()
	live := map[string]map[string]liveColumn{}
	for rows.Next() {
		var table, column, dataType, nullable, defaultValue string
		if err := rows.Scan(&table, &column, &dataType, &nullable, &defaultValue); err != nil {
			return nil, fmt.Errorf("pg: 扫描数据库列结构失败: %w", err)
		}
		if live[table] == nil {
			live[table] = map[string]liveColumn{}
		}
		live[table][column] = liveColumn{
			dataType:   strings.ToLower(dataType),
			nullable:   nullable == "YES",
			hasDefault: defaultValue != "",
		}
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("pg: 读取数据库列结构失败: %w", err)
	}
	return live, nil
}

func (s *Store) loadLiveIndexes(ctx context.Context) (map[string]liveIndex, error) {
	rows, err := s.pool.Query(ctx, `SELECT t.relname, i.relname, ix.indisunique, ix.indpred IS NOT NULL
		FROM pg_index ix
		JOIN pg_class i ON i.oid = ix.indexrelid
		JOIN pg_class t ON t.oid = ix.indrelid
		JOIN pg_namespace nsp ON nsp.oid = t.relnamespace
		WHERE nsp.nspname = current_schema()`)
	if err != nil {
		return nil, fmt.Errorf("pg: 读取数据库索引失败: %w", err)
	}
	defer rows.Close()
	out := map[string]liveIndex{}
	for rows.Next() {
		var tbl, name string
		var uniq, partial bool
		if err := rows.Scan(&tbl, &name, &uniq, &partial); err != nil {
			return nil, fmt.Errorf("pg: 扫描数据库索引失败: %w", err)
		}
		out[name] = liveIndex{table: tbl, unique: uniq, partial: partial}
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("pg: 读取数据库索引失败: %w", err)
	}
	return out, nil
}

func (s *Store) loadLiveConstraints(ctx context.Context) (map[string][]liveConstraint, error) {
	rows, err := s.pool.Query(ctx, `SELECT
		cls.relname AS table_name,
		con.contype::text AS contype,
		con.confdeltype::text AS confdeltype,
		COALESCE(fcls.relname, '') AS ref_table,
		pg_get_constraintdef(con.oid) AS def,
		COALESCE((
			SELECT array_agg(att.attname ORDER BY ord.n)::text[]
			FROM unnest(con.conkey) WITH ORDINALITY AS ord(attnum, n)
			JOIN pg_attribute att ON att.attrelid = con.conrelid AND att.attnum = ord.attnum
		), ARRAY[]::text[]) AS cols,
		COALESCE((
			SELECT array_agg(fatt.attname ORDER BY ord.n)::text[]
			FROM unnest(con.confkey) WITH ORDINALITY AS ord(attnum, n)
			JOIN pg_attribute fatt ON fatt.attrelid = con.confrelid AND fatt.attnum = ord.attnum
		), ARRAY[]::text[]) AS ref_cols
	FROM pg_constraint con
	JOIN pg_class cls ON cls.oid = con.conrelid
	JOIN pg_namespace nsp ON nsp.oid = cls.relnamespace
	LEFT JOIN pg_class fcls ON fcls.oid = con.confrelid
	WHERE nsp.nspname = current_schema()
	  AND con.contype IN ('p', 'u', 'f', 'c')`)
	if err != nil {
		return nil, fmt.Errorf("pg: 读取数据库约束失败: %w", err)
	}
	defer rows.Close()
	out := map[string][]liveConstraint{}
	for rows.Next() {
		var table, conType, onDelete, refTable, def string
		var cols, refCols []string
		if err := rows.Scan(&table, &conType, &onDelete, &refTable, &def, &cols, &refCols); err != nil {
			return nil, fmt.Errorf("pg: 扫描数据库约束失败: %w", err)
		}
		out[table] = append(out[table], liveConstraint{
			conType:  conType,
			onDelete: onDelete,
			refTable: refTable,
			def:      def,
			cols:     cols,
			refCols:  refCols,
		})
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("pg: 读取数据库约束失败: %w", err)
	}
	return out, nil
}

func stripSQLComments(text string) string {
	var b strings.Builder
	b.Grow(len(text))
	inQuote := false
	for i := 0; i < len(text); i++ {
		ch := text[i]
		if ch == '\'' {
			inQuote = !inQuote
			b.WriteByte(ch)
			continue
		}
		if !inQuote && ch == '-' && i+1 < len(text) && text[i+1] == '-' {
			for i < len(text) && text[i] != '\n' {
				i++
			}
			if i < len(text) {
				b.WriteByte('\n')
			}
			continue
		}
		b.WriteByte(ch)
	}
	return b.String()
}

func splitSQLStatements(text string) []string {
	var stmts []string
	var cur strings.Builder
	inQuote := false
	for i := 0; i < len(text); i++ {
		ch := text[i]
		if ch == '\'' {
			inQuote = !inQuote
			cur.WriteByte(ch)
			continue
		}
		if !inQuote && ch == ';' {
			stmts = append(stmts, cur.String())
			cur.Reset()
			continue
		}
		cur.WriteByte(ch)
	}
	if s := strings.TrimSpace(cur.String()); s != "" {
		stmts = append(stmts, s)
	}
	return stmts
}

func splitTopLevelCommas(body string) []string {
	var parts []string
	var cur strings.Builder
	depth := 0
	inQuote := false
	for i := 0; i < len(body); i++ {
		ch := body[i]
		if ch == '\'' {
			inQuote = !inQuote
			cur.WriteByte(ch)
			continue
		}
		if !inQuote {
			switch ch {
			case '(':
				depth++
			case ')':
				if depth > 0 {
					depth--
				}
			case ',':
				if depth == 0 {
					parts = append(parts, cur.String())
					cur.Reset()
					continue
				}
			}
		}
		cur.WriteByte(ch)
	}
	if s := strings.TrimSpace(cur.String()); s != "" {
		parts = append(parts, s)
	}
	return parts
}

func normalizeSpaces(s string) string {
	var b strings.Builder
	inQuote := false
	lastSpace := true
	for i := 0; i < len(s); i++ {
		ch := s[i]
		if ch == '\'' {
			inQuote = !inQuote
			b.WriteByte(ch)
			lastSpace = false
			continue
		}
		if !inQuote && (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') {
			if !lastSpace {
				b.WriteByte(' ')
				lastSpace = true
			}
			continue
		}
		b.WriteByte(ch)
		lastSpace = false
	}
	return strings.TrimSpace(b.String())
}

func parseIdentList(raw string) []string {
	parts := strings.Split(raw, ",")
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		if trimmed := strings.ToLower(strings.TrimSpace(p)); trimmed != "" {
			out = append(out, trimmed)
		}
	}
	return out
}

func splitFields(s string) []string {
	return strings.Fields(s)
}

func containsOutsideQuotes(upper, needle string) bool {
	inQuote := false
	for i := 0; i+len(needle) <= len(upper); i++ {
		if upper[i] == '\'' {
			inQuote = !inQuote
			continue
		}
		if !inQuote && upper[i:i+len(needle)] == needle {
			return true
		}
	}
	return false
}

func containsKeyword(restUpper, kw string) bool {
	if restUpper == "" {
		return false
	}
	padded := " " + restUpper + " "
	return containsOutsideQuotes(padded, " "+kw+" ") || containsOutsideQuotes(padded, " "+kw+"(")
}

func extractParenAfterKeyword(s string, start int) (string, bool) {
	i := start
	for i < len(s) && s[i] != '(' {
		i++
	}
	if i >= len(s) {
		return "", false
	}
	depth := 0
	inQuote := false
	begin := i + 1
	for j := i; j < len(s); j++ {
		ch := s[j]
		if ch == '\'' {
			inQuote = !inQuote
			continue
		}
		if !inQuote {
			if ch == '(' {
				depth++
			} else if ch == ')' {
				depth--
				if depth == 0 {
					return strings.TrimSpace(s[begin:j]), true
				}
			}
		}
	}
	return "", false
}

func extractAllChecks(rest string) []string {
	var checks []string
	upper := strings.ToUpper(rest)
	idx := 0
	for idx < len(upper) {
		pos := strings.Index(upper[idx:], "CHECK")
		if pos < 0 {
			break
		}
		abs := idx + pos
		if abs > 0 && isIdentChar(upper[abs-1]) {
			idx = abs + 5
			continue
		}
		if abs+5 < len(upper) && isIdentChar(upper[abs+5]) {
			idx = abs + 5
			continue
		}
		if expr, ok := extractParenAfterKeyword(rest, abs+5); ok {
			checks = append(checks, expr)
		}
		idx = abs + 5
	}
	return checks
}

func isIdentChar(b byte) bool {
	return (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') || (b >= '0' && b <= '9') || b == '_'
}
