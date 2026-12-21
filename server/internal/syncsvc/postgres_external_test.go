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
			SetLegacyBaseline: func(t *testing.T, userID string, legacy bool) {
				t.Helper()
				if _, err := f.SQL.Exec(t.Context(),
					`UPDATE sync_account SET legacy_baseline = $2 WHERE user_id = $1`,
					userID, legacy); err != nil {
					t.Fatalf("set legacy_baseline for %s: %v", userID, err)
				}
			},
		}
	}
}
