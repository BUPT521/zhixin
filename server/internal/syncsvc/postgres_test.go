package syncsvc

import (
	"testing"

	"github.com/BUPT521/zhixin/server/internal/auth"
)

type TestStore struct {
	Store
	Auth auth.Store
}

// 由外部测试包装配，避免业务包反向导入 pg。
var OpenTestStore func(*testing.T, ...string) *TestStore
