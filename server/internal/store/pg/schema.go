package pg

import (
	"context"
	_ "embed"
	"errors"
	"fmt"
)

// Schema 是 PostgreSQL 的完整表结构，建表时一并写入实例标记。
//
//go:embed schema.sql
var Schema string

// ApplySchema 只初始化没有表的命名空间。建表失败时回滚全部改动。
func (s *Store) ApplySchema(ctx context.Context) error {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return fmt.Errorf("pg: 开启建表事务失败: %w", err)
	}
	defer func() { _ = tx.Rollback(ctx) }()
	var occupied bool
	if err := tx.QueryRow(ctx,
		"SELECT EXISTS (SELECT FROM information_schema.tables WHERE table_schema = current_schema())",
	).Scan(&occupied); err != nil {
		return fmt.Errorf("pg: 检查空库失败: %w", err)
	}
	if occupied {
		return errors.New("pg: 建表失败，ZHIXIN_APPLY_SCHEMA 只允许用于空库")
	}
	if _, err := tx.Exec(ctx, Schema); err != nil {
		return fmt.Errorf("pg: 建表失败: %w", err)
	}
	return tx.Commit(ctx)
}

// HasInstallMarker 供启动和对象存储对账核对实例标记。
func (s *Store) HasInstallMarker(ctx context.Context) (bool, error) {
	return s.q.HasServerInstall(ctx)
}
