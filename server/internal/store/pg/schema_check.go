package pg

import (
	"context"
	"fmt"
	"regexp"
	"slices"
	"sort"
	"strings"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/BUPT521/zhixin/server/internal/store/db"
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
	columns string
	where   string
}

var (
	createTableHeaderRe = regexp.MustCompile(`(?is)^CREATE TABLE ([a-z_][a-z0-9_]*)\s*\((.*)\)$`)
	createIndexRe       = regexp.MustCompile(`(?is)^CREATE\s+(UNIQUE\s+)?INDEX\s+([a-z_][a-z0-9_]*)\s+ON\s+(?:[a-z_][a-z0-9_]*\.)?([a-z_][a-z0-9_]*)\s*(.*)$`)
	pkConstraintRe      = regexp.MustCompile(`(?is)^PRIMARY\s+KEY\s*\(([^)]+)\)$`)
	uniqueConstraintRe  = regexp.MustCompile(`(?is)^UNIQUE\s*\(([^)]+)\)$`)
	fkRefRe             = regexp.MustCompile(`(?is)\bREFERENCES\s+([a-z_][a-z0-9_]*)\s*\(\s*([a-z_][a-z0-9_]*)\s*\)(?:\s+ON\s+DELETE\s+(CASCADE|SET NULL|RESTRICT|NO ACTION))?`)
	// checkTokenRe 保留运算符与关键字，CHECK 比对因此能区分 a <= 100 与 a > 100。
	// 字符串字面量整体保留，正则里的方括号不会被当成数组。
	checkTokenRe = regexp.MustCompile(`'(?:[^']|'')*'|[a-z_][a-z0-9_]*|[0-9]+(?:\.[0-9]+)?|->>|->|>=|<=|<>|!=|::|=|>|<|~|!~|\(|\)|\[|\]|,`)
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
			columns, where, err := parseIndexTail(match[4])
			if err != nil {
				return nil, fmt.Errorf("schema.sql 索引 %s 无法解析: %w", match[2], err)
			}
			spec.indexes = append(spec.indexes, indexSpec{
				unique:  strings.TrimSpace(match[1]) != "",
				name:    strings.ToLower(match[2]),
				table:   strings.ToLower(match[3]),
				columns: columns,
				where:   where,
			})
			continue
		}
		// 认不出的 CREATE 语句不能静默跳过：核对范围会随 schema.sql 的写法悄悄缩小，
		// 那张表或那条索引整体逃过启动核对（例如写成 CREATE TABLE IF NOT EXISTS）。
		if strings.HasPrefix(trimmed, "CREATE OR REPLACE FUNCTION ") || strings.HasPrefix(trimmed, "CREATE TRIGGER ") {
			continue
		}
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
		if hasKeywordPrefix(upper, "CHECK") || hasKeywordPrefix(upper, "FOREIGN") || hasKeywordPrefix(upper, "CONSTRAINT") || hasKeywordPrefix(upper, "EXCLUDE") {
			if hasKeywordPrefix(upper, "CHECK") {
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
		tbl.checks = append(tbl.checks, extractAllChecks(rest)...)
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
	case "BYTEA":
		return "bytea", true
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
	case "UUID":
		return "uuid", true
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
	columns string
	where   string
}

type liveConstraint struct {
	conType  string // "p", "u", "f", "c"
	onDelete string
	refTable string
	def      string
	cols     []string
	refCols  []string
}

// CheckSchema 在启动时把当前库的表、列类型、可空性、默认值、索引与
// 约束（主键、唯一、外键、CHECK）同 schema.sql 核对一遍。
func (s *Store) CheckSchema(ctx context.Context) error {
	return checkSchema(ctx, s.pool)
}

// CheckSchemaReadOnly 用与服务相同的连接参数和核对规则。单独建连使 ctx
// 同时限制建连与核对时长，所有查询都在同一个只读事务中执行。
func CheckSchemaReadOnly(ctx context.Context, dsn string, opts Options) error {
	cfg, err := pgxpool.ParseConfig(dsn)
	if err != nil {
		return err
	}
	applyPoolOptions(cfg, opts)
	conn, err := pgx.ConnectConfig(ctx, cfg.ConnConfig)
	if err != nil {
		return err
	}
	defer func() { _ = conn.Close(ctx) }()
	return pgx.BeginTxFunc(ctx, conn, pgx.TxOptions{AccessMode: pgx.ReadOnly}, func(tx pgx.Tx) error {
		return checkSchema(ctx, tx)
	})
}

func checkSchema(ctx context.Context, queries db.DBTX) error {
	spec, err := parseSchema(Schema)
	if err != nil {
		return fmt.Errorf("pg: 读 schema.sql 失败: %w", err)
	}
	liveCols, err := loadLiveColumns(ctx, queries)
	if err != nil {
		return err
	}
	liveIndexes, err := loadLiveIndexes(ctx, queries)
	if err != nil {
		return err
	}
	liveCons, err := loadLiveConstraints(ctx, queries)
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
			return fmt.Errorf("pg: 数据库缺少表 %s", table)
		}
		if err := verifyTableColumns(table, wantTbl, cols); err != nil {
			return err
		}
		if err := verifyTableConstraints(table, wantTbl, liveCons[table]); err != nil {
			return err
		}
	}

	for table := range liveCols {
		if _, ok := spec.tables[table]; !ok {
			return fmt.Errorf("pg: 数据库存在 schema.sql 以外的表 %s", table)
		}
	}
	installed, err := db.New(queries).HasServerInstall(ctx)
	if err != nil {
		return fmt.Errorf("pg: 核对建库标记失败: %w", err)
	}
	if !installed {
		return fmt.Errorf("pg: 缺少建库标记")
	}

	for _, wantIdx := range spec.indexes {
		gotIdx, ok := liveIndexes[wantIdx.name]
		if !ok || gotIdx.table != wantIdx.table {
			return fmt.Errorf("pg: 数据库表 %s 缺少索引 %s", wantIdx.table, wantIdx.name)
		}
		if gotIdx.unique != wantIdx.unique {
			return fmt.Errorf("pg: 数据库索引 %s 唯一性不一致（期望 unique=%v，实际=%v）", wantIdx.name, wantIdx.unique, gotIdx.unique)
		}
		if gotIdx.columns != wantIdx.columns {
			return fmt.Errorf("pg: 数据库索引 %s 的列不一致（期望 %s，实际 %s）", wantIdx.name, wantIdx.columns, gotIdx.columns)
		}
		if gotIdx.where != wantIdx.where {
			return fmt.Errorf("pg: 数据库索引 %s 的条件不一致（期望 %s，实际 %s）", wantIdx.name, wantIdx.where, gotIdx.where)
		}
	}
	// 缺少触发器时，后续推送不会登记附件，回收任务可能误删文件。
	var ready bool
	err = queries.QueryRow(ctx, `
 SELECT EXISTS (
   SELECT FROM pg_trigger WHERE tgrelid = 'sync_row'::regclass
     AND tgname = 'sync_row_assets_after_write' AND tgenabled IN ('O','A')
     AND tgfoid = 'refresh_sync_row_assets()'::regprocedure AND tgqual IS NOT NULL
 ) AND EXISTS (
   SELECT FROM pg_constraint WHERE conrelid = 'sync_row_asset'::regclass
     AND confrelid = 'sync_row'::regclass AND contype = 'f' AND confdeltype = 'c'
 )`).Scan(&ready)
	if err != nil {
		return fmt.Errorf("pg: 核对同步附件引用失败: %w", err)
	}
	if !ready {
		return fmt.Errorf("pg: 同步附件引用缺少启用的写入触发器或级联外键")
	}
	return nil
}

func verifyTableColumns(table string, wantTbl *tableSpec, live map[string]liveColumn) error {
	wantNames := make([]string, 0, len(wantTbl.columns))
	for _, wantCol := range wantTbl.columns {
		wantNames = append(wantNames, wantCol.name)
		gotCol, ok := live[wantCol.name]
		if !ok {
			return fmt.Errorf("pg: 数据库表 %s 缺少列 %s", table, wantCol.name)
		}
		if gotCol.dataType != wantCol.dataType {
			return fmt.Errorf("pg: 数据库表 %s.%s 类型不一致（期望 %s，实际 %s）", table, wantCol.name, wantCol.dataType, gotCol.dataType)
		}
		gotNotNull := !gotCol.nullable
		if gotNotNull != wantCol.notNull {
			return fmt.Errorf("pg: 数据库表 %s.%s 可空性不一致（期望 notNull=%v，实际 notNull=%v）", table, wantCol.name, wantCol.notNull, gotNotNull)
		}
		if wantCol.hasDefault != gotCol.hasDefault {
			return fmt.Errorf("pg: 数据库表 %s.%s 默认值设置不一致", table, wantCol.name)
		}
	}
	extra := make([]string, 0, len(live))
	for colName := range live {
		if slices.Contains(wantNames, colName) {
			continue
		}
		extra = append(extra, colName)
	}
	if len(extra) > 0 {
		sort.Strings(extra)
		return fmt.Errorf(
			"pg: 数据库表 %s 存在 schema.sql 以外的列 %s",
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

	// 4. CHECK 约束：两边都规范成同一组词法标记，运算符参与比对。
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
	want := canonicalCheck(wantExpr)
	if want == "" {
		return len(liveDefs) > 0
	}
	for _, def := range liveDefs {
		if canonicalCheck(def) == want {
			return true
		}
	}
	return false
}

// canonicalCheck 把一条 CHECK 表达式规范成排序后的词法标记串，供 schema.sql 的写法
// 与 PostgreSQL 的 constraintdef 直接比较。两边都会遇到 PostgreSQL 的改写：单值
// IN 变 =，多值 IN 变 = ANY (ARRAY[...])，BETWEEN 展开成 >= 与 <=，字面量带 ::type
// 转换；规范时把这几种写法还原成同一组标记，运算符与 and/or 保留，括号、逗号与
// 类型转换不参与比较。标记排序让 AND 两侧换序不算差异，代价是同一张表里两个操作数
// 互换位置也能通过；这比原来的“只比标识符与字面量”严格，运算符方向不会丢。
func canonicalCheck(expr string) string {
	tokens := checkTokenRe.FindAllString(strings.ToLower(expr), -1)
	out := make([]string, 0, len(tokens))
	for i := 0; i < len(tokens); i++ {
		switch tok := tokens[i]; tok {
		case "(", ")", "[", "]", ",", "check", "any", "array":
			continue
		case "::":
			// 跳过类型名；character varying 这类多词类型一次跳完。
			for i+1 < len(tokens) && isCheckTypeWord(tokens[i+1]) {
				i++
			}
		case "in":
			values, next := readCheckList(tokens, i+1)
			if values == nil {
				out = append(out, "in")
				continue
			}
			out = append(out, checkMembership(values)...)
			i = next - 1
		case "=":
			values, next := readCheckAny(tokens, i)
			if values == nil {
				out = append(out, "=")
				continue
			}
			out = append(out, checkMembership(values)...)
			i = next - 1
		case "between":
			// subject BETWEEN low AND high 与 PostgreSQL 的
			// (subject >= low) AND (subject <= high) 归一。
			if len(out) == 0 || i+3 >= len(tokens) || tokens[i+2] != "and" {
				out = append(out, "between")
				continue
			}
			subject := out[len(out)-1]
			out = out[:len(out)-1]
			out = append(out, subject, ">=", tokens[i+1], "and", subject, "<=", tokens[i+3])
			i += 3
		default:
			out = append(out, tok)
		}
	}
	// 先按 and/or 切成比较项，再对比较项排序：比较项内部的顺序保留，因此操作数
	// 与运算符的对应关系不会在排序时丢掉；AND/OR 换序不算差异。连接词跟着后一个
	// 比较项一起保留，and 与 or 不会被当成同一种写法。
	clauses := make([]string, 0, len(out)/3)
	cur := make([]string, 0, 4)
	flush := func() {
		if len(cur) > 0 {
			clauses = append(clauses, strings.Join(cur, " "))
			cur = cur[:0]
		}
	}
	for _, tok := range out {
		if tok == "and" || tok == "or" {
			flush()
			cur = append(cur, tok)
			continue
		}
		cur = append(cur, tok)
	}
	flush()
	sort.Strings(clauses)
	return strings.Join(clauses, "\x00")
}

// checkMembership 把 IN 的值列表归一成与 PostgreSQL 相同的两种形状：一个值用
// 等号，多个值用 in 加各个值。in 标记只参与比较，不是合法的 SQL 写法。
func checkMembership(values []string) []string {
	if len(values) == 1 {
		return []string{"=", values[0]}
	}
	out := make([]string, 0, len(values)+1)
	out = append(out, "in")
	return append(out, values...)
}

// readCheckList 读 IN 后面的 (v1, v2, ...)，返回各值与右括号之后的位置。
func readCheckList(tokens []string, i int) ([]string, int) {
	if i >= len(tokens) || tokens[i] != "(" {
		return nil, i
	}
	i++
	values := make([]string, 0, 4)
	for i < len(tokens) {
		switch tokens[i] {
		case ")":
			return values, i + 1
		case ",":
			i++
		case "::":
			i++
			for i < len(tokens) && isCheckTypeWord(tokens[i]) {
				i++
			}
		default:
			values = append(values, tokens[i])
			i++
			if i < len(tokens) && tokens[i] == "::" {
				i++
				for i < len(tokens) && isCheckTypeWord(tokens[i]) {
					i++
				}
			}
		}
	}
	return nil, i
}

// readCheckAny 读 PostgreSQL 输出的 = ANY (ARRAY[v1, v2, ...])，返回各值与右括号
// 之后的位置；不是这个形状时返回 nil。
func readCheckAny(tokens []string, i int) ([]string, int) {
	j := i + 1
	if j >= len(tokens) || tokens[j] != "any" {
		return nil, i
	}
	j++
	if j >= len(tokens) || tokens[j] != "(" {
		return nil, i
	}
	j++
	if j >= len(tokens) || tokens[j] != "array" {
		return nil, i
	}
	j++
	if j >= len(tokens) || tokens[j] != "[" {
		return nil, i
	}
	j++
	values := make([]string, 0, 4)
	for j < len(tokens) {
		switch tokens[j] {
		case "]":
			j++
			if j < len(tokens) && tokens[j] == ")" {
				j++
			}
			return values, j
		case ",":
			j++
		case "::":
			j++
			for j < len(tokens) && isCheckTypeWord(tokens[j]) {
				j++
			}
		default:
			values = append(values, tokens[j])
			j++
			if j < len(tokens) && tokens[j] == "::" {
				j++
				for j < len(tokens) && isCheckTypeWord(tokens[j]) {
					j++
				}
			}
		}
	}
	return nil, i
}

func isCheckTypeWord(tok string) bool {
	switch tok {
	case "text", "character", "varying", "varchar", "bigint", "integer", "int", "int4",
		"smallint", "numeric", "decimal", "boolean", "bool", "date", "jsonb", "json",
		"timestamptz", "timestamp", "time", "with", "without", "zone", "double",
		"precision", "real":
		return true
	}
	return false
}

func loadLiveColumns(ctx context.Context, queries db.DBTX) (map[string]map[string]liveColumn, error) {
	rows, err := queries.Query(ctx, `SELECT table_name, column_name, data_type, is_nullable, coalesce(column_default, '')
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

func loadLiveIndexes(ctx context.Context, queries db.DBTX) (map[string]liveIndex, error) {
	// pg_get_indexdef 一次给出列、排序方向与谓词，表达式索引也能拿到定义；
	// 只查名字、表与唯一性会漏掉“同名索引建在别的列上”这类漂移。
	rows, err := queries.Query(ctx, `SELECT t.relname, i.relname, ix.indisunique,
			pg_get_indexdef(ix.indexrelid) AS def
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
		var tbl, name, def string
		var uniq bool
		if err := rows.Scan(&tbl, &name, &uniq, &def); err != nil {
			return nil, fmt.Errorf("pg: 扫描数据库索引失败: %w", err)
		}
		columns, where, err := parseIndexTail(def)
		if err != nil {
			return nil, fmt.Errorf("pg: 数据库索引 %s 的定义无法解析: %w", name, err)
		}
		out[name] = liveIndex{table: tbl, unique: uniq, columns: columns, where: where}
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("pg: 读取数据库索引失败: %w", err)
	}
	return out, nil
}

// parseIndexTail 从索引定义里取出列清单与可选谓词。schema.sql 的尾巴是
// “(col, col DESC) WHERE ...”，pg_get_indexdef 的是
// “USING btree (col, col DESC) WHERE ...”，两者都从第一个左括号开始读。
func parseIndexTail(tail string) (columns, where string, err error) {
	open := strings.IndexByte(tail, '(')
	if open < 0 {
		return "", "", fmt.Errorf("没有列清单")
	}
	body, end, ok := extractBalancedParens(tail, open)
	if !ok {
		return "", "", fmt.Errorf("括号不配对")
	}
	columns = canonicalIndexColumns(body)
	rest := strings.TrimSpace(tail[end:])
	if rest == "" {
		return columns, "", nil
	}
	upper := strings.ToUpper(rest)
	pos, skip := 0, len("WHERE ")
	if !strings.HasPrefix(upper, "WHERE ") {
		pos = findOutsideQuotes(upper, " WHERE ")
		skip = len(" WHERE ")
		if pos < 0 {
			return "", "", fmt.Errorf("列清单之后有无法解析的内容: %.60s", rest)
		}
	}
	return columns, canonicalCheck(rest[pos+skip:]), nil
}

// canonicalIndexColumns 把列清单规范成逗号分隔的标记串；列顺序保留，索引按列
// 顺序生效，换序要算差异。每一列借用 CHECK 的规范化，括号、多余空格与 ::type
// 不参与比较，表达式索引因此也能和 PostgreSQL 的打印形式对上；ASC/DESC 与
// NULLS FIRST/LAST 是普通标记，保留在结果里。
func canonicalIndexColumns(body string) string {
	parts := splitTopLevelCommas(body)
	out := make([]string, 0, len(parts))
	for _, part := range parts {
		normalized := canonicalCheck(part)
		if normalized != "" {
			out = append(out, strings.ReplaceAll(normalized, "\x00", " "))
		}
	}
	return strings.Join(out, ", ")
}

// extractBalancedParens 从 open 处的左括号读到配对的右括号，返回括号内文本与
// 右括号之后的位置。字符串字面量里的括号不参与配对。
func extractBalancedParens(s string, open int) (string, int, bool) {
	depth := 0
	inQuote := false
	for i := open; i < len(s); i++ {
		switch s[i] {
		case '\'':
			inQuote = !inQuote
		case '(':
			if !inQuote {
				depth++
			}
		case ')':
			if !inQuote {
				depth--
				if depth == 0 {
					return strings.TrimSpace(s[open+1 : i]), i + 1, true
				}
			}
		}
	}
	return "", 0, false
}

// findOutsideQuotes 返回 needle 在 s 中第一次出现的位置，字符串字面量里的不算。
func findOutsideQuotes(s, needle string) int {
	inQuote := false
	for i := 0; i+len(needle) <= len(s); i++ {
		if s[i] == '\'' {
			inQuote = !inQuote
			continue
		}
		if !inQuote && s[i:i+len(needle)] == needle {
			return i
		}
	}
	return -1
}

func loadLiveConstraints(ctx context.Context, queries db.DBTX) (map[string][]liveConstraint, error) {
	rows, err := queries.Query(ctx, `SELECT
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

// hasKeywordPrefix 报告 s 是否由完整的关键字开头，避免把 checked 或 checksum
// 这类以关键字为前缀的列名当成表级约束。
func hasKeywordPrefix(s, keyword string) bool {
	return strings.HasPrefix(s, keyword) &&
		(len(s) == len(keyword) || !isIdentChar(s[len(keyword)]))
}
