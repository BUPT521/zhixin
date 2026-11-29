package pg

import (
	"context"
	"fmt"
	"regexp"
	"sort"
	"strings"

	"github.com/BUPT521/zhixin/server/internal/store"
)

// schema.sql 的建表语句总是固定写法：表名单独一行，列名以两个空格开头，续行缩进
// 更多或直接写约束。这里只认这种写法，读不懂时让启动停下，而不是带着一份猜测的
// 结构继续运行。
var (
	createTableLine = regexp.MustCompile(`^CREATE TABLE ([a-z_][a-z0-9_]*) \($`)
	columnLine      = regexp.MustCompile(`^  ([a-z_][a-z0-9_]*)[[:space:]]`)
)

// constraintWords 是表定义里可能出现在两个空格之后、但不是列名的关键字。
var constraintWords = map[string]bool{
	"constraint": true,
	"primary":    true,
	"unique":     true,
	"foreign":    true,
	"check":      true,
	"exclude":    true,
}

// parseSchema 读出 schema.sql 里每张表的列名，供启动核对。
func parseSchema(text string) (map[string][]string, error) {
	tables := map[string][]string{}
	var current string
	lastLine := 0
	for index, raw := range strings.Split(text, "\n") {
		line := raw
		if comment := strings.Index(line, "--"); comment >= 0 {
			line = line[:comment]
		}
		trimmed := strings.TrimSpace(line)
		if current == "" {
			if match := createTableLine.FindStringSubmatch(trimmed); match != nil {
				current = match[1]
				lastLine = index + 1
				tables[current] = nil
			}
			continue
		}
		if trimmed == ");" {
			current = ""
			continue
		}
		match := columnLine.FindStringSubmatch(raw)
		if match == nil {
			continue
		}
		name := match[1]
		if constraintWords[name] {
			continue
		}
		tables[current] = append(tables[current], name)
	}
	if current != "" {
		return nil, fmt.Errorf("第 %d 行的 CREATE TABLE 没有结束", lastLine)
	}
	if len(tables) == 0 {
		return nil, fmt.Errorf("schema.sql 里没有读出任何表")
	}
	for name, columns := range tables {
		if len(columns) == 0 {
			return nil, fmt.Errorf("schema.sql 里 %s 没有读出任何列", name)
		}
	}
	return tables, nil
}

// liveColumn 是数据库当前的一列；用于判断多出来的列会不会挡住写入。
type liveColumn struct {
	nullable   bool
	hasDefault bool
}

// CheckSchema 在启动时把数据库的表与列和 schema.sql 核对一遍。
//
// 开发阶段不写迁移，表结构变化要在部署之前手工补齐（ADR-0001、ADR-0057），而
// 自动部署只替换可执行文件。漏掉一步时，缺少的列、或者 readonly 代码不再写入
// 但数据库里仍不允许空且没有默认值的旧列，都会让某个接口在运行时返回 500；
// 在这里拒绝启动，自动部署会把上一份可执行文件换回来（ADR-0096）。
func (s *Store) CheckSchema(ctx context.Context) error {
	want, err := parseSchema(store.Schema)
	if err != nil {
		return fmt.Errorf("pg: 读 schema.sql 失败: %w", err)
	}
	rows, err := s.pool.Query(ctx, `SELECT table_name, column_name, is_nullable, coalesce(column_default, '')
		FROM information_schema.columns
		WHERE table_schema = current_schema()`)
	if err != nil {
		return fmt.Errorf("pg: 读取数据库结构失败: %w", err)
	}
	defer rows.Close()
	live := map[string]map[string]liveColumn{}
	for rows.Next() {
		var table, column, nullable, defaultValue string
		if err := rows.Scan(&table, &column, &nullable, &defaultValue); err != nil {
			return fmt.Errorf("pg: 读取数据库结构失败: %w", err)
		}
		if live[table] == nil {
			live[table] = map[string]liveColumn{}
		}
		live[table][column] = liveColumn{
			nullable:   nullable == "YES",
			hasDefault: defaultValue != "",
		}
	}
	if err := rows.Err(); err != nil {
		return fmt.Errorf("pg: 读取数据库结构失败: %w", err)
	}
	names := make([]string, 0, len(want))
	for name := range want {
		names = append(names, name)
	}
	sort.Strings(names)
	for _, table := range names {
		columns, ok := live[table]
		if !ok {
			return fmt.Errorf("pg: 数据库缺少表 %s，按 server/运维手册.md 第 4 节补齐表结构之后再启动", table)
		}
		for _, column := range want[table] {
			if _, ok := columns[column]; !ok {
				return fmt.Errorf("pg: 数据库表 %s 缺少列 %s，按 server/运维手册.md 第 4 节补齐表结构之后再启动", table, column)
			}
		}
		extra := make([]string, 0, len(columns))
		for column, state := range columns {
			if state.nullable || state.hasDefault {
				continue
			}
			if sliceContains(want[table], column) {
				continue
			}
			extra = append(extra, column)
		}
		if len(extra) > 0 {
			sort.Strings(extra)
			return fmt.Errorf(
				"pg: 数据库表 %s 的列 %s 不允许空且没有默认值，schema.sql 里已经没有这一列；"+
					"按 server/运维手册.md 第 4 节删除旧列之后再启动",
				table, strings.Join(extra, "、"))
		}
	}
	return nil
}

func sliceContains(values []string, want string) bool {
	for _, value := range values {
		if value == want {
			return true
		}
	}
	return false
}
