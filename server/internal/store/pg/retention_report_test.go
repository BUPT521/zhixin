package pg

import (
	"context"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/retention"
)

// TestRetentionReportReads 核对后台留存视图的读取口径：匿名去重安装、登录账号、
// 全设备平台分布、功能使用按安装去重与按天分组，区间下界只影响读取；日期参数
// 不是 ISO 日时直接报错，不退回默认区间。
func TestRetentionReportReads(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "u1@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	for _, seed := range []struct {
		hash, day, version, platform string
		features                     []string
	}{
		{"install-a", "2026-12-01", "1.0.0", "android", []string{"library"}},
		{"install-a", "2026-12-02", "1.1.0", "android", []string{"library"}},
		{"install-b", "2026-12-02", "1.1.0", "android", []string{"search"}},
	} {
		if err := st.RecordInstallActive(ctx, seed.hash, seed.day, seed.version, seed.platform, seed.features); err != nil {
			t.Fatalf("seed %s %s: %v", seed.hash, seed.day, err)
		}
	}
	if err := st.RecordDeviceActive(ctx, "device-x", "2026-12-02", "1.0.0", "ios", []string{"memory"}); err != nil {
		t.Fatalf("seed device: %v", err)
	}
	for _, day := range []string{"2026-12-01", "2026-12-02"} {
		if err := st.MarkUserActive(ctx, "u1", day); err != nil {
			t.Fatalf("user active %s: %v", day, err)
		}
	}

	reader, release, err := st.BeginRetentionRead(ctx)
	if err != nil {
		t.Fatalf("begin read: %v", err)
	}
	defer release()

	installs, err := reader.DistinctInstallActiveSince(ctx, "2026-12-02")
	if err != nil || installs != 2 {
		t.Fatalf("12-02 起匿名安装应去重为 2：%d %v", installs, err)
	}
	if earlier, err := reader.DistinctInstallActiveSince(ctx, "2026-12-01"); err != nil || earlier != 2 {
		t.Fatalf("12-01 起仍是两个安装：%d %v", earlier, err)
	}
	if future, err := reader.DistinctInstallActiveSince(ctx, "2026-12-03"); err != nil || future != 0 {
		t.Fatalf("区间之外应为 0：%d %v", future, err)
	}
	if users, err := reader.DistinctUserActiveSince(ctx, "2026-12-01"); err != nil || users != 1 {
		t.Fatalf("登录账号去重应为 1：%d %v", users, err)
	}
	// 两个匿名安装标识加一个只报全设备日活的登录设备，去重之后是三个。
	if devices, err := reader.DistinctDeviceActiveSince(ctx, "2026-12-01"); err != nil || devices != 3 {
		t.Fatalf("全设备去重应为 3：%d %v", devices, err)
	}

	platforms, err := reader.DevicePlatformSharesSince(ctx, "2026-12-01")
	if err != nil || len(platforms) != 2 {
		t.Fatalf("平台分布应两行：%+v %v", platforms, err)
	}
	byPlatform := map[string]int64{}
	for _, item := range platforms {
		byPlatform[item.Label] = item.Installs
	}
	if byPlatform["android"] != 2 || byPlatform["ios"] != 1 {
		t.Fatalf("平台按安装去重：android=2 ios=1，得到 %+v", platforms)
	}

	features, err := reader.FeatureUsedInstallsSince(ctx, "2026-12-01")
	if err != nil || len(features) != 3 {
		t.Fatalf("功能使用应三行：%+v %v", features, err)
	}
	byFeature := map[string]int64{}
	for _, item := range features {
		byFeature[item.Feature] = item.Installs
	}
	// install-a 在两天都用过 library，安装去重之后只算一次，所以每个功能都是 1。
	if byFeature["library"] != 1 || byFeature["search"] != 1 || byFeature["memory"] != 1 {
		t.Fatalf("功能安装数不对：每个功能各 1 个安装，得到 %+v", features)
	}

	daily, err := reader.FeatureUsedDailySince(ctx, "2026-12-01")
	if err != nil {
		t.Fatalf("daily feature: %v", err)
	}
	want := []struct {
		day      string
		feature  string
		installs int64
	}{
		{"2026-12-01", "library", 1},
		{"2026-12-02", "library", 1},
		{"2026-12-02", "memory", 1},
		{"2026-12-02", "search", 1},
	}
	if len(daily) != len(want) {
		t.Fatalf("按天功能行数不对：%+v", daily)
	}
	for i, row := range daily {
		if row.Day.Format(retention.DayLayout) != want[i].day || row.Feature != want[i].feature || row.Installs != want[i].installs {
			t.Fatalf("第 %d 行应为 %+v，得到 %+v", i, want[i], row)
		}
	}

	for _, call := range []struct {
		name string
		run  func(string) error
	}{
		{"DistinctInstallActiveSince", func(day string) error {
			_, err := st.DistinctInstallActiveSince(ctx, day)
			return err
		}},
		{"DistinctUserActiveSince", func(day string) error {
			_, err := st.DistinctUserActiveSince(ctx, day)
			return err
		}},
		{"DevicePlatformSharesSince", func(day string) error {
			_, err := st.DevicePlatformSharesSince(ctx, day)
			return err
		}},
		{"FeatureUsedInstallsSince", func(day string) error {
			_, err := st.FeatureUsedInstallsSince(ctx, day)
			return err
		}},
		{"FeatureUsedDailySince", func(day string) error {
			_, err := st.FeatureUsedDailySince(ctx, day)
			return err
		}},
		{"MarkInstallFeatures", func(day string) error {
			return st.MarkInstallFeatures(ctx, "install-a", day, []string{"todo"})
		}},
		{"PruneInstallsBefore", func(day string) error { return st.PruneInstallsBefore(ctx, day) }},
		{"PruneDeviceActiveBefore", func(day string) error { return st.PruneDeviceActiveBefore(ctx, day) }},
		{"PruneInstallFeaturesBefore", func(day string) error { return st.PruneInstallFeaturesBefore(ctx, day) }},
		{"PruneUsersBefore", func(day string) error { return st.PruneUsersBefore(ctx, day) }},
	} {
		if err := call.run("2026/12/01"); err == nil {
			t.Fatalf("%s 收到非 ISO 日应报错", call.name)
		}
	}
}

// TestMarkInstallFeaturesAndPrune 核对只写功能位的补报：不建每日活跃行，空列表
// 不写库，保留期之外的旧功能位由清理删除，登录账号的旧活跃行同理。
func TestMarkInstallFeaturesAndPrune(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "prune@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	if err := st.MarkInstallFeatures(ctx, "login-only", "2026-12-02", nil); err != nil {
		t.Fatalf("空功能列表应直接返回：%v", err)
	}
	if err := st.MarkInstallFeatures(ctx, "login-only", "2026-12-02", []string{"todo", "library"}); err != nil {
		t.Fatalf("补报功能位: %v", err)
	}
	if err := st.MarkInstallFeatures(ctx, "login-only", "2026-12-01", []string{"search"}); err != nil {
		t.Fatalf("补报旧功能位: %v", err)
	}
	var installs, devices, features int
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM install_active`).Scan(&installs); err != nil || installs != 0 {
		t.Fatalf("只写功能位不应建匿名活跃行：%d %v", installs, err)
	}
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM device_active`).Scan(&devices); err != nil || devices != 0 {
		t.Fatalf("只写功能位不应建全设备日活行：%d %v", devices, err)
	}
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM install_feature_active`).Scan(&features); err != nil || features != 3 {
		t.Fatalf("功能位应写入三行：%d %v", features, err)
	}

	if err := st.PruneInstallFeaturesBefore(ctx, "2026-12-02"); err != nil {
		t.Fatalf("清理功能位: %v", err)
	}
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM install_feature_active`).Scan(&features); err != nil || features != 2 {
		t.Fatalf("保留期之外的功能位应删除：%d %v", features, err)
	}

	now := time.Now().UTC()
	for _, day := range []string{"2026-11-01", "2026-12-02"} {
		if err := st.MarkUserActive(ctx, "u1", day); err != nil {
			t.Fatalf("user active %s: %v", day, err)
		}
	}
	if err := st.PruneUsersBefore(ctx, "2026-12-01"); err != nil {
		t.Fatalf("清理账号活跃: %v", err)
	}
	var users int
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM user_active WHERE day = '2026-11-01'`).Scan(&users); err != nil || users != 0 {
		t.Fatalf("旧活跃行应删除：%d %v", users, err)
	}
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM user_active`).Scan(&users); err != nil || users != 1 {
		t.Fatalf("只保留保留期内的活跃行：%d %v", users, err)
	}
	_ = now
}

// TestBeginRetentionReadSnapshot 核对一份报告里的各项读取共享同一份只读快照：
// 开始读取之后写入的活跃不会再出现在这份报告里，释放快照之后的新读取才包含它。
func TestBeginRetentionReadSnapshot(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := st.RecordInstallActive(ctx, "install-a", "2026-12-01", "1.0.0", "android", nil); err != nil {
		t.Fatalf("seed: %v", err)
	}
	reader, release, err := st.BeginRetentionRead(ctx)
	if err != nil {
		t.Fatalf("begin read: %v", err)
	}
	before, err := reader.DailyInstallActive(ctx, "2026-12-01")
	if err != nil || len(before) != 1 || before[0].Count != 1 {
		t.Fatalf("快照里的每日活跃：%+v %v", before, err)
	}
	// 快照建立之后的上报落在另一天，这份报告不应看到。
	if err := st.RecordInstallActive(ctx, "install-b", "2026-12-02", "1.1.0", "ios", nil); err != nil {
		t.Fatalf("write after snapshot: %v", err)
	}
	again, err := reader.DailyInstallActive(ctx, "2026-12-01")
	if err != nil {
		t.Fatalf("read again: %v", err)
	}
	if len(again) != 1 {
		t.Fatalf("快照里的报告不应看到开始之后写入的日期：%+v", again)
	}
	release()
	after, err := st.DailyInstallActive(ctx, "2026-12-01")
	if err != nil || len(after) != 2 {
		t.Fatalf("释放快照之后应读到两天的活跃：%+v %v", after, err)
	}
}
