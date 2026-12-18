package server

import (
	"context"
	"net/http"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
)

// TestAdminRetentionShowsAnonymousAndAccountActivity 核对后台留存视图：需要管理
// 令牌、按区间补零、匿名安装与登录账号分开计数，并且匿名安装的队列留存按首次
// 出现日分组。
func TestAdminRetentionShowsAnonymousAndAccountActivity(t *testing.T) {
	h := newHarness(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken})
	ctx := context.Background()
	loc := h.cfg.Location
	day := func(offset int) string {
		return time.Now().In(loc).AddDate(0, 0, offset).Format("2006-01-02")
	}

	// 一个安装前天第一次出现、今天回来；另一个安装今天第一次出现。
	for _, row := range []struct{ hash, day string }{
		{"hash-a", day(-2)},
		{"hash-a", day(0)},
		{"hash-b", day(0)},
	} {
		if err := h.stores.Retention.MarkInstallActive(ctx, row.hash, row.day); err != nil {
			t.Fatalf("mark install: %v", err)
		}
	}
	// 注册流程里读了一次 /v1/me，鉴权中间件因此已经记下这个账号今天的活跃。
	h.register("retention@example.test")

	var report api.AdminRetentionReport
	if code := h.json("GET", "/admin/v1/retention?days=7", testAdminToken, nil, &report); code != http.StatusOK {
		t.Fatalf("retention: %d", code)
	}
	if report.Days != 7 || len(report.Daily) != 7 {
		t.Fatalf("应返回 7 天且每天一行，得到 days=%d rows=%d", report.Days, len(report.Daily))
	}
	last := report.Daily[6]
	if last.Day.Time.Format("2006-01-02") != day(0) || last.Installs != 2 || last.Users != 1 {
		t.Fatalf("今天应有两个匿名安装与一个登录账号，得到 %+v", last)
	}
	if first := report.Daily[0]; first.Day.Time.Format("2006-01-02") != day(-6) || first.Installs != 0 {
		t.Fatalf("区间第一天应为空，得到 %+v", first)
	}
	if len(report.Cohorts) != 2 {
		t.Fatalf("前天与今天各有一批首次出现，得到 %+v", report.Cohorts)
	}
	older := report.Cohorts[0]
	if older.FirstDay.Time.Format("2006-01-02") != day(-2) || older.Installs != 1 || older.Returned7d != 1 {
		t.Fatalf("前天的安装今天回来，应算一次一周留存，得到 %+v", older)
	}
	if older.Returned28d != 1 {
		t.Fatalf("一周内回来也在一月之内，得到 %+v", older)
	}
	if newer := report.Cohorts[1]; newer.Installs != 1 || newer.Returned7d != 0 {
		t.Fatalf("今天第一次出现不应算回访，得到 %+v", newer)
	}
}

// TestAdminRetentionRejectsBadInput 核对越界天数与缺少令牌的响应，页面据此显示
// 原因而不是空表。
func TestAdminRetentionRejectsBadInput(t *testing.T) {
	h := newHarness(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken})
	for _, days := range []string{"0", "-1", "181"} {
		if code := h.json("GET", "/admin/v1/retention?days="+days, testAdminToken, nil, nil); code != http.StatusBadRequest {
			t.Fatalf("days=%s 应返回 400，得到 %d", days, code)
		}
	}
	if code := h.json("GET", "/admin/v1/retention", "", nil, nil); code != http.StatusUnauthorized {
		t.Fatalf("没有管理令牌应返回 401，得到 %d", code)
	}
}

// TestAdminRetentionEmpty 核对空库的留存统计：没有活跃数据时每天
// 都补零，队列为空，页面显示“暂无数据”而不是读取失败。
func TestAdminRetentionEmpty(t *testing.T) {
	h := newHarness(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken})
	var report api.AdminRetentionReport
	if code := h.json("GET", "/admin/v1/retention", testAdminToken, nil, &report); code != http.StatusOK {
		t.Fatalf("retention: %d", code)
	}
	if report.Days != 30 || len(report.Daily) != 30 || len(report.Cohorts) != 0 {
		t.Fatalf("默认区间应为 30 天且没有队列，得到 days=%d rows=%d cohorts=%d",
			report.Days, len(report.Daily), len(report.Cohorts))
	}
}

// TestAdminRetentionShowsProfileFeatureUsageAndWindows 核对 ADR-0138 的派生统计：
// 版本与平台按区间去重、功能使用率的安装级分母含仅上报功能的登录设备、固定
// 7/28 天窗口与所选区间的逐日趋势都从同一份留存报告返回。
func TestAdminRetentionShowsProfileFeatureUsageAndWindows(t *testing.T) {
	h := newHarness(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken})
	ctx := context.Background()
	loc := h.cfg.Location
	day := func(offset int) string {
		return time.Now().In(loc).AddDate(0, 0, offset).Format("2006-01-02")
	}
	// 昨天一个旧版本安装回来；今天同一安装升级到新版本，另一个安装今天首次出现。
	if err := h.stores.Retention.RecordInstallActive(ctx, "install-a", day(-1), "0.4.0", "android", []string{"search"}); err != nil {
		t.Fatalf("seed yesterday: %v", err)
	}
	if err := h.stores.Retention.RecordInstallActive(ctx, "install-a", day(0), "1.0.0", "android", []string{"records", "search"}); err != nil {
		t.Fatalf("seed install-a: %v", err)
	}
	if err := h.stores.Retention.RecordInstallActive(ctx, "install-b", day(0), "1.0.0", "ios", []string{"records"}); err != nil {
		t.Fatalf("seed install-b: %v", err)
	}
	// 登录设备只上报功能位：不应写 install_active，但应进入功能使用率的分母与分子。
	if err := h.stores.Retention.MarkInstallFeatures(ctx, "install-c", day(0), []string{"search"}); err != nil {
		t.Fatalf("seed logged-in feature report: %v", err)
	}
	h.register("retention-features@example.test")

	var report api.AdminRetentionReport
	if code := h.json("GET", "/admin/v1/retention?days=7", testAdminToken, nil, &report); code != http.StatusOK {
		t.Fatalf("retention: %d", code)
	}
	if report.Days != 7 || len(report.Daily) != 7 || report.ActiveWindows.Installs7d != 2 || report.ActiveWindows.Installs28d != 2 {
		t.Fatalf("日活跃与周月活不对：%+v windows=%+v", report.Daily, report.ActiveWindows)
	}
	if report.ActiveWindows.Users7d != 1 || report.ActiveWindows.Users28d != 1 {
		t.Fatalf("登录账号周月活不对：%+v", report.ActiveWindows)
	}
	if got := report.Daily[6]; got.Installs != 2 || got.Users != 1 {
		t.Fatalf("今天应有两个匿名安装与一个登录账号，得到 %+v", got)
	}
	versions := map[string]int64{}
	for _, row := range report.Versions {
		versions[row.Label] = row.Installs
	}
	if versions["1.0.0"] != 2 || versions["0.4.0"] != 1 || len(versions) != 2 {
		t.Fatalf("版本分布不对：%+v", report.Versions)
	}
	platforms := map[string]int64{}
	for _, row := range report.Platforms {
		platforms[row.Label] = row.Installs
	}
	if platforms["android"] != 1 || platforms["ios"] != 1 || len(platforms) != 2 {
		t.Fatalf("平台分布不对：%+v", report.Platforms)
	}
	features := map[string]api.AdminFeatureUsage{}
	for _, row := range report.Features {
		features[row.Feature] = row
	}
	if features["records"].UsedInstalls != 2 || features["records"].ActiveInstalls != 3 {
		t.Fatalf("records 使用率不对：%+v", features["records"])
	}
	if features["search"].UsedInstalls != 2 || features["search"].ActiveInstalls != 3 {
		t.Fatalf("search 使用率不对（登录设备的功能位应计入分子分母）：%+v", features["search"])
	}
	if features["ai_chat"].UsedInstalls != 0 || features["ai_chat"].ActiveInstalls != 3 {
		t.Fatalf("未使用的功能也应有分母与 0 分子：%+v", features["ai_chat"])
	}
	if len(report.FeatureWindows) != 2 || report.FeatureWindows[0].Days != 7 || report.FeatureWindows[1].Days != 28 {
		t.Fatalf("功能固定窗口应为 7 天与 28 天：%+v", report.FeatureWindows)
	}
	if len(report.FeatureWindows[0].Features) != 8 || len(report.Features) != 8 {
		t.Fatalf("白名单八项都应返回：%d %d", len(report.FeatureWindows[0].Features), len(report.Features))
	}
	if len(report.FeatureDaily) != 7 {
		t.Fatalf("功能逐日趋势应覆盖所选七天，得到 %d", len(report.FeatureDaily))
	}
	today := report.FeatureDaily[6]
	if today.ActiveInstalls != 3 {
		t.Fatalf("今天安装级分母应为 3（匿名两个与登录功能上报一个），得到 %+v", today)
	}
	todayUse := map[string]int64{}
	for _, row := range today.Features {
		todayUse[row.Feature] = row.UsedInstalls
	}
	if todayUse["records"] != 2 || todayUse["search"] != 2 {
		t.Fatalf("今天功能分子不对：%+v", today.Features)
	}
	yesterday := report.FeatureDaily[5]
	if yesterday.ActiveInstalls != 1 {
		t.Fatalf("昨天安装级分母应为 1，得到 %+v", yesterday)
	}
}
