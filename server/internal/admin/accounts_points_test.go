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
		points:   points, loc: time.UTC, now: time.Now, log: discardLog(),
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
		points:   points, loc: time.UTC, now: time.Now, log: discardLog(),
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
	a := &AccountAdmin{points: disabled, log: discardLog()}
	view, err := a.pointsView(t.Context(), "u1", "2026-12-22")
	if err != nil {
		t.Fatalf("pointsView: %v", err)
	}
	if view.Enabled || view.Remaining != nil || view.SyncedAt != nil || view.Charges == nil ||
		len(view.Charges) != 0 || disabled.chargeLimit != 0 {
		t.Fatalf("未开通收款时视图应全空且不查流水：%+v", view)
	}

	// 开通了收款但余额副本还没有建立：只给当天核销，余额与快照时刻省略。
	partial := &stubPoints{view: llmproxy.PointsView{Charged: 5, ChargedKnown: true}}
	a = &AccountAdmin{points: partial, log: discardLog()}
	view, err = a.pointsView(t.Context(), "u1", "2026-12-22")
	if err != nil {
		t.Fatalf("pointsView: %v", err)
	}
	if !view.Enabled || view.ChargedToday != 5 || view.Remaining != nil || view.SyncedAt != nil {
		t.Fatalf("余额未知时只应给已核销积分：%+v", view)
	}
	if partial.chargeLimit != maxCharges {
		t.Fatalf("开通收款时应查最近 %d 条流水：%d", maxCharges, partial.chargeLimit)
	}
}

// TestAccountPointsViewReportsReadFailures 核对读积分与读流水失败都把错误交给
// 调用方，由处理器回 500。
func TestAccountPointsViewReportsReadFailures(t *testing.T) {
	cases := []struct {
		name   string
		points *stubPoints
	}{
		{"积分读取失败", &stubPoints{viewErr: errors.New("pg: boom")}},
		{"流水读取失败", &stubPoints{view: llmproxy.PointsView{ChargedKnown: true}, chargeErr: errors.New("pg: boom")}},
	}
	for _, tc := range cases {
		a := &AccountAdmin{points: tc.points, log: discardLog()}
		if _, err := a.pointsView(t.Context(), "u1", "2026-12-22"); err == nil {
			t.Fatalf("%s：应把读取错误交给调用方", tc.name)
		}
	}
}
