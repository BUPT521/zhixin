package retention

import (
	"context"
	"errors"
	"fmt"
	"sort"
	"time"
)

const (
	// ReportMaxDays 是后台一次最多看多少天，与匿名活跃的保留期一致：更早的
	// 行已经被保留期清理删除，再往前看只会得到零。
	ReportMaxDays = ActiveKeepDays
	// ReportDefaultDays 是页面打开时的默认区间，覆盖四周留存所需的观察期。
	ReportDefaultDays = 30
)

// ErrInvalidRange 表示请求的天数超出 1 到 ReportMaxDays。
var ErrInvalidRange = errors.New("retention: days out of range")

// DayCount 是一天的活跃数量；读取层只回有记录的日子，补零由 Reporter 做。
type DayCount struct {
	Day   time.Time
	Count int64
}

// Cohort 是一批第一次出现的匿名安装在一周与四周内的回访数量，回访不含首次
// 当天。读取层回日期值，报告直接使用，不再把日期转成字符串再解析回来。
type Cohort struct {
	FirstDay    time.Time
	Installs    int64
	Returned7d  int64
	Returned28d int64
}

// DayActive 是报告里的一天。没有活跃的日期也占一行，数字为 0，页面因此每天
// 都能对齐。Devices 是登录与未登录设备合并的全设备日活，Installs 只含匿名
// 安装，Users 只含登录账号，三者口径不同。
type DayActive struct {
	Day      time.Time
	Devices  int64
	Installs int64
	Users    int64
}

// ValueCount 是版本或平台分布的（标签、安装数）一行。
type ValueCount struct {
	Label    string
	Installs int64
}

// ActiveWindows 是以今天为终点、往前 7 天与 28 天的不同设备/匿名安装/账号数。
// Devices 来自全设备日活；Installs 与 Users 继续按各自原口径单列。
type ActiveWindows struct {
	Devices7d   int64
	Devices28d  int64
	Installs7d  int64
	Installs28d int64
	Users7d     int64
	Users28d    int64
}

// FeatureUsage 是某个功能在所选区间或固定窗口内的安装数；ActiveInstalls 是
// device_active 的全设备日活去重安装数，作为使用率分母。
type FeatureUsage struct {
	Feature        string
	UsedInstalls   int64
	ActiveInstalls int64
}

// FeatureCount 是某一天的某个功能使用安装数。
type FeatureCount struct {
	Feature  string
	Installs int64
}

// FeatureDay 是功能使用趋势的一天，Features 按白名单顺序给出全部功能。
type FeatureDay struct {
	Day            time.Time
	ActiveInstalls int64
	Features       []FeatureCount
}

// FeatureWindow 是固定 7 天或 28 天窗口的功能使用。
type FeatureWindow struct {
	Days     int
	Features []FeatureUsage
}

// DayFeatureCount 是读取层返回的某天某功能使用数。
type DayFeatureCount struct {
	Day      time.Time
	Feature  string
	Installs int64
}

// Report 是一段区间的活跃与留存。匿名安装既能看每日活跃，也能看按首次出现日
// 分组的留存；登录账号只有每日活跃，它的留存要按账号编号追溯，口径还没定，不
// 在这份报告里给出。
type Report struct {
	Days     int
	Timezone string
	Daily    []DayActive
	Cohorts  []Cohort
	// 以下字段由 ADR-0138 加入，并由 ADR-0139 改从全设备日活读取分布、分母与
	// 设备周月活；读取层与日报共用同一服务端时区。
	Versions       []ValueCount
	Platforms      []ValueCount
	Windows        ActiveWindows
	Features       []FeatureUsage
	FeatureWindows []FeatureWindow
	FeatureDaily   []FeatureDay
}

// Reader 读后台的留存视图。写入路径的 Store 与这里的读取分开：公开上报接口只
// 写，后台视图只读，两者各自实现，测试替身不必同时满足两边。
type Reader interface {
	// DailyInstallActive 返回 since 之后每天有匿名上报的安装数。
	DailyInstallActive(ctx context.Context, since string) ([]DayCount, error)
	// DailyUserActive 返回 since 之后每天有鉴权请求的登录账号数。
	DailyUserActive(ctx context.Context, since string) ([]DayCount, error)
	// DailyDeviceActive 返回 since 之后每天的全设备日活数。
	DailyDeviceActive(ctx context.Context, since string) ([]DayCount, error)
	// InstallRetentionCohorts 返回首次出现日不早于 since 的匿名安装按首次出现
	// 日分组的数量与一周、四周内的回访数量。
	InstallRetentionCohorts(ctx context.Context, since string) ([]Cohort, error)
	// DeviceVersionSharesSince / DevicePlatformSharesSince 返回所选区间内全设备
	// 日活中非空版本或平台的去重安装数。
	DeviceVersionSharesSince(ctx context.Context, since string) ([]ValueCount, error)
	DevicePlatformSharesSince(ctx context.Context, since string) ([]ValueCount, error)
	// DistinctDeviceActiveSince / DistinctInstallActiveSince / DistinctUserActiveSince
	// 分别是全设备、匿名安装与登录账号周活、月活的去重计数。
	DistinctDeviceActiveSince(ctx context.Context, since string) (int64, error)
	DistinctInstallActiveSince(ctx context.Context, since string) (int64, error)
	DistinctUserActiveSince(ctx context.Context, since string) (int64, error)
	// FeatureActiveInstallsSince 是功能使用率分母（全设备日活的去重安装数）。
	FeatureActiveInstallsSince(ctx context.Context, since string) (int64, error)
	// FeatureUsedInstallsSince 返回区间内各功能使用安装数。
	FeatureUsedInstallsSince(ctx context.Context, since string) ([]FeatureCount, error)
	// FeatureActiveDailySince / FeatureUsedDailySince 返回逐日分母和逐日功能数。
	FeatureActiveDailySince(ctx context.Context, since string) ([]DayCount, error)
	FeatureUsedDailySince(ctx context.Context, since string) ([]DayFeatureCount, error)
}

// Reporter 把读取层的行整理成固定天数的报告，缺的日期补零。时区取自
// ZHIXIN_TIMEZONE，与写入时决定自然日的时区一致，否则跨零点的上报会落到另一天。
type Reporter struct {
	reader Reader
	loc    *time.Location
	now    func() time.Time
}

func NewReporter(reader Reader, loc *time.Location) *Reporter {
	if loc == nil {
		loc = time.UTC
	}
	return &Reporter{reader: reader, loc: loc, now: time.Now}
}

// Report 读取包含今天在内、往前 days 天的活跃与留存。区间下界按自然日算，
// 不是按小时往前推，页面上的日期因此与服务端记录的自然日逐日对齐。
func (r *Reporter) Report(ctx context.Context, days int) (Report, error) {
	if days < 1 || days > ReportMaxDays {
		return Report{}, fmt.Errorf("%w: days must be 1 to %d", ErrInvalidRange, ReportMaxDays)
	}
	today := r.now().In(r.loc)
	today = time.Date(today.Year(), today.Month(), today.Day(), 0, 0, 0, 0, r.loc)
	first := today.AddDate(0, 0, 1-days)
	since := first.Format(DayLayout)

	installs, err := r.reader.DailyInstallActive(ctx, since)
	if err != nil {
		return Report{}, fmt.Errorf("read daily anonymous activity: %w", err)
	}
	users, err := r.reader.DailyUserActive(ctx, since)
	if err != nil {
		return Report{}, fmt.Errorf("read daily account activity: %w", err)
	}
	devices, err := r.reader.DailyDeviceActive(ctx, since)
	if err != nil {
		return Report{}, fmt.Errorf("read daily device activity: %w", err)
	}
	cohorts, err := r.reader.InstallRetentionCohorts(ctx, since)
	if err != nil {
		return Report{}, fmt.Errorf("read install retention: %w", err)
	}
	versions, err := r.reader.DeviceVersionSharesSince(ctx, since)
	if err != nil {
		return Report{}, fmt.Errorf("read install versions: %w", err)
	}
	platforms, err := r.reader.DevicePlatformSharesSince(ctx, since)
	if err != nil {
		return Report{}, fmt.Errorf("read install platforms: %w", err)
	}
	window7 := today.AddDate(0, 0, -6).Format(DayLayout)
	window28 := today.AddDate(0, 0, -27).Format(DayLayout)
	windows := ActiveWindows{}
	if windows.Devices7d, err = r.reader.DistinctDeviceActiveSince(ctx, window7); err != nil {
		return Report{}, fmt.Errorf("read 7 day active devices: %w", err)
	}
	if windows.Devices28d, err = r.reader.DistinctDeviceActiveSince(ctx, window28); err != nil {
		return Report{}, fmt.Errorf("read 28 day active devices: %w", err)
	}
	if windows.Installs7d, err = r.reader.DistinctInstallActiveSince(ctx, window7); err != nil {
		return Report{}, fmt.Errorf("read 7 day active installs: %w", err)
	}
	if windows.Installs28d, err = r.reader.DistinctInstallActiveSince(ctx, window28); err != nil {
		return Report{}, fmt.Errorf("read 28 day active installs: %w", err)
	}
	if windows.Users7d, err = r.reader.DistinctUserActiveSince(ctx, window7); err != nil {
		return Report{}, fmt.Errorf("read 7 day active users: %w", err)
	}
	if windows.Users28d, err = r.reader.DistinctUserActiveSince(ctx, window28); err != nil {
		return Report{}, fmt.Errorf("read 28 day active users: %w", err)
	}
	features, err := r.featureUsage(ctx, since)
	if err != nil {
		return Report{}, fmt.Errorf("read feature usage: %w", err)
	}
	features7, err := r.featureUsage(ctx, window7)
	if err != nil {
		return Report{}, fmt.Errorf("read 7 day feature usage: %w", err)
	}
	features28, err := r.featureUsage(ctx, window28)
	if err != nil {
		return Report{}, fmt.Errorf("read 28 day feature usage: %w", err)
	}
	activeDaily, err := r.reader.FeatureActiveDailySince(ctx, since)
	if err != nil {
		return Report{}, fmt.Errorf("read daily feature denominator: %w", err)
	}
	usedDaily, err := r.reader.FeatureUsedDailySince(ctx, since)
	if err != nil {
		return Report{}, fmt.Errorf("read daily feature usage: %w", err)
	}

	byDay := make(map[string]*DayActive, days)
	for i := range days {
		day := first.AddDate(0, 0, i)
		byDay[day.Format(DayLayout)] = &DayActive{Day: day}
	}
	for _, row := range installs {
		if day, ok := byDay[row.Day.Format(DayLayout)]; ok {
			day.Installs = row.Count
		}
	}
	for _, row := range devices {
		if day, ok := byDay[row.Day.Format(DayLayout)]; ok {
			day.Devices = row.Count
		}
	}
	for _, row := range users {
		if day, ok := byDay[row.Day.Format(DayLayout)]; ok {
			day.Users = row.Count
		}
	}

	out := Report{
		Days:           days,
		Timezone:       r.loc.String(),
		Daily:          make([]DayActive, 0, days),
		Cohorts:        make([]Cohort, 0, len(cohorts)),
		Versions:       versions,
		Platforms:      platforms,
		Windows:        windows,
		Features:       features,
		FeatureWindows: []FeatureWindow{{Days: 7, Features: features7}, {Days: 28, Features: features28}},
		FeatureDaily:   make([]FeatureDay, 0, days),
	}
	for i := range days {
		out.Daily = append(out.Daily, *byDay[first.AddDate(0, 0, i).Format(DayLayout)])
	}
	for _, cohort := range cohorts {
		// 读取层已经按下界过滤，这里再挡一次：跨保留期被清理的安装不该让某一
		// 天凭空出现在报告里。
		if cohort.FirstDay.Format(DayLayout) < since {
			continue
		}
		out.Cohorts = append(out.Cohorts, cohort)
	}
	sort.Slice(out.Cohorts, func(i, j int) bool {
		return out.Cohorts[i].FirstDay.Before(out.Cohorts[j].FirstDay)
	})
	activeByDay := make(map[string]int64, len(activeDaily))
	for _, row := range activeDaily {
		activeByDay[row.Day.Format(DayLayout)] = row.Count
	}
	usedByDay := make(map[string]map[string]int64, len(usedDaily))
	for _, row := range usedDaily {
		day := row.Day.Format(DayLayout)
		if usedByDay[day] == nil {
			usedByDay[day] = map[string]int64{}
		}
		usedByDay[day][row.Feature] = row.Installs
	}
	for i := range days {
		day := first.AddDate(0, 0, i)
		key := day.Format(DayLayout)
		item := FeatureDay{Day: day, ActiveInstalls: activeByDay[key], Features: make([]FeatureCount, 0, len(FeatureNames))}
		for _, feature := range FeatureNames {
			item.Features = append(item.Features, FeatureCount{Feature: feature, Installs: usedByDay[key][feature]})
		}
		out.FeatureDaily = append(out.FeatureDaily, item)
	}
	return out, nil
}

func (r *Reporter) featureUsage(ctx context.Context, since string) ([]FeatureUsage, error) {
	active, err := r.reader.FeatureActiveInstallsSince(ctx, since)
	if err != nil {
		return nil, err
	}
	used, err := r.reader.FeatureUsedInstallsSince(ctx, since)
	if err != nil {
		return nil, err
	}
	byFeature := make(map[string]int64, len(used))
	for _, row := range used {
		byFeature[row.Feature] = row.Installs
	}
	out := make([]FeatureUsage, 0, len(FeatureNames))
	for _, feature := range FeatureNames {
		out = append(out, FeatureUsage{Feature: feature, UsedInstalls: byFeature[feature], ActiveInstalls: active})
	}
	return out, nil
}
