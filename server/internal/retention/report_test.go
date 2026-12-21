package retention

import (
	"context"
	"errors"
	"testing"
	"time"
)

func newTestReporter(store SnapshotSource, loc *time.Location, now time.Time) *Reporter {
	reporter := NewReporter(store, loc)
	reporter.now = func() time.Time { return now }
	return reporter
}

func TestRetentionReadKeepsConcurrentPingOutOfCurrentReport(t *testing.T) {
	store := OpenTestStore(t)
	ctx := t.Context()
	reader, release, err := store.BeginRetentionRead(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer release()
	const day = "2026-11-30"
	if n, err := reader.DistinctDeviceActiveSince(ctx, day); err != nil || n != 0 {
		t.Fatalf("initial devices = %d, err = %v", n, err)
	}
	if err := store.RecordDeviceActive(ctx, "device", day, "", "", []string{"search"}); err != nil {
		t.Fatal(err)
	}
	if rows, err := reader.FeatureUsedDailySince(ctx, day); err != nil || len(rows) != 0 {
		t.Fatalf("snapshot changed: %v, err = %v", rows, err)
	}
	reporter := newTestReporter(store, time.UTC, time.Date(2026, 11, 30, 12, 0, 0, 0, time.UTC))
	for _, days := range []int{7, 28, 30} {
		report, err := reporter.Report(ctx, days)
		if err != nil {
			t.Fatal(err)
		}
		if report.FeatureDaily[days-1].ActiveInstalls != 1 || report.Daily[days-1].Devices != 1 {
			t.Fatalf("new report missing device for %d days", days)
		}
		for _, f := range report.Features {
			if f.Feature == "search" && (f.UsedInstalls != 1 || f.ActiveInstalls != 1) {
				t.Fatalf("usage = %+v", f)
			}
		}
	}
}

// TestReporterFillsDaysAndGroupsCohorts 核对后台报告的三个口径：区间内没有活跃
// 的日期补零、首次当天不算回访、首次出现日早于区间的安装只计入每日活跃而不进
// 队列留存。
func TestReporterFillsDaysAndGroupsCohorts(t *testing.T) {
	store := OpenTestStore(t, "u1", "user-1")
	ctx := context.Background()
	for _, row := range []struct {
		hash, day string
	}{
		{"install-a", "2026-11-01"},
		{"install-a", "2026-11-08"}, // 第 7 天回来，算一周留存
		{"install-a", "2026-11-29"}, // 第 28 天回来，算四周留存
		{"install-b", "2026-11-01"},
		{"install-c", "2026-10-31"}, // 早于区间，退出队列，但 11-02 仍算每日活跃
		{"install-c", "2026-11-02"},
	} {
		if err := store.RecordInstallActive(ctx, row.hash, row.day, "", "", nil); err != nil {
			t.Fatalf("mark install %s %s: %v", row.hash, row.day, err)
		}
	}
	if err := store.RecordDeviceActive(ctx, "device-only", "2026-11-30", "1.0.0", "ios", nil); err != nil {
		t.Fatalf("mark logged-in device: %v", err)
	}
	if err := store.MarkUserActive(ctx, "user-1", "2026-11-30"); err != nil {
		t.Fatalf("mark user: %v", err)
	}

	reporter := newTestReporter(store, time.UTC, time.Date(2026, 11, 30, 10, 0, 0, 0, time.UTC))
	report, err := reporter.Report(ctx, 30)
	if err != nil {
		t.Fatalf("report: %v", err)
	}
	if report.Timezone != "UTC" || report.Days != 30 {
		t.Fatalf("时区或天数不对：%+v", report)
	}
	if len(report.Daily) != 30 {
		t.Fatalf("区间内每天都应有一行，得到 %d", len(report.Daily))
	}
	if report.Daily[0].Day.Format(DayLayout) != "2026-11-01" || report.Daily[29].Day.Format(DayLayout) != "2026-11-30" {
		t.Fatalf("区间首尾不对：%s 至 %s", report.Daily[0].Day.Format(DayLayout), report.Daily[29].Day.Format(DayLayout))
	}
	if got := report.Daily[0]; got.Devices != 2 || got.Installs != 2 || got.Users != 0 {
		t.Fatalf("11-01 应有两个全设备与匿名安装、没有登录账号，得到 %+v", got)
	}
	if got := report.Daily[1]; got.Installs != 1 {
		t.Fatalf("11-02 应有一个安装（首次出现在 10-31 也算活跃），得到 %+v", got)
	}
	if got := report.Daily[1]; got.Devices != 1 {
		t.Fatalf("11-02 应有一个全设备活跃，得到 %+v", got)
	}
	if got := report.Daily[10]; got.Installs != 0 {
		t.Fatalf("11-11 没有上报，应补零，得到 %+v", got)
	}
	if got := report.Daily[29]; got.Devices != 1 || got.Installs != 0 || got.Users != 1 {
		t.Fatalf("11-30 应有一个全设备（只报活跃的登录设备）、零个匿名安装与一个登录账号，得到 %+v", got)
	}
	if report.Windows.Devices7d != 2 || report.Windows.Devices28d != 2 {
		t.Fatalf("全设备周月活应按最近 7 天与 28 天去重，得到 %+v", report.Windows)
	}

	if len(report.Cohorts) != 1 {
		t.Fatalf("只有 11-01 这一批落在区间内（install-c 首次出现在 10-31），得到 %+v", report.Cohorts)
	}
	first := report.Cohorts[0]
	if first.FirstDay.Format(DayLayout) != "2026-11-01" || first.Installs != 2 {
		t.Fatalf("11-01 这一批应有两个安装，得到 %+v", first)
	}
	if first.Returned7d != 1 || first.Returned28d != 1 {
		t.Fatalf("install-a 在第 7 天与第 28 天回来，各算一次：%+v", first)
	}
}

// TestReporterRejectsOutOfRangeDays 核对天数越界时返回可判定的错误，处理器据此
// 返回 400 而不是 500。
func TestReporterRejectsOutOfRangeDays(t *testing.T) {
	reporter := newTestReporter(OpenTestStore(t, "u1", "user-1"), time.UTC, time.Date(2026, 11, 30, 10, 0, 0, 0, time.UTC))
	for _, days := range []int{0, -1, ReportMaxDays + 1} {
		if _, err := reporter.Report(context.Background(), days); !errors.Is(err, ErrInvalidRange) {
			t.Fatalf("days=%d 应返回 ErrInvalidRange，得到 %v", days, err)
		}
	}
}

// TestReporterUsesServerDayBoundary 核对自然日按服务端时区切分：UTC 的 11-30
// 16:30 在上海已经是 12-01，区间末行应是 12-01。
func TestReporterUsesServerDayBoundary(t *testing.T) {
	loc, err := time.LoadLocation("Asia/Shanghai")
	if err != nil {
		t.Skipf("缺少时区数据: %v", err)
	}
	store := OpenTestStore(t, "u1", "user-1")
	store.markInstallActive(t, "install-a", "2026-12-01")
	reporter := newTestReporter(store, loc, time.Date(2026, 11, 30, 16, 30, 0, 0, time.UTC))
	report, err := reporter.Report(context.Background(), 1)
	if err != nil {
		t.Fatalf("report: %v", err)
	}
	if len(report.Daily) != 1 || report.Daily[0].Day.Format(DayLayout) != "2026-12-01" {
		t.Fatalf("区间应按上海时间落在 12-01，得到 %+v", report.Daily)
	}
	if report.Daily[0].Installs != 1 {
		t.Fatalf("12-01 应有一个安装，得到 %+v", report.Daily[0])
	}
}

// TestReporterFeatureDenominatorUsesDeviceActiveOnly 守住 ADR-0139 的功能使用率
// 分母：全设备日活里的登录设备即使没有使用任何功能也计入，而只写功能位的
// /features 记录不能把安装补进分母。
func TestReporterFeatureDenominatorUsesDeviceActiveOnly(t *testing.T) {
	store := OpenTestStore(t, "u1", "user-1")
	ctx := context.Background()
	if err := store.RecordInstallActive(ctx, "anon-1", "2026-11-30", "1.0.0", "android", []string{"library"}); err != nil {
		t.Fatalf("seed anonymous active: %v", err)
	}
	if err := store.RecordDeviceActive(ctx, "login-idle", "2026-11-30", "1.0.0", "ios", nil); err != nil {
		t.Fatalf("seed logged-in idle device: %v", err)
	}
	if err := store.MarkInstallFeatures(ctx, "feature-only", "2026-11-30", []string{"search"}); err != nil {
		t.Fatalf("seed feature-only row: %v", err)
	}

	reporter := newTestReporter(store, time.UTC, time.Date(2026, 11, 30, 10, 0, 0, 0, time.UTC))
	report, err := reporter.Report(ctx, 1)
	if err != nil {
		t.Fatalf("report: %v", err)
	}
	if len(report.Daily) != 1 || report.Daily[0].Devices != 2 || report.Daily[0].Installs != 1 {
		t.Fatalf("一天应有两个全设备日活与一个匿名安装，得到 %+v", report.Daily)
	}
	usage := map[string]FeatureUsage{}
	for _, row := range report.Features {
		usage[row.Feature] = row
	}
	if usage["library"].UsedInstalls != 1 || usage["library"].ActiveInstalls != 2 {
		t.Fatalf("library 使用率应为 1 / 2（含未用功能的登录设备）：%+v", usage["library"])
	}
	if usage["search"].UsedInstalls != 1 || usage["search"].ActiveInstalls != 2 {
		t.Fatalf("只有功能位的安装不应进入分母：%+v", usage["search"])
	}
	if len(report.FeatureDaily) != 1 || report.FeatureDaily[0].ActiveInstalls != 2 {
		t.Fatalf("逐日功能分母应为两个全设备日活：%+v", report.FeatureDaily)
	}
}
