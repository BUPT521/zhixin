package admin

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
)

// TestAccountPutQuotaRejectsInvalidInput 覆盖额度保存的校验：请求体不合法、备注
// 超长、积分越界与账号不存在都在写库之前拒绝。
func TestAccountPutQuotaRejectsInvalidInput(t *testing.T) {
	cases := []struct {
		name    string
		user    auth.User
		userErr error
		body    string
		status  int
		code    string
		detail  string
	}{
		{"账号不存在", auth.User{}, auth.ErrNotFound, `{"daily_points":10}`,
			http.StatusNotFound, "not_found", ""},
		{"请求体不是 JSON", auth.User{ID: "u1"}, nil, `not json`,
			http.StatusBadRequest, "invalid_request", ""},
		{"请求体带未知字段", auth.User{ID: "u1"}, nil, `{"daily_points":10,"extra":1}`,
			http.StatusBadRequest, "invalid_request", ""},
		{"备注超长", auth.User{ID: "u1"}, nil,
			`{"daily_points":10,"note":"` + strings.Repeat("知", maxNote+1) + `"}`,
			http.StatusBadRequest, "invalid_request", "note is too long"},
		{"积分为零", auth.User{ID: "u1"}, nil, `{"daily_points":0}`,
			http.StatusBadRequest, "invalid_request", "daily_points"},
		{"积分为负", auth.User{ID: "u1"}, nil, `{"daily_points":-3}`,
			http.StatusBadRequest, "invalid_request", "daily_points"},
		{"积分超上限", auth.User{ID: "u1"}, nil,
			`{"daily_points":` + strconv.FormatInt(config.MaxDailyFreePoints+1, 10) + `}`,
			http.StatusBadRequest, "invalid_request", "daily_points"},
	}
	for _, tc := range cases {
		admin := &AccountAdmin{
			accounts:   &stubAccounts{user: tc.user, userErr: tc.userErr},
			quotaAdmin: &stubQuotaAdmin{},
			maxJSON:    1 << 20, log: discardLog(),
		}
		rec := httptest.NewRecorder()
		admin.PutQuota(rec, httptest.NewRequest(http.MethodPut, "/admin/v1/accounts/u1/quota",
			strings.NewReader(tc.body)), "u1")
		if rec.Code != tc.status || problemCodeOf(t, rec) != tc.code {
			t.Fatalf("%s：应回 %d %s，得到 %d %s", tc.name, tc.status, tc.code, rec.Code, rec.Body.String())
		}
		if tc.detail != "" && !strings.Contains(rec.Body.String(), tc.detail) {
			t.Fatalf("%s：响应应说明原因 %q：%s", tc.name, tc.detail, rec.Body.String())
		}
	}
}

// TestAccountPutQuotaReportsStoreFailures 核对保存额度与读回覆盖行的失败都回 500
// internal，且不会把底层错误文本带给客户端。
func TestAccountPutQuotaReportsStoreFailures(t *testing.T) {
	base := func() *AccountAdmin {
		return &AccountAdmin{
			accounts: &stubAccounts{user: auth.User{ID: "u1"}},
			quotaAdmin: &stubQuotaAdmin{
				overrides: map[string]llmproxy.QuotaOverride{"u1": {DailyPoints: ptr(int64(10))}},
			},
			maxJSON: 1 << 20, log: discardLog(),
		}
	}
	cases := []struct {
		name   string
		mutate func(*AccountAdmin)
	}{
		{"保存额度失败", func(a *AccountAdmin) { a.quotaAdmin.(*stubQuotaAdmin).setErr = errors.New("pg: boom") }},
		{"写后读回账号失败", func(a *AccountAdmin) { a.accounts.(*stubAccounts).identErr = errors.New("pg: boom") }},
		{"读回覆盖行失败", func(a *AccountAdmin) { a.quotaAdmin.(*stubQuotaAdmin).readErr = errors.New("pg: boom") }},
	}
	for _, tc := range cases {
		admin := base()
		tc.mutate(admin)
		rec := httptest.NewRecorder()
		admin.PutQuota(rec, httptest.NewRequest(http.MethodPut, "/admin/v1/accounts/u1/quota",
			strings.NewReader(`{"daily_points":10}`)), "u1")
		if rec.Code != http.StatusInternalServerError || problemCodeOf(t, rec) != "internal" {
			t.Fatalf("%s：应回 500 internal，得到 %d %s", tc.name, rec.Code, rec.Body.String())
		}
		if strings.Contains(rec.Body.String(), "boom") {
			t.Fatalf("%s：响应不应带出底层错误：%s", tc.name, rec.Body.String())
		}
	}
}

// TestAccountPutQuotaSavesDailyPoints 用替身核对写入参数：提交的积分与备注原样
// 交给存储，响应取回读到的覆盖行，备注去掉首尾空白。
func TestAccountPutQuotaSavesDailyPoints(t *testing.T) {
	updated := timeOf(2026, time.December, 22, 9)
	quota := &stubQuotaAdmin{overrides: map[string]llmproxy.QuotaOverride{
		"u1": {DailyPoints: ptr(int64(25)), Note: "手动", UpdatedAt: updated},
	}}
	admin := &AccountAdmin{
		accounts:   &stubAccounts{user: auth.User{ID: "u1"}},
		quotaAdmin: quota, maxJSON: 1 << 20, log: discardLog(),
	}
	rec := httptest.NewRecorder()
	admin.PutQuota(rec, httptest.NewRequest(http.MethodPut, "/admin/v1/accounts/u1/quota",
		strings.NewReader(`{"daily_points":25,"note":"  手动  "}`)), "u1")
	if rec.Code != http.StatusOK {
		t.Fatalf("保存额度应回 200，得到 %d：%s", rec.Code, rec.Body.String())
	}
	if quota.setUser != "u1" || quota.setDaily == nil || *quota.setDaily != 25 || quota.setNote != "手动" {
		t.Fatalf("传给存储的参数不对：user=%q daily=%v note=%q", quota.setUser, quota.setDaily, quota.setNote)
	}
	view := decodeBody[api.AdminAccount](t, rec)
	if view.Quota.DailyPoints != 25 || view.Quota.Note != "手动" ||
		view.Quota.UpdatedAt == nil || !view.Quota.UpdatedAt.Equal(updated) {
		t.Fatalf("响应应取回读到的覆盖行：%+v", view.Quota)
	}
}

// TestAccountDeleteQuotaReportsMissingAccountAndFailure 核对清除额度时分不清账号
// 与存储故障：账号不存在回 404，写库失败回 500。
func TestAccountDeleteQuotaReportsMissingAccountAndFailure(t *testing.T) {
	cases := []struct {
		name     string
		userErr  error
		clearErr error
		status   int
		code     string
	}{
		{"账号不存在", auth.ErrNotFound, nil, http.StatusNotFound, "not_found"},
		{"写库失败", nil, errors.New("pg: boom"), http.StatusInternalServerError, "internal"},
	}
	for _, tc := range cases {
		admin := &AccountAdmin{
			accounts:   &stubAccounts{user: auth.User{ID: "u1"}, userErr: tc.userErr},
			quotaAdmin: &stubQuotaAdmin{clearErr: tc.clearErr},
			log:        discardLog(),
		}
		rec := httptest.NewRecorder()
		admin.DeleteQuota(rec, httptest.NewRequest(http.MethodDelete, "/admin/v1/accounts/u1/quota", nil), "u1")
		if rec.Code != tc.status || problemCodeOf(t, rec) != tc.code {
			t.Fatalf("%s：应回 %d %s，得到 %d %s", tc.name, tc.status, tc.code, rec.Code, rec.Body.String())
		}
	}
}
