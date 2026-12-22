package admin_test

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/admin"
	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/retention"
	"github.com/BUPT521/zhixin/server/internal/testutil/pgtest"
)

// TestRetentionAdminReportsSeededDays 用真实 PostgreSQL 覆盖留存报告：区间补零
// 到请求天数、匿名安装与登录账号分列、版本平台分布与功能使用窗口都按契约组装。
func TestRetentionAdminReportsSeededDays(t *testing.T) {
	now := time.Now().UTC()
	today := now.Format(time.DateOnly)
	yesterday := now.AddDate(0, 0, -1).Format(time.DateOnly)
	f := pgtest.New(t, "u1")
	if err := f.DB.RecordInstallActive(t.Context(), "h1", today, "0.3.0", "android",
		[]string{"library", "search"}); err != nil {
		t.Fatalf("记今天的匿名活跃：%v", err)
	}
	if err := f.DB.RecordInstallActive(t.Context(), "h2", yesterday, "0.2.0", "ios",
		[]string{"library"}); err != nil {
		t.Fatalf("记昨天的匿名活跃：%v", err)
	}
	if err := f.DB.MarkUserActive(t.Context(), "u1", today); err != nil {
		t.Fatalf("记账号活跃：%v", err)
	}
	handler := admin.NewRetentionAdmin(retention.NewReporter(f.DB, time.UTC), discardLog())

	t.Run("七天区间", func(t *testing.T) {
		rec := httptest.NewRecorder()
		handler.Report(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/retention", nil),
			api.GetAdminV1RetentionParams{Days: ptr(7)})
		if rec.Code != http.StatusOK {
			t.Fatalf("留存报告应回 200，得到 %d：%s", rec.Code, rec.Body.String())
		}
		report := decodeBody[api.AdminRetentionReport](t, rec)
		if report.Days != 7 || report.Timezone != "UTC" || len(report.Daily) != 7 {
			t.Fatalf("报告区间不对：days=%d tz=%q daily=%d", report.Days, report.Timezone, len(report.Daily))
		}
		if last := report.Daily[6]; last.Day.String() != today || last.Devices != 1 ||
			last.Installs != 1 || last.Users != 1 {
			t.Fatalf("今天这一行不对：%+v", last)
		}
		if prev := report.Daily[5]; prev.Day.String() != yesterday || prev.Devices != 1 ||
			prev.Installs != 1 || prev.Users != 0 {
			t.Fatalf("昨天这一行不对：%+v", prev)
		}
		if len(report.Cohorts) != 2 {
			t.Fatalf("两天的首次安装应各成一批：%+v", report.Cohorts)
		}
		versions := map[string]int64{}
		for _, v := range report.Versions {
			versions[v.Label] = v.Installs
		}
		if versions["0.3.0"] != 1 || versions["0.2.0"] != 1 {
			t.Fatalf("版本分布不对：%+v", report.Versions)
		}
		platforms := map[string]int64{}
		for _, v := range report.Platforms {
			platforms[v.Label] = v.Installs
		}
		if platforms["android"] != 1 || platforms["ios"] != 1 {
			t.Fatalf("平台分布不对：%+v", report.Platforms)
		}
		if len(report.FeatureWindows) != 2 || report.FeatureWindows[0].Days != 7 ||
			report.FeatureWindows[1].Days != 28 {
			t.Fatalf("功能窗口应固定为 7 天与 28 天：%+v", report.FeatureWindows)
		}
		if len(report.FeatureDaily) != 7 || report.FeatureDaily[6].ActiveInstalls != 1 {
			t.Fatalf("逐日功能使用不对：%+v", report.FeatureDaily)
		}
		library := featureUsed(t, report.Features, "library")
		if library.UsedInstalls != 2 || library.ActiveInstalls != 2 {
			t.Fatalf("功能使用口径不对：%+v", library)
		}
		if w := report.ActiveWindows; w.Devices7d != 2 || w.Installs7d != 2 || w.Users7d != 1 ||
			w.Devices28d != 2 || w.Users28d != 1 {
			t.Fatalf("周月活去重计数不对：%+v", w)
		}
	})

	t.Run("缺省三十天与天数越界", func(t *testing.T) {
		rec := httptest.NewRecorder()
		handler.Report(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/retention", nil),
			api.GetAdminV1RetentionParams{})
		report := decodeBody[api.AdminRetentionReport](t, rec)
		if report.Days != retention.ReportDefaultDays || len(report.Daily) != retention.ReportDefaultDays {
			t.Fatalf("缺省区间应为 %d 天：%d", retention.ReportDefaultDays, report.Days)
		}
		for _, days := range []int{0, -1, retention.ReportMaxDays + 1} {
			rec = httptest.NewRecorder()
			handler.Report(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/retention", nil),
				api.GetAdminV1RetentionParams{Days: ptr(days)})
			if rec.Code != http.StatusBadRequest || problemCodeOf(t, rec) != "invalid_request" {
				t.Fatalf("天数 %d 应回 400 invalid_request，得到 %d %s", days, rec.Code, rec.Body.String())
			}
		}
	})
}

// featureUsed 从功能使用清单里取出一个功能的计数。
func featureUsed(t *testing.T, rows []api.AdminFeatureUsage, feature string) api.AdminFeatureUsage {
	t.Helper()
	for _, row := range rows {
		if row.Feature == feature {
			return row
		}
	}
	t.Fatalf("功能使用清单里没有 %s：%+v", feature, rows)
	return api.AdminFeatureUsage{}
}

// failingSource 是一个总在开启只读快照时失败的读取源，用来覆盖报告失败回 500
// 的分支，不必再建一个数据库 schema。
type failingSource struct{ err error }

func (s failingSource) BeginRetentionRead(context.Context) (retention.Reader, func(), error) {
	return nil, func() {}, s.err
}

// TestRetentionAdminReportsStoreFailure 核对读库失败回 500 internal，而不是把空
// 报告当成正常结果。
func TestRetentionAdminReportsStoreFailure(t *testing.T) {
	handler := admin.NewRetentionAdmin(
		retention.NewReporter(failingSource{err: errors.New("pg: boom")}, time.UTC), discardLog())
	rec := httptest.NewRecorder()
	handler.Report(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/retention", nil),
		api.GetAdminV1RetentionParams{Days: ptr(7)})
	if rec.Code != http.StatusInternalServerError || problemCodeOf(t, rec) != "internal" {
		t.Fatalf("读库失败应回 500 internal，得到 %d %s", rec.Code, rec.Body.String())
	}
}
