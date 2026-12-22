package admin

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
)

// failingKindQuota 只在指定用途上报读取失败，用来走到用量读取的每条错误分支。
type failingKindQuota struct {
	stubQuota
	failKind llmproxy.Kind
}

func (q *failingKindQuota) Used(_ context.Context, _, _ string, kind llmproxy.Kind) (int64, error) {
	if kind == q.failKind {
		return 0, errors.New("pg: boom")
	}
	return q.stubQuota.used[kind], nil
}

// TestAccountUsageFailsPerKind 覆盖今日用量的三处读取：聊天以外的用途读取失败
// 也回 500 internal，不会把某一项当成 0 继续组装。
func TestAccountUsageFailsPerKind(t *testing.T) {
	for _, kind := range []llmproxy.Kind{llmproxy.KindEmbedding, llmproxy.KindPDF} {
		admin := &AccountAdmin{
			accounts:   &stubAccounts{user: auth.User{ID: "u1"}},
			quota:      &failingKindQuota{failKind: kind},
			quotaAdmin: &stubQuotaAdmin{},
			points:     &stubPoints{},
			loc:        time.UTC, now: time.Now, log: discardLog(),
		}
		rec := httptest.NewRecorder()
		admin.Get(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/accounts/u1", nil), "u1")
		if rec.Code != http.StatusInternalServerError || problemCodeOf(t, rec) != "internal" {
			t.Fatalf("用途 %s 读取失败应回 500 internal，得到 %d %s", kind, rec.Code, rec.Body.String())
		}
	}
}

// TestDeleteAccountSucceedsAndReportsErrors 覆盖注销本身的两种结果：清理成功回
// 204 且无正文，其余错误按 500 internal 处理；请求体不是 JSON 时回 400。
func TestDeleteAccountSucceedsAndReportsErrors(t *testing.T) {
	cases := []struct {
		name   string
		body   string
		delErr error
		status int
		code   string
	}{
		{"清理成功", `{"user_id":"u1"}`, nil, http.StatusNoContent, ""},
		{"请求体不是 JSON", `broken`, nil, http.StatusBadRequest, "invalid_request"},
		{"内部错误", `{"user_id":"u1"}`, errors.New("pg: boom"), http.StatusInternalServerError, "internal"},
	}
	for _, tc := range cases {
		admin := &AccountAdmin{
			delete:  func(context.Context, string) error { return tc.delErr },
			maxJSON: 1024, log: discardLog(),
		}
		rec := httptest.NewRecorder()
		admin.DeleteAccount(rec, httptest.NewRequest(http.MethodDelete, "/admin/v1/accounts/u1",
			strings.NewReader(tc.body)), "u1")
		if rec.Code != tc.status {
			t.Fatalf("%s：应回 %d，得到 %d %s", tc.name, tc.status, rec.Code, rec.Body.String())
		}
		if tc.code != "" && problemCodeOf(t, rec) != tc.code {
			t.Fatalf("%s：problem code 应为 %s，得到 %s", tc.name, tc.code, rec.Body.String())
		}
		if tc.status == http.StatusNoContent && rec.Body.Len() != 0 {
			t.Fatalf("%s：204 不应带正文，得到 %q", tc.name, rec.Body.String())
		}
	}
}
