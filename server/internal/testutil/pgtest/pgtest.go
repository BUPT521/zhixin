// Package pgtest 给业务测试提供独立的 PostgreSQL schema，避免并行包互相删表。
package pgtest

import (
	"context"
	"crypto/rand"
	"net/url"
	"os"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/store/pg"
)

type Fixture struct {
	DB      *pg.Store
	SQL     *pgxpool.Pool
	Objects *objectstore.Memory
}

func New(t *testing.T, users ...string) Fixture {
	t.Helper()
	dsn := strings.TrimSpace(os.Getenv("ZHIXIN_TEST_DATABASE_URL"))
	if dsn == "" {
		t.Skip("未设置 ZHIXIN_TEST_DATABASE_URL，跳过 PostgreSQL 业务测试")
	}
	u, err := url.Parse(dsn)
	if err != nil || (u.Scheme != "postgres" && u.Scheme != "postgresql") {
		t.Fatal("ZHIXIN_TEST_DATABASE_URL 必须是 PostgreSQL URL")
	}
	schema := "test_" + strings.ToLower(rand.Text())
	q := u.Query()
	q.Set("search_path", schema)
	u.RawQuery = q.Encode()
	ctx := t.Context()
	pool, err := pgxpool.New(ctx, u.String())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(pool.Close)
	if _, err := pool.Exec(ctx, "CREATE SCHEMA "+schema); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if _, err := pool.Exec(context.Background(), "DROP SCHEMA "+schema+" CASCADE"); err != nil {
			t.Error(err)
		}
	})
	objects := objectstore.NewMemory()
	db, err := pg.Open(ctx, u.String(), pg.Options{Objects: objects, MaxConns: 6})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(db.Close)
	if err := db.ApplySchema(ctx); err != nil {
		t.Fatal(err)
	}
	if len(users) > 0 {
		if _, err := pool.Exec(ctx, "INSERT INTO app_user(id,password_hash) SELECT unnest($1::text[]), 'test'", users); err != nil {
			t.Fatal(err)
		}
	}
	return Fixture{DB: db, SQL: pool, Objects: objects}
}
