package auth_test

import (
	"testing"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/testutil/pgtest"
)

func init() {
	auth.OpenTestStore = func(t *testing.T, users ...string) *auth.TestStore {
		t.Helper()
		f := pgtest.New(t, users...)
		return &auth.TestStore{Store: f.DB, SQL: f.SQL}
	}
}
