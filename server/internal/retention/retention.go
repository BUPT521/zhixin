// Package retention 记录留存统计所需的活跃数据：登录账号按服务端收到的请求日期
// 记一行；未登录设备的匿名活跃只保存安装标识的 HMAC-SHA256 与日期；登录与未登录
// 设备的全设备日活另存安装哈希、日期、版本与平台，不与账号关联；当天功能位按
// 安装哈希、日期与功能去重。
//
// 采集口径见 ADR-0019、ADR-0138 与 ADR-0139：不含学习内容，不保存原始安装标识、
// IP、设备编号或账号与设备的关联；匿名活跃、全设备日活与功能位按 180 天滚动删除。
// 后台的留存视图读同一批数据，见 report.go。
package retention

import (
	"context"
	"errors"
	"regexp"
	"strings"
	"time"
)

const (
	// ActiveKeepDays 是匿名活跃数据的保留天数，见 ADR-0019 第 4 条。
	ActiveKeepDays = 180
	// UserActiveKeepDays 是登录账号活跃数据的保留天数，覆盖 28 日留存与年度回看。
	UserActiveKeepDays = 400
	// DayLayout 是服务端表示自然日的唯一格式。写入时按它落库，读取时按它把日期
	// 转回 time.Time，后台视图直接使用日期值，不再把格式化后的字符串解析一遍。
	DayLayout = "2006-01-02"
	// minInstallRunes 与 maxInstallRunes 限定安装标识的长度，避免客户端把整段
	// 文本或空串当成标识发上来。
	minInstallRunes = 16
	maxInstallRunes = 128
	// MaxFeatures 是一次上报里允许携带的功能项上限；当前白名单只有八项，
	// 上限用于拒绝旧客户端或异常调用发送的长列表。
	MaxFeatures = 16
)

// FeatureNames 是功能使用白名单，顺序同时用于报告输出。客户端与文档必须
// 使用同一组编号（ADR-0138）；1.0.0 起按 ADR-0154 决定 4 把 records 改名为
// library、review_plan 改名为 todo，旧编号由迁移脚本换成新值。
var FeatureNames = []string{
	"library", "search", "ai_chat", "todo",
	"materials", "memory", "sync_backup", "import_export",
}

var (
	featureSet       = map[string]bool{"library": true, "search": true, "ai_chat": true, "todo": true, "materials": true, "memory": true, "sync_backup": true, "import_export": true}
	platformSet      = map[string]bool{"android": true, "ios": true, "fuchsia": true, "linux": true, "macos": true, "windows": true, "web": true}
	appVersionFormat = regexp.MustCompile(`^[0-9A-Za-z._+\-]{1,64}$`)
)

// ErrInvalid 表示上报字段不合法。
var ErrInvalid = errors.New("retention: invalid ping")

// Store 保存活跃数据。记录写入 PostgreSQL。
type Store interface {
	// MarkInstallActive 保存一次匿名活跃。同一个安装标识在同一天重复上报只留
	// 一行，交给存储的幂等写入处理。
	MarkInstallActive(ctx context.Context, hash, day string) error
	// RecordInstallActive 保存一次未登录活跃、全设备日活及其版本、平台与当天
	// 功能位；三张表在同一个事务里幂等写入。
	RecordInstallActive(ctx context.Context, hash, day, appVersion, platform string, features []string) error
	// RecordDeviceActive 保存一次登录设备的全设备日活、版本、平台与当天功能位；
	// 只写 device_active 与 install_feature_active，不写 install_active 或
	// user_active，供已登录设备的每日活跃上报使用。
	RecordDeviceActive(ctx context.Context, hash, day, appVersion, platform string, features []string) error
	// MarkInstallFeatures 只写功能表，不写 install_active 或 user_active，供登录
	// 设备与当天新增功能位的补报使用，也不补写 device_active。
	MarkInstallFeatures(ctx context.Context, hash, day string, features []string) error
	// MarkUserActive 保存一次登录账号的活跃，同样按天幂等。
	MarkUserActive(ctx context.Context, userID, day string) error
	// PruneInstallsBefore 删除日期早于 before 的匿名活跃行，before 为 YYYY-MM-DD。
	PruneInstallsBefore(ctx context.Context, before string) error
	// PruneDeviceActiveBefore 删除日期早于 before 的全设备日活行。
	PruneDeviceActiveBefore(ctx context.Context, before string) error
	// PruneInstallFeaturesBefore 删除保留期之外的功能使用位。
	PruneInstallFeaturesBefore(ctx context.Context, before string) error
	// PruneUsersBefore 删除日期早于 before 的登录账号活跃行，before 为 YYYY-MM-DD。
	PruneUsersBefore(ctx context.Context, before string) error
}

// normalizePing 校验可选的版本、平台与功能位；功能白名单去重后返回，列表长度
// 超过上限或出现白名单外的值都按非法上报拒绝。
func normalizePing(p Ping) (appVersion, platform string, features []string, err error) {
	appVersion = strings.TrimSpace(p.AppVersion)
	if appVersion != "" && !appVersionFormat.MatchString(appVersion) {
		return "", "", nil, ErrInvalid
	}
	platform = strings.TrimSpace(p.Platform)
	if platform != "" && !platformSet[platform] {
		return "", "", nil, ErrInvalid
	}
	// 先去重再取并集，避免重复项占满上限；输出按白名单顺序固定，便于测试与报表。
	seen := map[string]bool{}
	for _, feature := range p.Features {
		if !featureSet[feature] {
			return "", "", nil, ErrInvalid
		}
		seen[feature] = true
	}
	if len(seen) > MaxFeatures {
		return "", "", nil, ErrInvalid
	}
	features = make([]string, 0, len(seen))
	for _, feature := range FeatureNames {
		if seen[feature] {
			features = append(features, feature)
		}
	}
	return appVersion, platform, features, nil
}

// dayOf 返回 loc 时区下某天对应的自然日，服务端自然日只从这一处取。
func dayOf(t time.Time, loc *time.Location) string {
	return t.In(loc).Format(DayLayout)
}
