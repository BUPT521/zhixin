package llmproxy

import (
	"io"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/jackc/pgx/v5/pgxpool"
)

type TestStore struct {
	TestBackend
	SQL   *pgxpool.Pool
	Cache *TestCache
}

type TestCache struct {
	SQL     *pgxpool.Pool
	Objects objectstore.Store
	CacheBackend
}

type CacheBackend interface {
	EmbeddingCache
	cacheLimits
}

type TestBackend interface {
	auth.Store
	Catalog
	QuotaStore
	quotaLimits
	UsageStore
	CacheUsageStore
	KeyUsageStore
}

// 由外部测试包装配，避免业务包反向导入 pg。
var OpenTestStore func(*testing.T, ...string) *TestStore

func (s *TestStore) setDailyLimit(t *testing.T, user string, points int64) {
	t.Helper()
	if err := s.SetQuotaOverride(t.Context(), user, &points, ""); err != nil {
		t.Fatal(err)
	}
}
func (c *TestCache) bytes(t *testing.T) int64 {
	t.Helper()
	var n int64
	if err := c.SQL.QueryRow(t.Context(), "SELECT coalesce(sum(bytes),0) FROM embedding_vector").Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}
func (c *TestCache) text(t *testing.T, h string) (string, bool) {
	t.Helper()
	r, _, err := c.Objects.Open(t.Context(), objectstore.ChunkKey(h))
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	b, err := io.ReadAll(r)
	return string(b), err == nil
}

func (s *TestStore) seedAccount(t *testing.T, id string) string {
	t.Helper()
	if _, err := s.SQL.Exec(t.Context(), "INSERT INTO app_user(id,password_hash) VALUES ($1,'test')", id); err != nil {
		t.Fatal(err)
	}
	return id
}
