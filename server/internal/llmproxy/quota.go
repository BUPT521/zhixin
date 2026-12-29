package llmproxy

import (
	"context"
	"crypto/rand"
	"errors"
	"time"
)

type reservationKey struct{}

// WithReservation identifies one upstream attempt across reserve, settle and compensation.
// The ID is generated locally, independent of client request and session identifiers.
func WithReservation(ctx context.Context) context.Context {
	return context.WithValue(ctx, reservationKey{}, rand.Text())
}

func ReservationID(ctx context.Context) string {
	id, _ := ctx.Value(reservationKey{}).(string)
	return id
}

// Quota tracks user point units independently from supplier micro-yuan. The
// day is the task acceptance date in ZHIXIN_TIMEZONE. Key requests consume
// purchased points only. Accounting in ctx identifies each upstream attempt.
type Quota interface {
	Used(ctx context.Context, userID, day string, kind Kind) (int64, error)
	DailyLimit(ctx context.Context, userID string) (int64, bool, error)
	Reserve(ctx context.Context, userID, day string, kind Kind, keyID string, want int64) (int64, error)
	Settle(ctx context.Context, userID, day string, kind Kind, keyID string, reserved, actual int64, usage Usage, attempt SettleAttempt) error
}

// QuotaAdmin 是管理后台调整账号额度用的写读接口。它与转发路径的 Quota 分开：
// 后台的列表、保存与清除不改变放行语义，也不该被代理依赖。
type QuotaAdmin interface {
	// QuotaOverrides 批量读取管理后台用到的额度覆盖行。它只返回有覆盖的账号，
	// 没有出现说明这一类额度走实例默认值；一次读回一页账号，避免逐行查询。
	QuotaOverrides(ctx context.Context, userIDs []string) (map[string]QuotaOverride, error)
	// SetQuotaOverride 整体替换账号的每日免费积分覆盖值。额度与备注都为空时删除覆盖行。
	SetQuotaOverride(ctx context.Context, userID string, daily *int64, note string) error
	// ClearQuotaOverride 删除覆盖行，这个账号回到实例默认额度。
	ClearQuotaOverride(ctx context.Context, userID string) error
}

// Points 是积分与余额的只读查询接口，供账号页与管理后台使用。它与 Quota 分开：
// 只有开通即刻收的实例才有积分。
type Points interface {
	// Points 返回账号当天核销成功的积分和余额中尚未占用的整积分。两个数各自有一个“已知”
	// 标记：没有开通收款时都给不出，余额副本还没建好或账号还没有副本时只给已核销
	// 积分，接口据此分别决定哪个字段回 null，见 ADR-0073。
	Points(ctx context.Context, userID, day string) (PointsView, error)
	// PointCharges 返回账号最近的核销流水，新到旧，供管理后台查看；没有开通收款时
	// 返回空。只读，不改变流水状态。
	PointCharges(ctx context.Context, userID string, limit int) ([]PointCharge, error)
	// RefreshPoints 同步查询一次即刻收的余额并覆盖本地副本，供管理后台的“刷新余额”
	// 使用；没有开通收款时返回 false，表示这次没有查询。
	RefreshPoints(ctx context.Context, userID string) (bool, error)
}

// QuotaStore 是完整的额度接口，用于装配与类型断言；
// 消费方只接收自己用到的那个窄接口。
type QuotaStore interface {
	Quota
	QuotaAdmin
	Points
	PointGranter
}

// ErrGrantConflict 表示同一账号的发放幂等键已经存在，但本次积分或备注与原记录不一致。
var ErrGrantConflict = errors.New("llmproxy: 额度发放请求号冲突")

// ErrGrantLimitExceeded 表示累计发放的积分超出账本计数上限。
var ErrGrantLimitExceeded = errors.New("llmproxy: 累计发放积分超出上限")

// PointGrant 是一笔管理后台手动增加的购买额度记录（独立于支付宝即刻收）。
type PointGrant struct {
	ID        string
	RequestID string
	Points    int64
	Note      string
	CreatedAt time.Time
}

// PointGranter 是管理后台手动增加购买额度与读取发放流水的接口。
// 它与转发路径的 Quota 及即刻收的 Points 分开：只有管理后台依赖它。
type PointGranter interface {
	// GrantPoints 按 (userID, requestID) 幂等追加正整数购买积分；created 为真表示本次新建。
	GrantPoints(ctx context.Context, userID, requestID string, points int64, note string) (grant PointGrant, created bool, err error)
	// PointGrants 返回账号最近的手动发放流水，新到旧。
	PointGrants(ctx context.Context, userID string, limit int) ([]PointGrant, error)
}

// QuotaOverride 是管理后台看到的一个账号额度覆盖行，DailyPoints 以积分计。指针为空
// 表示这一项没有单独调整过，实际放行时用配置的默认免费积分；UpdatedAt 为零值表示
// 没有这一行。
type QuotaOverride struct {
	DailyPoints *int64
	Note        string
	UpdatedAt   time.Time
}

// SettleAttempt 是这次结算对应的尝试与它的结果。失败的尝试按 ADR-0070 记 0，
// tokens 与 reserved_tokens 都不留痕迹，后台因此要靠这两个计数才看得见一直在
// 失败的密钥（ADR-0083）。两者只进 llm_usage 的两列统计，不参与额度判定、预留
// 与核销，也不改变已有的 token 数字。
type SettleAttempt struct {
	// Attempts 是这一次结算对应的尝试次数，通常是 1。
	Attempts int64
	// Failures 是其中失败、按 0 结算的次数，通常是 0 或 1。
	Failures int64
}

// attemptOf 返回一次尝试、失败的记一次失败。
func attemptOf(failed bool) SettleAttempt {
	out := SettleAttempt{Attempts: 1}
	if failed {
		out.Failures = 1
	}
	return out
}

// PointsView 是账号的积分视图，用于账号页与管理后台展示。Charged 是当天即刻收已经落库成功
// 的核销，Remaining 是即刻收余额中尚未占用的整积分。ChargedKnown 为真表示收款已经开通、
// Charged 有效；RemainingKnown 为真表示即刻收余额副本可用、Remaining 有效。
// SyncedAt 是这份副本对应的快照时刻，零值表示没有副本。
// GrantTotal、GrantRemaining、GrantUsedToday 与 GrantWaivedToday 对应独立于即刻收的本地赠送额度池，
// 未开通即刻收时也照常返回；用户侧展示合计可用量，后台分开展示。
type PointsView struct {
	Charged          int64
	Remaining        int64
	ChargedKnown     bool
	RemainingKnown   bool
	SyncedAt         time.Time
	GrantTotal       int64
	GrantRemaining   int64
	GrantUsedToday   int64
	GrantWaivedToday int64
}

// PointCharge 是一笔积分核销流水在管理后台的视图。ID 同时是提交给即刻收的
// out_request_no；CostMicroYuan 是这次申请对应的积分子单位。它只读，后台不提供
// 撤销或补扣。
type PointCharge struct {
	ID            string
	Day           time.Time
	Points        int64
	CostMicroYuan int64
	Status        string
	CreatedAt     time.Time
	UpdatedAt     time.Time
}

// ErrQuotaExceeded 表示账号当日额度或实例总预算不足；代理据此回 429
// quota_exceeded，调用方用 errors.Is 判断。具体原因见 QuotaExceededError。
var ErrQuotaExceeded = errors.New("llmproxy: 托管额度不足")

// QuotaReason 说明这次 429 用的是哪一种额度。客户端按它决定是引导购买积分，还是
// 只说稍后再试（ADR-0071）。
type QuotaReason string

const (
	// QuotaReasonAccount 表示账号当天的免费额度用完，也没有可用的积分。
	QuotaReasonAccount QuotaReason = "account"
	// QuotaReasonPoints 表示免费额度用完，可用积分不够这一次预留。
	QuotaReasonPoints QuotaReason = "points"
	// QuotaReasonProvider 表示提供方总预算不足，增加购买积分无法解除限制。
	QuotaReasonProvider QuotaReason = "provider"
	// QuotaReasonSyncing 表示余额副本缺失或过期、服务端刚刚排了一次查询，这一轮
	// 还不能确定积分够不够。客户端只提示稍后重试，不引导购买，见 ADR-0073。
	QuotaReasonSyncing QuotaReason = "syncing"
)

// QuotaExceededError 是预留被拒的原因。errors.Is(err, ErrQuotaExceeded) 对每一类
// 原因都成立，errors.As 取到它就能读出原因。
type QuotaExceededError struct{ Reason QuotaReason }

func (e *QuotaExceededError) Error() string {
	return "llmproxy: 托管额度不足（" + string(e.Reason) + "）"
}

// Is 让 errors.Is(err, ErrQuotaExceeded) 对每一类原因都成立。
func (e *QuotaExceededError) Is(target error) bool { return target == ErrQuotaExceeded }

// quotaLimits 注入账号默认额度及积分内部精度，采购预算单独设置。
type quotaLimits interface {
	SetQuotaLimits(dailyUnits, _, unitsPerPoint int64)
}

// FreeRemaining 返回免费额度在已经占用量之后还剩多少。used 是这次请求开始之前
// 已经结算与在途预留的合计。
func FreeRemaining(limit, used int64) int64 {
	return max(0, limit-used)
}
