package admin

import (
	"bytes"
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

// TestAccountRefreshPointsReportsDisabledAndUpstream 覆盖“刷新余额”的三种前置
// 结果：账号不存在回 404，实例没有开通收款回 409，上游查询失败回 502。
func TestAccountRefreshPointsReportsDisabledAndUpstream(t *testing.T) {
	cases := []struct {
		name    string
		userErr error
		points  *stubPoints
		status  int
		code    string
	}{
		{"账号不存在", auth.ErrNotFound, &stubPoints{enabled: true}, http.StatusNotFound, "not_found"},
		{"没有开通收款", nil, &stubPoints{enabled: false}, http.StatusConflict, "conflict"},
		{"上游查询失败", nil, &stubPoints{enabled: true, refreshErr: errors.New("nowpay: boom")},
			http.StatusBadGateway, "upstream_failed"},
	}
	for _, tc := range cases {
		admin := &AccountAdmin{
			accounts: &stubAccounts{user: auth.User{ID: "u1"}, userErr: tc.userErr},
			points:   tc.points, loc: time.UTC, now: time.Now, log: discardLog(),
		}
		rec := httptest.NewRecorder()
		admin.RefreshPoints(rec, httptest.NewRequest(http.MethodPost, "/admin/v1/accounts/u1/points/refresh", nil), "u1")
		if rec.Code != tc.status || problemCodeOf(t, rec) != tc.code {
			t.Fatalf("%s：应回 %d %s，得到 %d %s", tc.name, tc.status, tc.code, rec.Code, rec.Body.String())
		}
		if strings.Contains(rec.Body.String(), "boom") {
			t.Fatalf("%s：响应不应带出底层错误：%s", tc.name, rec.Body.String())
		}
		if tc.userErr != nil && tc.points.refreshUser != "" {
			t.Fatalf("%s：账号不存在时不应查询余额", tc.name)
		}
	}
}

// TestAccountRefreshPointsReturnsView 覆盖刷新成功：返回刷新后的积分视图，
// 余额、快照时刻与最近流水都带到响应里，流水条数上限为 maxCharges。
func TestAccountRefreshPointsReturnsView(t *testing.T) {
	synced := timeOf(2026, time.December, 22, 9)
	charge := llmproxy.PointCharge{
		ID: "c1", Day: timeOf(2026, time.December, 22, 0), Points: 3, CostMicroYuan: 900,
		Status: "succeeded", CreatedAt: timeOf(2026, time.December, 22, 8), UpdatedAt: synced,
	}
	points := &stubPoints{
		enabled: true,
		view: llmproxy.PointsView{Charged: 12, Remaining: 34, ChargedKnown: true,
			RemainingKnown: true, SyncedAt: synced},
		charges: []llmproxy.PointCharge{charge},
	}
	admin := &AccountAdmin{
		accounts: &stubAccounts{user: auth.User{ID: "u1"}},
		points:   points, grants: &stubPointGranter{}, loc: time.UTC, now: time.Now, log: discardLog(),
	}
	rec := httptest.NewRecorder()
	admin.RefreshPoints(rec, httptest.NewRequest(http.MethodPost, "/admin/v1/accounts/u1/points/refresh", nil), "u1")
	if rec.Code != http.StatusOK {
		t.Fatalf("刷新应回 200，得到 %d：%s", rec.Code, rec.Body.String())
	}
	view := decodeBody[api.AdminAccountPoints](t, rec)
	if !view.Enabled || view.ChargedToday != 12 || view.Remaining == nil || *view.Remaining != 34 ||
		view.SyncedAt == nil || !view.SyncedAt.Equal(synced) {
		t.Fatalf("积分视图不对：%+v", view)
	}
	if len(view.Charges) != 1 || view.Charges[0].Id != "c1" || view.Charges[0].Points != 3 ||
		view.Charges[0].CostMicroYuan != 900 || view.Charges[0].Status != "succeeded" ||
		view.Charges[0].Day.String() != "2026-12-22" {
		t.Fatalf("核销流水不对：%+v", view.Charges)
	}
	if points.refreshUser != "u1" || points.chargeLimit != maxCharges {
		t.Fatalf("刷新账号与流水条数不对：user=%q limit=%d", points.refreshUser, points.chargeLimit)
	}
}

// TestAccountRefreshPointsReportsViewFailure 核对刷新成功之后读积分视图失败回
// 500 internal。
func TestAccountRefreshPointsReportsViewFailure(t *testing.T) {
	points := &stubPoints{enabled: true, chargeErr: errors.New("pg: boom"),
		view: llmproxy.PointsView{ChargedKnown: true}}
	admin := &AccountAdmin{
		accounts: &stubAccounts{user: auth.User{ID: "u1"}},
		points:   points, grants: &stubPointGranter{}, loc: time.UTC, now: time.Now, log: discardLog(),
	}
	rec := httptest.NewRecorder()
	admin.RefreshPoints(rec, httptest.NewRequest(http.MethodPost, "/admin/v1/accounts/u1/points/refresh", nil), "u1")
	if rec.Code != http.StatusInternalServerError || problemCodeOf(t, rec) != "internal" {
		t.Fatalf("应回 500 internal，得到 %d %s", rec.Code, rec.Body.String())
	}
}

// TestAccountPointsViewCoversOptionalFields 直接核对积分视图的组装：没有开通收款
// 时只看当天核销并不查流水，余额与快照时刻未知时省略而不是写零。
func TestAccountPointsViewCoversOptionalFields(t *testing.T) {
	disabled := &stubPoints{}
	a := &AccountAdmin{points: disabled, grants: &stubPointGranter{}, log: discardLog()}
	view, err := a.pointsView(t.Context(), "u1", "2026-12-22")
	if err != nil {
		t.Fatalf("pointsView: %v", err)
	}
	if view.Enabled || view.Remaining != nil || view.SyncedAt != nil || view.Charges == nil ||
		len(view.Charges) != 0 || disabled.chargeLimit != 0 || view.Grants == nil || len(view.Grants) != 0 {
		t.Fatalf("未开通收款时视图应全空且不查流水：%+v", view)
	}

	// 开通了收款但余额副本还没有建立：只给当天核销，余额与快照时刻省略。
	partial := &stubPoints{view: llmproxy.PointsView{Charged: 5, ChargedKnown: true, GrantTotal: 20, GrantRemaining: 15, GrantUsedToday: 5, GrantWaivedToday: 2}}
	a = &AccountAdmin{points: partial, grants: &stubPointGranter{}, log: discardLog()}
	view, err = a.pointsView(t.Context(), "u1", "2026-12-22")
	if err != nil {
		t.Fatalf("pointsView: %v", err)
	}
	if !view.Enabled || view.ChargedToday != 5 || view.Remaining != nil || view.SyncedAt != nil ||
		view.GrantTotal != 20 || view.GrantRemaining != 15 || view.GrantUsedToday != 5 || view.GrantWaivedToday != 2 {
		t.Fatalf("余额未知时只应给已核销积分与赠送池：%+v", view)
	}
	if partial.chargeLimit != maxCharges {
		t.Fatalf("开通收款时应查最近 %d 条流水：%d", maxCharges, partial.chargeLimit)
	}
}

// TestAccountPointsViewReportsReadFailures 核对读积分、读发放流水与读核销流水失败都把错误交给
// 调用方，由处理器回 500。
func TestAccountPointsViewReportsReadFailures(t *testing.T) {
	cases := []struct {
		name   string
		points *stubPoints
		grants *stubPointGranter
	}{
		{"积分读取失败", &stubPoints{viewErr: errors.New("pg: boom")}, &stubPointGranter{}},
		{"发放流水读取失败", &stubPoints{}, &stubPointGranter{listErr: errors.New("pg: boom")}},
		{"流水读取失败", &stubPoints{view: llmproxy.PointsView{ChargedKnown: true}, chargeErr: errors.New("pg: boom")}, &stubPointGranter{}},
	}
	for _, tc := range cases {
		a := &AccountAdmin{points: tc.points, grants: tc.grants, log: discardLog()}
		if _, err := a.pointsView(t.Context(), "u1", "2026-12-22"); err == nil {
			t.Fatalf("%s：应把读取错误交给调用方", tc.name)
		}
	}
}

func TestAccountGrantPointsValidationAndErrors(t *testing.T) {
	cases := []struct {
		name    string
		userErr error
		grants  *stubPointGranter
		body    string
		status  int
		code    string
	}{
		{"账号不存在", auth.ErrNotFound, &stubPointGranter{}, `{"points":10,"request_id":"r1","note":"测试"}`, http.StatusNotFound, "not_found"},
		{"空请求号", nil, &stubPointGranter{}, `{"points":10,"request_id":"  ","note":"测试"}`, http.StatusBadRequest, "invalid_request"},
		{"请求号过长", nil, &stubPointGranter{}, `{"points":10,"request_id":"` + strings.Repeat("a", 65) + `","note":"测试"}`, http.StatusBadRequest, "invalid_request"},
		{"空备注", nil, &stubPointGranter{}, `{"points":10,"request_id":"r1","note":"  "}`, http.StatusBadRequest, "invalid_request"},
		{"备注过长", nil, &stubPointGranter{}, `{"points":10,"request_id":"r1","note":"` + strings.Repeat("长", 201) + `"}`, http.StatusBadRequest, "invalid_request"},
		{"非正积分", nil, &stubPointGranter{}, `{"points":0,"request_id":"r1","note":"测试"}`, http.StatusBadRequest, "invalid_request"},
		{"超上限积分", nil, &stubPointGranter{}, `{"points":1000001,"request_id":"r1","note":"测试"}`, http.StatusBadRequest, "invalid_request"},
		{"未知字段", nil, &stubPointGranter{}, `{"points":1,"request_id":"r1","note":"测试","extra":true}`, http.StatusBadRequest, "invalid_request"},
		{"存储判账号不存在", nil, &stubPointGranter{grantErr: auth.ErrNotFound}, `{"points":10,"request_id":"r1","note":"测试"}`, http.StatusNotFound, "not_found"},
		{"幂等号冲突", nil, &stubPointGranter{grantErr: llmproxy.ErrGrantConflict}, `{"points":10,"request_id":"r1","note":"测试"}`, http.StatusConflict, "conflict"},
		{"累计超限", nil, &stubPointGranter{grantErr: llmproxy.ErrGrantLimitExceeded}, `{"points":10,"request_id":"r1","note":"测试"}`, http.StatusConflict, "conflict"},
		{"存储失败", nil, &stubPointGranter{grantErr: errors.New("pg: secret boom")}, `{"points":10,"request_id":"r1","note":"测试"}`, http.StatusInternalServerError, "internal"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			a := &AccountAdmin{
				accounts: &stubAccounts{user: auth.User{ID: "u1"}, userErr: tc.userErr},
				points:   &stubPoints{}, grants: tc.grants, loc: time.UTC, now: time.Now, log: discardLog(), maxJSON: 4096,
			}
			req := httptest.NewRequest(http.MethodPost, "/admin/v1/accounts/u1/points/grants", bytes.NewBufferString(tc.body))
			rec := httptest.NewRecorder()
			a.GrantPoints(rec, req, "u1")
			if rec.Code != tc.status || problemCodeOf(t, rec) != tc.code {
				t.Fatalf("应回 %d %s，得到 %d %s", tc.status, tc.code, rec.Code, rec.Body.String())
			}
			if strings.Contains(rec.Body.String(), "secret boom") {
				t.Fatalf("响应不应泄露底层错误：%s", rec.Body.String())
			}
		})
	}
}

func TestAccountGrantPointsSuccess(t *testing.T) {
	createdAt := timeOf(2026, time.December, 29, 12)
	grants := &stubPointGranter{
		grant:   llmproxy.PointGrant{ID: "pg_1", RequestID: "r1", Points: 100, Note: "内测", CreatedAt: createdAt},
		created: true,
		grants:  []llmproxy.PointGrant{{ID: "pg_1", RequestID: "r1", Points: 100, Note: "内测", CreatedAt: createdAt}},
	}
	points := &stubPoints{view: llmproxy.PointsView{GrantTotal: 100, GrantRemaining: 100, GrantUsedToday: 0}}
	a := &AccountAdmin{
		accounts: &stubAccounts{user: auth.User{ID: "u1"}},
		points:   points, grants: grants, loc: time.UTC, now: time.Now, log: discardLog(), maxJSON: 4096,
	}
	req := httptest.NewRequest(http.MethodPost, "/admin/v1/accounts/u1/points/grants",
		bytes.NewBufferString(`{"points":100,"request_id":" r1 ","note":" 内测 "}`))
	rec := httptest.NewRecorder()
	a.GrantPoints(rec, req, "u1")
	if rec.Code != http.StatusOK {
		t.Fatalf("发放应回 200，得到 %d：%s", rec.Code, rec.Body.String())
	}
	if grants.lastUser != "u1" || grants.lastReqID != "r1" || grants.lastPoints != 100 || grants.lastNote != "内测" || grants.lastLimit != maxGrants {
		t.Fatalf("发放参数不对：%+v", grants)
	}
	view := decodeBody[api.AdminAccountPoints](t, rec)
	if view.Enabled || view.GrantTotal != 100 || view.GrantRemaining != 100 || view.GrantUsedToday != 0 ||
		len(view.Grants) != 1 || view.Grants[0].Id != "pg_1" || view.Grants[0].Points != 100 || view.Grants[0].Note != "内测" {
		t.Fatalf("响应视图不对：%+v", view)
	}
}
