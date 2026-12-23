package syncsvc_test

import (
	"testing"

	"github.com/BUPT521/zhixin/server/internal/syncsvc"
	"github.com/BUPT521/zhixin/server/internal/testutil/pgtest"
)

func init() {
	syncsvc.OpenTestStore = func(t *testing.T, users ...string) *syncsvc.TestStore {
		t.Helper()
		f := pgtest.New(t, users...)
		return &syncsvc.TestStore{
			Store: f.DB,
			Auth:  f.DB,
		}
	}
}
