package feedback_test

import (
	"testing"

	"github.com/BUPT521/zhixin/server/internal/feedback"
	"github.com/BUPT521/zhixin/server/internal/testutil/pgtest"
)

func init() {
	feedback.OpenTestStore = func(t *testing.T, users ...string) *feedback.TestStore {
		t.Helper()
		f := pgtest.New(t, users...)
		return &feedback.TestStore{Repository: f.DB}
	}
}
