package admin

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
)

// TestAccountListRejectsOutOfRangeParams 守住分页与搜索词的校验发生在读库之前：
// 参数越界回 400 invalid_request，存储一次都不该被调用。
func TestAccountListRejectsOutOfRangeParams(t *testing.T) {
	accounts := &stubAccounts{listErr: errors.New("参数越界时不应读库")}
	admin := &AccountAdmin{accounts: accounts, quotaAdmin: &stubQuotaAdmin{}, log: discardLog()}
	cases := []struct {
		name   string
		params api.GetAdminV1AccountsParams
	}{
		{"条数为零", api.GetAdminV1AccountsParams{Limit: ptr(0)}},
		{"条数超上限", api.GetAdminV1AccountsParams{Limit: ptr(MaxLimit + 1)}},
		{"偏移为负", api.GetAdminV1AccountsParams{Offset: ptr(-1)}},
		{"偏移超上限", api.GetAdminV1AccountsParams{Offset: ptr(MaxOffset + 1)}},
		{"搜索词过长", api.GetAdminV1AccountsParams{Query: ptr(strings.Repeat("知", MaxQuery+1))}},
		{"搜索词含空字节", api.GetAdminV1AccountsParams{Query: ptr("a\x00b")}},
	}
	for _, tc := range cases {
		rec := httptest.NewRecorder()
		admin.List(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/accounts", nil), tc.params)
		if rec.Code != http.StatusBadRequest || problemCodeOf(t, rec) != "invalid_request" {
			t.Fatalf("%s：应回 400 invalid_request，得到 %d %s", tc.name, rec.Code, rec.Body.String())
		}
	}
}

// TestAccountListReportsStoreFailures 核对列表的两次读库失败都回 500 internal，
// 且响应里不带底层错误文本。
func TestAccountListReportsStoreFailures(t *testing.T) {
	cases := []struct {
		name     string
		accounts *stubAccounts
		quota    *stubQuotaAdmin
	}{
		{"账号读取失败", &stubAccounts{listErr: errors.New("pg: boom")}, &stubQuotaAdmin{}},
		{"额度读取失败", &stubAccounts{}, &stubQuotaAdmin{readErr: errors.New("pg: boom")}},
	}
	for _, tc := range cases {
		admin := &AccountAdmin{accounts: tc.accounts, quotaAdmin: tc.quota, log: discardLog()}
		rec := httptest.NewRecorder()
		admin.List(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/accounts", nil), api.GetAdminV1AccountsParams{})
		if rec.Code != http.StatusInternalServerError || problemCodeOf(t, rec) != "internal" {
			t.Fatalf("%s：应回 500 internal，得到 %d %s", tc.name, rec.Code, rec.Body.String())
		}
		if strings.Contains(rec.Body.String(), "boom") {
			t.Fatalf("%s：响应不应带出底层错误：%s", tc.name, rec.Body.String())
		}
	}
}

// TestAccountListEmptyPage 核对没有任何账号时回空数组而不是 null，搜索词去掉
// 首尾空白之后再交给存储。
func TestAccountListEmptyPage(t *testing.T) {
	accounts := &stubAccounts{records: nil, total: 0}
	admin := &AccountAdmin{accounts: accounts, quotaAdmin: &stubQuotaAdmin{}, log: discardLog()}
	rec := httptest.NewRecorder()
	admin.List(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/accounts", nil),
		api.GetAdminV1AccountsParams{Query: ptr("  spaced  ")})
	if rec.Code != http.StatusOK {
		t.Fatalf("空列表应回 200，得到 %d", rec.Code)
	}
	if !strings.Contains(rec.Body.String(), `"data":[]`) {
		t.Fatalf("空列表应回空数组：%s", rec.Body.String())
	}
	if accounts.lastQuery != "spaced" {
		t.Fatalf("搜索词应去掉首尾空白：%q", accounts.lastQuery)
	}
	if accounts.lastLimit != DefaultLimit || accounts.lastOffset != 0 {
		t.Fatalf("缺省分页应为 %d/0：%d/%d", DefaultLimit, accounts.lastLimit, accounts.lastOffset)
	}
}
