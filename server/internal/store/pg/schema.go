// schema.sql、迁移脚本与 store.go 原先单独成包，服务端只剩 pg 这一处使用方，\n// 表结构与迁移入口随 pg 一起收拢。
package pg

import (
	"embed"
	"fmt"
	"io/fs"
	"sort"
	"strconv"
	"strings"
)

// Schema 是 PostgreSQL 的当前完整表结构；新建库时整份执行，并登记已有迁移与建库标记。
//
//go:embed schema.sql
var Schema string

//go:embed migrations/*.sql
var migrationFiles embed.FS

// Migration 描述一条按版本号顺序执行的 SQL 迁移。
type Migration struct {
	Version int
	Name    string
	SQL     string
}

// Migrations 按版本号升序返回全部嵌入的 SQL 迁移脚本。
func Migrations() ([]Migration, error) {
	entries, err := fs.ReadDir(migrationFiles, "migrations")
	if err != nil {
		return nil, fmt.Errorf("store: 读取迁移目录失败: %w", err)
	}
	out := make([]Migration, 0, len(entries))
	for _, entry := range entries {
		if entry.IsDir() || !strings.HasSuffix(entry.Name(), ".sql") {
			continue
		}
		base := strings.TrimSuffix(entry.Name(), ".sql")
		numStr, name, ok := strings.Cut(base, "_")
		if !ok || name == "" {
			return nil, fmt.Errorf("store: 迁移文件名 %q 不符合 <版本>_<名称>.sql 约定", entry.Name())
		}
		version, err := strconv.Atoi(numStr)
		if err != nil || version <= 0 {
			return nil, fmt.Errorf("store: 迁移文件名 %q 的版本号无效", entry.Name())
		}
		raw, err := migrationFiles.ReadFile("migrations/" + entry.Name())
		if err != nil {
			return nil, fmt.Errorf("store: 读取迁移 %q 失败: %w", entry.Name(), err)
		}
		out = append(out, Migration{
			Version: version,
			Name:    name,
			SQL:     string(raw),
		})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Version < out[j].Version })
	for i := 1; i < len(out); i++ {
		if out[i].Version == out[i-1].Version {
			return nil, fmt.Errorf("store: 迁移版本号 %d 重复", out[i].Version)
		}
	}
	return out, nil
}
