package syncsvc

import (
	"testing"

	"github.com/BUPT521/zhixin/server/internal/auth"
)

type TestStore struct {
	Store
	Auth auth.Store

	// SetLegacyBaseline 直接改 sync_account.legacy_baseline，模拟迁移 0023
	// 给升级前已有云端行的账号打上的标记；由外部测试用真实 PostgreSQL 装配。
	SetLegacyBaseline func(t *testing.T, userID string, legacy bool)
}

// 由外部测试包装配，避免业务包反向导入 pg。
var OpenTestStore func(*testing.T, ...string) *TestStore
