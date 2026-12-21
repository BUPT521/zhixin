package retention

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"log/slog"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/BUPT521/zhixin/server/internal/periodic"
)

// Ping 是处理器从请求里取出、还没校验的一条匿名上报。
type Ping struct {
	InstallID  string
	AppVersion string
	Platform   string
	Features   []string
}

// Service 校验匿名上报、算安装标识的哈希并写入存储；同一个账号的活跃按天
// 去重，避免每个请求都写一次库。
type Service struct {
	store  Store
	secret []byte
	loc    *time.Location
	now    func() time.Time

	mu          sync.Mutex
	lastDay     string
	lastUserDay map[string]string
}

func NewService(store Store, secret []byte, loc *time.Location) *Service {
	if loc == nil {
		loc = time.UTC
	}
	return &Service{
		store:       store,
		secret:      append([]byte(nil), secret...),
		loc:         loc,
		now:         time.Now,
		lastUserDay: map[string]string{},
	}
}

// RecordInstall 校验并保存一次未登录设备的活跃：同时写匿名活跃、全设备日活与
// 当天功能位。服务端自己决定日期，不使用客户端时钟：本机时间错了也不该把统计
// 挪到另一天。同一个标识同一天重复上报由存储幂等处理，客户端丢失响应后原样
// 重试是安全的。
func (s *Service) RecordInstall(ctx context.Context, ping Ping) error {
	day, _ := s.dayWindow()
	return s.recordInstall(ctx, ping, day)
}

func (s *Service) recordInstall(ctx context.Context, ping Ping, day string) error {
	hash, err := s.hashInstall(ping.InstallID)
	if err != nil {
		return err
	}
	appVersion, platform, features, err := normalizePing(ping)
	if err != nil {
		return err
	}
	return s.store.RecordInstallActive(ctx, hash, day, appVersion, platform, features)
}

// RecordDevice 保存一次登录设备的每日活跃：只写全设备日活、版本、平台与当天
// 功能位，不写匿名安装活跃或登录账号活跃；日期、校验与幂等规则同 [RecordInstall]。
func (s *Service) RecordDevice(ctx context.Context, ping Ping) error {
	day, _ := s.dayWindow()
	return s.recordDevice(ctx, ping, day)
}

func (s *Service) recordDevice(ctx context.Context, ping Ping, day string) error {
	hash, err := s.hashInstall(ping.InstallID)
	if err != nil {
		return err
	}
	appVersion, platform, features, err := normalizePing(ping)
	if err != nil {
		return err
	}
	return s.store.RecordDeviceActive(ctx, hash, day, appVersion, platform, features)
}

// RecordFeatures 保存登录设备或当天稍后新增的功能位，只写功能表，不写匿名
// 活跃；日期仍由服务端决定，成功与重复上报都由存储按天幂等处理。
func (s *Service) RecordFeatures(ctx context.Context, ping Ping) error {
	day, _ := s.dayWindow()
	return s.recordFeatures(ctx, ping, day)
}

func (s *Service) recordFeatures(ctx context.Context, ping Ping, day string) error {
	hash, err := s.hashInstall(ping.InstallID)
	if err != nil {
		return err
	}
	_, _, features, err := normalizePing(ping)
	if err != nil {
		return err
	}
	if len(features) == 0 {
		return nil
	}
	return s.store.MarkInstallFeatures(ctx, hash, day, features)
}

// RecordUserActive 满足 auth.ActivityRecorder 的接口：同一天同一个账号只在第一次
// 调用时写库，之后的请求只读一次内存表。写失败不缓存，下一个请求会再试。
func (s *Service) RecordUserActive(ctx context.Context, userID string) error {
	day := s.today()
	s.mu.Lock()
	if s.lastDay != day {
		// 自然日切换时清空前一天的去重表，避免已删除或长期离线账号无限堆积。
		clear(s.lastUserDay)
		s.lastDay = day
	}
	written := s.lastUserDay[userID] == day
	s.mu.Unlock()
	if written {
		return nil
	}
	if err := s.store.MarkUserActive(ctx, userID, day); err != nil {
		return err
	}
	s.mu.Lock()
	if s.lastDay != day {
		clear(s.lastUserDay)
		s.lastDay = day
	}
	s.lastUserDay[userID] = day
	s.mu.Unlock()
	return nil
}

// Prune 删除保留期之外的匿名活跃，见 ADR-0019 第 4 条。
func (s *Service) Prune(ctx context.Context) error {
	return Prune(ctx, s.store, s.loc, s.now())
}

func (s *Service) today() string {
	day, _ := s.dayWindow()
	return day
}

// dayWindow 返回本次请求采用的服务器自然日、当天起点到下一个服务器零点
// 的剩余时间。处理器把自然日与剩余时间放进成功响应，客户端据此判断是否
// 已经上报过，不依赖设备的日期或时区。
func (s *Service) dayWindow() (string, time.Duration) {
	now := s.now()
	loc := s.loc
	if loc == nil {
		loc = time.UTC
	}
	local := now.In(loc)
	year, month, day := local.Date()
	next := time.Date(year, month, day+1, 0, 0, 0, 0, loc)
	return dayOf(now, loc), next.Sub(now)
}

// hashInstall 校验安装标识的格式并算 HMAC-SHA256。只接受字母、数字、短横线与
// 下划线，这样客户端发来的随机串不会夹带别的信息；原始标识不落库。
func (s *Service) hashInstall(raw string) (string, error) {
	id := strings.TrimSpace(raw)
	if !utf8.ValidString(id) {
		return "", ErrInvalid
	}
	if n := utf8.RuneCountInString(id); n < minInstallRunes || n > maxInstallRunes {
		return "", ErrInvalid
	}
	for _, r := range id {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9', r == '-', r == '_':
		default:
			return "", ErrInvalid
		}
	}
	mac := hmac.New(sha256.New, s.secret)
	_, _ = mac.Write([]byte(id))
	return hex.EncodeToString(mac.Sum(nil)), nil
}

// Prune 按配置时区算出保留期的起点，删除更早的匿名活跃与登录账号活跃。单独导出
// 是为了让启动与每日清理共用同一段计算。
func Prune(ctx context.Context, store Store, loc *time.Location, now time.Time) error {
	if loc == nil {
		loc = time.UTC
	}
	installBefore := dayOf(now.AddDate(0, 0, -ActiveKeepDays), loc)
	if err := store.PruneInstallsBefore(ctx, installBefore); err != nil {
		return err
	}
	if err := store.PruneDeviceActiveBefore(ctx, installBefore); err != nil {
		return err
	}
	if err := store.PruneInstallFeaturesBefore(ctx, installBefore); err != nil {
		return err
	}
	userBefore := dayOf(now.AddDate(0, 0, -UserActiveKeepDays), loc)
	return store.PruneUsersBefore(ctx, userBefore)
}

// PruneLoop 在启动时清理一次，之后每天清理一次，直到 ctx 结束。进程重启不会
// 让数据超过保留期；每天一次的频率对这张表足够，不需要更细的定时。
func PruneLoop(ctx context.Context, store Store, loc *time.Location, log *slog.Logger) {
	prune := func() {
		if err := Prune(ctx, store, loc, time.Now()); err != nil {
			log.Error("prune anonymous activity", slog.String("error", err.Error()))
		}
	}
	periodic.Run(ctx, time.Hour*24, prune)
}
