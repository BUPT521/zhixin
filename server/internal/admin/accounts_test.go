package admin

import (
	"context"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/auth"
)

// TestDeleteAccountReportsBusyAsConflict 守住管理后台注销的两种前置结果：这个账号
// 有云端写入在途时回 409 conflict（注销要等它们结束再试），账号已经不存在时回 404。
func TestDeleteAccountReportsBusyAsConflict(t *testing.T) {
	cases := []struct {
		name   string
		del    error
		status int
		code   string
	}{
		{"有写在途", ErrAccountBusy, http.StatusConflict, "conflict"},
		{"账号不存在", auth.ErrNotFound, http.StatusNotFound, "not_found"},
	}
	for _, tc := range cases {
		a := &AccountAdmin{
			delete:  func(context.Context, string) error { return tc.del },
			maxJSON: 1024,
			log:     slog.New(slog.NewTextHandler(io.Discard, nil)),
		}
		req := httptest.NewRequest(http.MethodDelete, "/admin/v1/accounts/u1",
			strings.NewReader(`{"user_id":"u1"}`))
		rec := httptest.NewRecorder()
		a.DeleteAccount(rec, req, "u1")
		if rec.Code != tc.status {
			t.Fatalf("%s：状态码应为 %d，得到 %d", tc.name, tc.status, rec.Code)
		}
		if body := rec.Body.String(); !strings.Contains(body, `"`+tc.code+`"`) {
			t.Fatalf("%s：problem code 应为 %s，得到 %s", tc.name, tc.code, body)
		}
	}
}

// TestDeleteAccountRejectsMismatchedUserID 守住请求体里的编号必须与路径一致：
// 编号看错时不会删掉另一个账号。
func TestDeleteAccountRejectsMismatchedUserID(t *testing.T) {
	a := &AccountAdmin{
		delete:  func(context.Context, string) error { t.Fatal("编号不一致时不应执行注销"); return nil },
		maxJSON: 1024,
		log:     slog.New(slog.NewTextHandler(io.Discard, nil)),
	}
	req := httptest.NewRequest(http.MethodDelete, "/admin/v1/accounts/u1",
		strings.NewReader(`{"user_id":"u2"}`))
	rec := httptest.NewRecorder()
	a.DeleteAccount(rec, req, "u1")
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("编号不一致应回 400，得到 %d", rec.Code)
	}
}
