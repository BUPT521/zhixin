package admin

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
)

// TestAccountGetReportsFailures 覆盖详情链路上的每一处读取失败都回 500 internal，
// 响应里不带底层错误文本。
func TestAccountGetReportsFailures(t *testing.T) {
	cases := []struct {
		name     string
		accounts *stubAccounts
		quota    *stubQuota
		admin    *stubQuotaAdmin
		points   *stubPoints
	}{
		{"账号读取失败", &stubAccounts{userErr: errors.New("pg: boom")}, &stubQuota{}, &stubQuotaAdmin{}, &stubPoints{}},
		{"登录方式读取失败", &stubAccounts{user: auth.User{ID: "u1"}, identErr: errors.New("pg: boom")}, &stubQuota{}, &stubQuotaAdmin{}, &stubPoints{}},
		{"额度读取失败", &stubAccounts{user: auth.User{ID: "u1"}}, &stubQuota{}, &stubQuotaAdmin{readErr: errors.New("pg: boom")}, &stubPoints{}},
		{"用量读取失败", &stubAccounts{user: auth.User{ID: "u1"}}, &stubQuota{usedErr: errors.New("pg: boom")}, &stubQuotaAdmin{}, &stubPoints{}},
		{"积分读取失败", &stubAccounts{user: auth.User{ID: "u1"}}, &stubQuota{}, &stubQuotaAdmin{}, &stubPoints{viewErr: errors.New("pg: boom")}},
		{"流水读取失败", &stubAccounts{user: auth.User{ID: "u1"}}, &stubQuota{}, &stubQuotaAdmin{},
			&stubPoints{view: llmproxy.PointsView{ChargedKnown: true}, chargeErr: errors.New("pg: boom")}},
	}
	for _, tc := range cases {
		admin := &AccountAdmin{
			accounts: tc.accounts, quota: tc.quota, quotaAdmin: tc.admin,
			points: tc.points, grants: &stubPointGranter{}, loc: time.UTC, now: time.Now, log: discardLog(),
		}
		rec := httptest.NewRecorder()
		admin.Get(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/accounts/u1", nil), "u1")
		if rec.Code != http.StatusInternalServerError || problemCodeOf(t, rec) != "internal" {
			t.Fatalf("%s：应回 500 internal，得到 %d %s", tc.name, rec.Code, rec.Body.String())
		}
		if body := rec.Body.String(); strings.Contains(body, "boom") {
			t.Fatalf("%s：响应不应带出底层错误：%s", tc.name, body)
		}
	}
}

// TestIdentityKindMapsEveryStoredKind 守住登录方式种类的转换：表结构的 check 约束
// 目前只放 email，但转换函数为手机号与微信留了位置，未知种类原样透传。
func TestIdentityKindMapsEveryStoredKind(t *testing.T) {
	for kind, want := range map[string]api.IdentityKind{
		auth.KindEmail:  api.Email,
		auth.KindPhone:  api.Phone,
		auth.KindWechat: api.Wechat,
		"github":        api.IdentityKind("github"),
	} {
		if got := identityKind(kind); got != want {
			t.Errorf("identityKind(%q) = %q，应为 %q", kind, got, want)
		}
	}
}

// TestEffectiveLimitPrefersOverride 守住生效额度：有覆盖用覆盖，没有用默认。
func TestEffectiveLimitPrefersOverride(t *testing.T) {
	if got := effectiveLimit(nil, 100); got != 100 {
		t.Fatalf("没有覆盖时应取默认值，得到 %d", got)
	}
	if got := effectiveLimit(ptr(int64(7)), 100); got != 7 {
		t.Fatalf("有覆盖时应取覆盖值，得到 %d", got)
	}
	zero := int64(0)
	if got := effectiveLimit(&zero, 100); got != 0 {
		t.Fatalf("覆盖值为零时应取零而不是默认值，得到 %d", got)
	}
}
