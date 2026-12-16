package blobs

import (
	"testing"

	"github.com/BUPT521/zhixin/server/internal/auth"
)

type TestStore struct {
	Auth auth.Store
	Store
}

// 由外部测试包装配，避免业务包反向导入 pg。
var OpenTestStore func(*testing.T, ...string) *TestStore
