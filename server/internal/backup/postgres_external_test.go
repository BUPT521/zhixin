package backup_test

import (
	"testing"

	"github.com/BUPT521/zhixin/server/internal/backup"
	"github.com/BUPT521/zhixin/server/internal/testutil/pgtest"
)

func init() {
	backup.OpenTestStore = func(t *testing.T, users ...string) *backup.TestStore {
		t.Helper()
		f := pgtest.New(t, users...)
		return &backup.TestStore{Store: f.DB, Objects: f.Objects, Auth: f.DB}
	}
}
