package feedback

import (
	"context"
	"log/slog"
	"net/mail"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/BUPT521/zhixin/server/internal/periodic"
)

// 反馈各字段的上限。正文限 4000 字，够写清一次问题；诊断摘要是客户端从本机
// 诊断记录里截取的片段，限 64 KiB 量级，不让它变成第二份数据上传。上限写在
// 代码里而不是配置里：客户端按契约填，服务端换个实例也不应忽然拒收。
const (
	MaxContentRunes     = 4000
	MaxDiagnosticsBytes = 65536
	MaxAppVersionRunes  = 64
	MaxPlatformRunes    = 32
	MaxContactBytes     = 254
)

// Submission 是处理器从请求里取出、还没校验的一条反馈。
type Submission struct {
	Content     string
	Contact     string
	AppVersion  string
	Platform    string
	Diagnostics string
}

// Receipt 是保存成功之后返回给客户端的回执。
type Receipt struct {
	ID        string
	CreatedAt time.Time
}

// Service 负责字段校验与编号；处理器只管 HTTP，存储只管保存。
type Service struct {
	store    Store
	now      func() time.Time
	keepDays int
}

// NewService 返回的 Service 默认不清理历史：保留天数只由配置层给出，装配处
// 按 ZHIXIN_FEEDBACK_KEEP_DAYS 调用 SetKeepDays，这里不再写一份与配置默认值
// 相同的兜底，免得两处靠人工同步。
func NewService(store Store) *Service {
	return &Service{store: store, now: time.Now}
}

// SetKeepDays 设置反馈的保留天数，与 ZHIXIN_FEEDBACK_KEEP_DAYS 对应；设成 0
// 表示不清理。装配处读完配置调用一次即可。
func (s *Service) SetKeepDays(days int) { s.keepDays = days }

// Prune 删除保留期之外的反馈，返回删除的行数。保留期按保留天数从当天倒推，
// 边界当天保留。keepDays 为 0 或负数时不清理。
func (s *Service) Prune(ctx context.Context) (int64, error) {
	if s.keepDays <= 0 {
		return 0, nil
	}
	before := s.now().UTC().AddDate(0, 0, -s.keepDays)
	return s.store.DeleteBefore(ctx, before)
}

// PruneLoop 在启动时清理一次，之后每天清理一次，直到 ctx 结束。模式与
// retention.PruneLoop 相同：进程重启不会让反馈超过保留期，每天一次对这张表
// 足够。清理失败只记日志，等下一次再试。
func (s *Service) PruneLoop(ctx context.Context, log *slog.Logger) {
	prune := func() {
		deleted, err := s.Prune(ctx)
		if err != nil {
			log.Error("prune feedback", slog.String("error", err.Error()))
			return
		}
		if deleted > 0 {
			log.Info("pruned feedback", slog.Int64("rows", deleted))
		}
	}
	periodic.Run(ctx, time.Hour*24, prune)
}

// Submit 校验并保存一条反馈。任何字段不合格都返回 ErrInvalidInput，客户端
// 据此提示用户修改；存储失败原样上抛，由处理器按内部错误处理。
func (s *Service) Submit(ctx context.Context, sub Submission) (Receipt, error) {
	if err := ctx.Err(); err != nil {
		return Receipt{}, err
	}
	item, err := prepare(sub)
	if err != nil {
		return Receipt{}, err
	}
	item.ID = newID()
	// 回执与管理后台读出的 PostgreSQL 时间戳使用相同的微秒精度。
	item.CreatedAt = s.now().UTC().Truncate(time.Microsecond)
	if err := s.store.CreateFeedback(ctx, item); err != nil {
		return Receipt{}, err
	}
	return Receipt{ID: item.ID, CreatedAt: item.CreatedAt}, nil
}

// prepare 做纯校验与规范化，不碰存储，方便单独核对边界。
func prepare(sub Submission) (Item, error) {
	// PostgreSQL 的 text 不接受 NUL，须在写库前按输入错误处理。
	for _, value := range []string{sub.Content, sub.Contact, sub.AppVersion, sub.Platform, sub.Diagnostics} {
		if strings.IndexByte(value, 0) >= 0 || !utf8.ValidString(value) {
			return Item{}, ErrInvalidInput
		}
	}
	content := strings.TrimSpace(sub.Content)
	if n := utf8.RuneCountInString(content); n < 1 || n > MaxContentRunes {
		return Item{}, ErrInvalidInput
	}
	contact, err := cleanContact(sub.Contact)
	if err != nil {
		return Item{}, err
	}
	appVersion := strings.TrimSpace(sub.AppVersion)
	if utf8.RuneCountInString(appVersion) > MaxAppVersionRunes {
		return Item{}, ErrInvalidInput
	}
	platform := strings.TrimSpace(sub.Platform)
	if utf8.RuneCountInString(platform) > MaxPlatformRunes {
		return Item{}, ErrInvalidInput
	}
	diagnostics := strings.TrimSpace(sub.Diagnostics)
	if len(diagnostics) > MaxDiagnosticsBytes {
		return Item{}, ErrInvalidInput
	}
	return Item{
		Content:     content,
		Contact:     contact,
		AppVersion:  appVersion,
		Platform:    platform,
		Diagnostics: diagnostics,
	}, nil
}

// cleanContact 接受空值与一个普通邮箱地址。规则与注册一致：转小写、只用地址
// 本身；契约层把带显示名的写法解析成地址之后再进来，这里再核对一遍，直接调用
// 服务层时也不接受显示名。不合法时让整条反馈失败，客户端应提示用户改邮箱再提交，
// 不能悄悄丢掉用户写的联系地址。
func cleanContact(raw string) (string, error) {
	contact := strings.ToLower(strings.TrimSpace(raw))
	if contact == "" {
		return "", nil
	}
	addr, err := mail.ParseAddress(contact)
	if err != nil || addr.Address != contact || len(contact) > MaxContactBytes {
		return "", ErrInvalidInput
	}
	return contact, nil
}
