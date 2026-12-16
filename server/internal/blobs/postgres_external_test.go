package blobs_test

import (
	"testing"

	"github.com/BUPT521/zhixin/server/internal/store/pg"

	"github.com/BUPT521/zhixin/server/internal/blobs"
	"github.com/BUPT521/zhixin/server/internal/testutil/pgtest"
)

func init() {
	blobs.OpenTestStore = func(t *testing.T, users ...string) *blobs.TestStore {
		t.Helper()
		f := pgtest.New(t, users...)
		return &blobs.TestStore{Auth: f.DB, Store: pg.NewBlobStore(f.DB)}
	}
}
