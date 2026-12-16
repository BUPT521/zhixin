// Package retention 记录留存统计所需的活跃数据：登录账号按服务端收到的请求日期
// 记一行，未登录的设备匿名上报安装标识，服务端只保存它的 HMAC-SHA256 与日期。
//
// 采集口径见 ADR-0019：不含学习内容，不保存原始安装标识、IP 与设备编号；匿名
// 数据按 180 天滚动删除。后台的留存视图读同一批数据，见 report.go。
package retention

import (
	"context"
	"errors"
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
)

// ErrInvalid 表示上报的安装标识不合法。
var ErrInvalid = errors.New("retention: invalid ping")

// Store 保存活跃数据。记录写入 PostgreSQL。
type Store interface {
	// MarkInstallActive 保存一次匿名活跃。同一个安装标识在同一天重复上报只留
	// 一行，交给存储的幂等写入处理。
	MarkInstallActive(ctx context.Context, hash, day string) error
	// MarkUserActive 保存一次登录账号的活跃，同样按天幂等。
	MarkUserActive(ctx context.Context, userID, day string) error
	// PruneInstallsBefore 删除日期早于 before 的匿名活跃行，before 为 YYYY-MM-DD。
	PruneInstallsBefore(ctx context.Context, before string) error
	// PruneUsersBefore 删除日期早于 before 的登录账号活跃行，before 为 YYYY-MM-DD。
	PruneUsersBefore(ctx context.Context, before string) error
}

// dayOf 返回 loc 时区下某天对应的自然日，服务端自然日只从这一处取。
func dayOf(t time.Time, loc *time.Location) string {
	return t.In(loc).Format(DayLayout)
}
