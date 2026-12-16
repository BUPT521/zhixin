package retention

import (
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

type TestStore struct {
	TestBackend
	SQL *pgxpool.Pool
}
type TestBackend interface {
	Store
	Reader
}

// 由外部测试包装配，避免业务包反向导入 pg。
var OpenTestStore func(*testing.T, ...string) *TestStore

func (s *TestStore) count(t *testing.T, query string, args ...any) int {
	t.Helper()
	var n int
	if err := s.SQL.QueryRow(t.Context(), query, args...).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}
func (s *TestStore) hasDay(t *testing.T, kind, id, day string) bool {
	t.Helper()
	if kind == "users" {
		return s.count(t, "SELECT count(*) FROM user_active WHERE user_id=$1 AND day=$2", id, day) > 0
	}
	return s.count(t, "SELECT count(*) FROM install_active WHERE install_hash=$1 AND day=$2", id, day) > 0
}
