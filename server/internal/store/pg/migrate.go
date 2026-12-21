package pg

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"log/slog"
	"time"

	"github.com/jackc/pgx/v5"
)

const migrationAdvisoryLockKey = "zhixin_schema_migrations"

// ApplySchema 在空库上按 schema.sql 建表，并写入建库标记与基线迁移记录。
func (s *Store) ApplySchema(ctx context.Context) error {
	if _, err := s.pool.Exec(ctx, Schema); err != nil {
		return fmt.Errorf("pg: 建表失败: %w", err)
	}
	if err := s.seedInstallAndMigrations(ctx); err != nil {
		return err
	}
	return nil
}

func (s *Store) seedInstallAndMigrations(ctx context.Context) error {
	installID, err := randomHex16()
	if err != nil {
		return fmt.Errorf("pg: 生成建库标记失败: %w", err)
	}
	if _, err := s.pool.Exec(ctx,
		`INSERT INTO server_install (id, install_id) VALUES (1, $1) ON CONFLICT (id) DO NOTHING`,
		installID,
	); err != nil {
		return fmt.Errorf("pg: 写入建库标记失败: %w", err)
	}
	migrations, err := Migrations()
	if err != nil {
		return err
	}
	for _, m := range migrations {
		if _, err := s.pool.Exec(ctx,
			`INSERT INTO schema_migrations (version, name) VALUES ($1, $2) ON CONFLICT (version) DO NOTHING`,
			m.Version, m.Name,
		); err != nil {
			return fmt.Errorf("pg: 登记迁移 %d_%s 失败: %w", m.Version, m.Name, err)
		}
	}
	return nil
}

// Migrate 在 PostgreSQL 咨询锁下按版本号顺序执行尚未应用的 SQL 迁移（Z12、ADR-0102）。
//
// 为防止把刚创建、尚未初始化的空白库或误连接的空库默默迁出一套新表（Z10），如果
// 库里既没有 schema_migrations 也没有 app_user，直接报错退出，新库必须先通过
// ApplySchema（或手工执行 schema.sql）完成建库。对尚未建 schema_migrations 但已有
// app_user 的 schema 34 存量库，先登记基线版本 1，再在事务里顺序执行后续迁移。
func (s *Store) Migrate(ctx context.Context) (int, error) {
	migrations, err := Migrations()
	if err != nil {
		return 0, err
	}
	conn, err := s.pool.Acquire(ctx)
	if err != nil {
		return 0, fmt.Errorf("pg: 获取迁移连接失败: %w", err)
	}
	defer conn.Release()

	if _, err := conn.Exec(ctx, `SELECT pg_advisory_lock(hashtext($1))`, migrationAdvisoryLockKey); err != nil {
		return 0, fmt.Errorf("pg: 获取迁移锁失败: %w", err)
	}
	defer func() {
		unlockCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Second)
		defer cancel()
		if _, err := conn.Exec(unlockCtx, `SELECT pg_advisory_unlock(hashtext($1))`, migrationAdvisoryLockKey); err != nil {
			s.logger().Error("unlock schema migrations", slog.String("error", err.Error()))
			_ = conn.Conn().Close(unlockCtx)
		}
	}()

	var hasMigrationsTable, hasAppUser bool
	if err := conn.QueryRow(ctx,
		`SELECT to_regclass(current_schema() || '.schema_migrations') IS NOT NULL,
		        to_regclass(current_schema() || '.app_user') IS NOT NULL`,
	).Scan(&hasMigrationsTable, &hasAppUser); err != nil {
		return 0, fmt.Errorf("pg: 检查迁移基线失败: %w", err)
	}
	if !hasMigrationsTable && !hasAppUser {
		return 0, errors.New("pg: 数据库为空，首次建表需先启用 ZHIXIN_APPLY_SCHEMA=1 或执行 schema.sql")
	}

	if !hasMigrationsTable {
		if _, err := conn.Exec(ctx, `CREATE TABLE IF NOT EXISTS schema_migrations (
  version     INTEGER PRIMARY KEY CHECK (version > 0),
  name        TEXT NOT NULL,
  applied_at  TIMESTAMPTZ NOT NULL DEFAULT now()
)`); err != nil {
			return 0, fmt.Errorf("pg: 创建 schema_migrations 失败: %w", err)
		}
	}

	applied, err := loadAppliedMigrations(ctx, conn)
	if err != nil {
		return 0, err
	}
	if len(applied) == 0 && hasAppUser && len(migrations) > 0 {
		// 存量 schema 34 数据库尚无迁移表：先验证或补齐版本 1 基线记录，再顺序应用后续迁移。
		base := migrations[0]
		if _, err := conn.Exec(ctx,
			`INSERT INTO schema_migrations (version, name) VALUES ($1, $2) ON CONFLICT (version) DO NOTHING`,
			base.Version, base.Name,
		); err != nil {
			return 0, fmt.Errorf("pg: 登记存量库基线迁移 %d_%s 失败: %w", base.Version, base.Name, err)
		}
		applied[base.Version] = base.Name
	}

	ran := 0
	for _, m := range migrations {
		if existing, ok := applied[m.Version]; ok {
			if existing != m.Name {
				return ran, fmt.Errorf("pg: 迁移版本 %d 名称不一致，库里是 %q，当前文件是 %q", m.Version, existing, m.Name)
			}
			continue
		}
		tx, err := conn.BeginTx(ctx, pgx.TxOptions{})
		if err != nil {
			return ran, fmt.Errorf("pg: 开启迁移 %d_%s 事务失败: %w", m.Version, m.Name, err)
		}
		if _, err := tx.Exec(ctx, m.SQL); err != nil {
			_ = tx.Rollback(ctx)
			return ran, fmt.Errorf("pg: 执行迁移 %d_%s 失败: %w", m.Version, m.Name, err)
		}
		if _, err := tx.Exec(ctx,
			`INSERT INTO schema_migrations (version, name) VALUES ($1, $2)`,
			m.Version, m.Name,
		); err != nil {
			_ = tx.Rollback(ctx)
			return ran, fmt.Errorf("pg: 记录迁移 %d_%s 失败: %w", m.Version, m.Name, err)
		}
		if err := tx.Commit(ctx); err != nil {
			return ran, fmt.Errorf("pg: 提交迁移 %d_%s 失败: %w", m.Version, m.Name, err)
		}
		ran++
		s.logger().Info("applied database migration",
			slog.Int("version", m.Version),
			slog.String("name", m.Name),
		)
	}
	return ran, nil
}

func (s *Store) logger() *slog.Logger {
	if s.log != nil {
		return s.log
	}
	return slog.Default()
}

func loadAppliedMigrations(ctx context.Context, conn interface {
	Query(context.Context, string, ...any) (pgx.Rows, error)
}) (map[int]string, error) {
	rows, err := conn.Query(ctx, `SELECT version, name FROM schema_migrations ORDER BY version`)
	if err != nil {
		return nil, fmt.Errorf("pg: 读取 schema_migrations 失败: %w", err)
	}
	defer rows.Close()
	out := map[int]string{}
	for rows.Next() {
		var version int
		var name string
		if err := rows.Scan(&version, &name); err != nil {
			return nil, fmt.Errorf("pg: 扫描 schema_migrations 失败: %w", err)
		}
		out[version] = name
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("pg: 读取 schema_migrations 失败: %w", err)
	}
	return out, nil
}

// HasInstallMarker 报告当前库是否存在建库标记，供对象存储对账防误删核对（Z10）。
func (s *Store) HasInstallMarker(ctx context.Context) (bool, error) {
	return s.q.HasServerInstall(ctx)
}

func randomHex16() (string, error) {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", err
	}
	return hex.EncodeToString(b[:]), nil
}
