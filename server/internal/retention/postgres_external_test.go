package retention_test

import (
	"testing"

	"github.com/BUPT521/zhixin/server/internal/retention"
	"github.com/BUPT521/zhixin/server/internal/testutil/pgtest"
)

func init() {
	retention.OpenTestStore = func(t *testing.T, users ...string) *retention.TestStore {
		t.Helper()
		f := pgtest.New(t, users...)
		return &retention.TestStore{TestBackend: f.DB, SQL: f.SQL}
	}
}
