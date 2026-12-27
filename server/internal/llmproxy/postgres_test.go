package llmproxy

import (
	"context"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/jackc/pgx/v5/pgxpool"
)

type TestStore struct {
	TestBackend
	SQL *pgxpool.Pool
}

type TestBackend interface {
	InstanceUsed(context.Context, string) (int64, error)
	SetProviderBudget(int64)
	auth.Store
	Catalog
	QuotaStore
	quotaLimits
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
func (s *TestStore) seedAccount(t *testing.T, id string) string {
	t.Helper()
	if _, err := s.SQL.Exec(t.Context(), "INSERT INTO app_user(id,password_hash) VALUES ($1,'test')", id); err != nil {
		t.Fatal(err)
	}
	return id
}
