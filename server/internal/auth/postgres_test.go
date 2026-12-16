package auth

import (
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

type TestStore struct {
	Store
	SQL *pgxpool.Pool
}

// 由外部测试包装配，避免业务包反向导入 pg。
var OpenTestStore func(*testing.T, ...string) *TestStore
