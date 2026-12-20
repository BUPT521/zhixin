package llmproxy_test

import (
	"testing"

	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/testutil/pgtest"
)

func init() {
	llmproxy.OpenTestStore = func(t *testing.T, users ...string) *llmproxy.TestStore {
		t.Helper()
		f := pgtest.New(t, users...)
		return &llmproxy.TestStore{TestBackend: f.DB, SQL: f.SQL}
	}
}
