package llmproxy

import (
	"context"
	"errors"
	"sync"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
)

// Quota tracks tokens used per account, model kind, and local day. The day key is a
// YYYY-MM-DD string in the configured time zone (ZHIXIN_TIMEZONE).
//
// 托管额度先预留再结算：转发前按请求体估算 token 量、乘路由单价折成成本微元并
// Reserve，转发结束后按提供方返回的 usage 结算。预留让同时发起的请求在同一个
// 额度上互相看得见，结算再按实际成本多退少补。
//
// DailyLimit 读取按账号调整过的每日免费额度，覆盖值按积分保存，返回时已经乘积分
// 面值折成成本微元；没有覆盖行时返回 ok=false，由代理用实例默认的共享额度。
// 管理员在后台或 llm_quota 表里调整，见 server/README。
type Quota interface {
	// Used 返回已结算成本微元；kind 为空时返回两类合计。
	Used(ctx context.Context, userID, day string, kind Kind) (int64, error)
	DailyLimit(ctx context.Context, userID string) (int64, bool, error)
	// Reserve 原子预留 want 微元成本，成功时返回 want。keyID 是这次调用用的
	// 模型代理密钥编号，用访问令牌调用时为空字符串；用量按它分开记，额度仍按账号
	// 合计。账号额度或实例预算不足以覆盖 want 时返回 *QuotaExceededError，原因写
	// 在 Reason 里，不再按剩余量截断：调用方据此回 429 并说明是哪种额度用完。
	Reserve(ctx context.Context, userID, day string, kind Kind, keyID string, want int64) (reserved int64, err error)
	// Settle 把这次预留转成实际成本：reserved 从在途预留里扣掉，actual 记进已
	// 结算成本微元。keyID 必须与这次预留相同，结算才会落到同一行。reserved 与 actual
	// 都以微元计（见 CostMicroYuan）；usage 是来源报告的原始拆分，只为统计缓存
	// 命中，不参与扣减。实例账本只调整免费额度内的那一段，超出部分由积分承担
	// （ADR-0070、ADR-0072）。失败按 0 结算时 actual 是 0，成本两列都不变，所以
	// 另外传一次尝试与它失败与否，让后台看得见失败的调用（ADR-0083）。
	//
	// 返回错误时这笔预留不能继续留在账上：实现要退回它，或者留下一条待补偿记录
	// 由之后的请求或补查退掉，不能只把错误交回调用方（ADR-0086）。
	Settle(ctx context.Context, userID, day string, kind Kind, keyID string, reserved, actual int64, usage Usage, attempt SettleAttempt) error
	// InstanceUsed 返回实例当天的账本成本微元，用于展示与判断实例预算。账本与账号
	// 无关，删号不会减少它。
	InstanceUsed(ctx context.Context, day string) (int64, error)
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
// 只有开通即刻收的实例才有积分，内存实现因此可以明确地报告没有这项能力。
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

// QuotaStore 是两种存储实现共同满足的完整额度接口，用于装配与类型断言；
// 消费方只接收自己用到的那个窄接口。
type QuotaStore interface {
	Quota
	QuotaAdmin
	Points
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

// PointsView 是账号的积分视图，用于账号页与管理后台展示。Charged 是当天已经落库成功
// 的核销，Remaining 是可用积分，与额度放行用同一个口径。ChargedKnown 为真表示收款
// 已经开通、Charged 有效；RemainingKnown 为真表示余额副本可用、Remaining 有效。
// SyncedAt 是这份副本对应的快照时刻，零值表示没有副本。
type PointsView struct {
	Charged        int64
	Remaining      int64
	ChargedKnown   bool
	RemainingKnown bool
	SyncedAt       time.Time
}

// PointCharge 是一笔积分核销流水在管理后台的视图。ID 同时是提交给即刻收的
// out_request_no；CostMicroYuan 是这次申请对应的成本微元。它只读，后台不提供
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
	// QuotaReasonInstance 表示实例当天的预算用完，与账号自己的额度无关。
	QuotaReasonInstance QuotaReason = "instance"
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

// quotaLimits 是配额实现接收上限的约定：默认每日额度与实例预算只有配置一处
// 来源，NewHandler 装配时注入给实现，Reserve 用它做原子比较。内存与 PostgreSQL
// 两种实现都实现了这个方法。
//
// microYuanPerPoint 是积分面值：按账号调整的额度以积分保存，实现读出之后乘它折成
// 成本微元再参与判定（docs/积分规则.md 第 2 条）。
type quotaLimits interface {
	SetQuotaLimits(dailyMicroYuan, instanceDailyMicroYuan, microYuanPerPoint int64)
}

// memoryUsageKey matches the dimensions of an llm_usage row.
type memoryUsageKey struct {
	userID, day string
	kind        Kind
	keyID       string
}

type memoryUsageRow struct {
	KeyUsageCounts
}

// MemoryQuota is a Quota kept in process memory.
type MemoryQuota struct {
	mu         sync.Mutex
	usage      map[memoryUsageKey]memoryUsageRow
	keysByUser func(context.Context, string) ([]auth.APIKey, error)
	// limits 是管理后台调整过的免费积分覆盖值；quotaNotes 与 quotaUpdated 跟着覆盖行
	// 一起保存，供后台列表显示备注与保存时间。
	limits       map[string]int64
	quotaNotes   map[string]string
	quotaUpdated map[string]time.Time
	// instance 按自然日保存实例用量，删号之后保留（ADR-0036）。
	instance map[string]int64

	// dailyMicroYuan 与 instanceMicroYuan 是配置里的默认额度与实例预算（微元），
	// 由 NewHandler 装配时注入；小于等于 0 表示不限。
	dailyMicroYuan    int64
	instanceMicroYuan int64
	// microYuanPerPoint 是积分面值，用来把积分覆盖值折成微元；没有注入时按 1。
	microYuanPerPoint int64
}

var _ QuotaStore = (*MemoryQuota)(nil)

func NewMemoryQuota() *MemoryQuota {
	return &MemoryQuota{
		usage:        make(map[memoryUsageKey]memoryUsageRow),
		limits:       map[string]int64{},
		quotaNotes:   map[string]string{},
		quotaUpdated: map[string]time.Time{},
		instance:     map[string]int64{},
	}
}

// SetQuotaLimits 注入配置里的默认每日额度与实例预算（微元）以及积分面值；由
// NewHandler 在装配时调用。
func (m *MemoryQuota) SetQuotaLimits(dailyMicroYuan, instanceDailyMicroYuan, microYuanPerPoint int64) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.dailyMicroYuan = dailyMicroYuan
	m.instanceMicroYuan = instanceDailyMicroYuan
	m.microYuanPerPoint = microYuanPerPoint
}

// pointsToMicroYuanLocked 把按积分保存的覆盖值折成成本微元。调用方必须持有 m.mu。
func (m *MemoryQuota) pointsToMicroYuanLocked(points int64) int64 {
	return PointsToMicroYuan(points, m.microYuanPerPoint)
}

// Used 返回已经结算的成本微元，不包含在途预留：展示与核销用这一份。
func (m *MemoryQuota) Used(_ context.Context, userID, day string, kind Kind) (int64, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.accountUsageLocked(userID, day, kind).CostMicroYuan, nil
}

func (m *MemoryQuota) accountUsageLocked(userID, day string, kind Kind) KeyUsageCounts {
	var counts KeyUsageCounts
	for key, row := range m.usage {
		if key.userID == userID && key.day == day && (kind == "" || key.kind == kind) {
			counts.add(row.KeyUsageCounts)
		}
	}
	return counts
}

// Reserve 在锁里完成比较与扣减，同一账号或同一天的并发请求不会各自读到旧值。
// 比较用账号合计，记在这一次调用的密钥那一行；不足以覆盖 want 时返回带原因的
// 错误，不再截断（ADR-0071、ADR-0072）。
func (m *MemoryQuota) Reserve(_ context.Context, userID, day string, kind Kind, keyID string, want int64) (int64, error) {
	if want < 0 {
		return 0, &QuotaExceededError{Reason: QuotaReasonAccount}
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	key := memoryUsageKey{userID, day, kind, keyID}
	limit, limited := m.accountLimitLocked(userID)
	free := int64(0)
	if limited {
		counts := m.accountUsageLocked(userID, day, "")
		free = FreeRemaining(limit, counts.CostMicroYuan+counts.ReservedMicroYuan)
	}
	if limited && (want > free || (want == 0 && free <= 0)) {
		return 0, &QuotaExceededError{Reason: QuotaReasonAccount}
	}
	// 实例账本只累计免费额度内的部分：超出免费额度、由积分承担的量已经有收入
	// 覆盖，不再占用给免费额度兜底的实例预算（ADR-0070）。
	instance := InstancePortion(want, free, limited)
	if m.instanceMicroYuan > 0 && instance > max(0, m.instanceMicroYuan-m.instance[day]) {
		return 0, &QuotaExceededError{Reason: QuotaReasonInstance}
	}
	if want > 0 {
		row := m.usage[key]
		row.ReservedMicroYuan += want
		m.usage[key] = row
		m.instance[day] += instance
	}
	return want, nil
}

func (m *MemoryQuota) Settle(_ context.Context, userID, day string, kind Kind, keyID string, reserved, actual int64, usage Usage, attempt SettleAttempt) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	key := memoryUsageKey{userID, day, kind, keyID}
	row := m.usage[key]
	row.InputTokens += usage.Input
	row.CachedTokens += usage.Cached
	row.Attempts += max(0, attempt.Attempts)
	row.Failures += max(0, attempt.Failures)

	// 实例账本只加减免费额度内的部分。
	instance := InstanceDelta(reserved, actual, 0, false)
	if limit, limited := m.accountLimitLocked(userID); limited {
		counts := m.accountUsageLocked(userID, day, "")
		before := max(0, counts.CostMicroYuan+counts.ReservedMicroYuan-reserved)
		free := FreeRemaining(limit, before)
		instance = InstanceDelta(reserved, actual, free, true)
	}
	row.ReservedMicroYuan = max(0, row.ReservedMicroYuan-reserved)
	row.CostMicroYuan = max(0, row.CostMicroYuan+actual)
	if row.KeyUsageCounts == (KeyUsageCounts{}) {
		delete(m.usage, key)
	} else {
		m.usage[key] = row
	}
	m.instance[day] = max(0, m.instance[day]+instance)
	return nil
}

func (m *MemoryQuota) InstanceUsed(_ context.Context, day string) (int64, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.instance[day], nil
}

// Points 在内存实现里没有积分：本地联调不配即刻收，返回未知，接口不回这两个数。
func (m *MemoryQuota) Points(context.Context, string, string) (PointsView, error) {
	return PointsView{}, nil
}

// PointCharges 在内存实现里没有积分流水：本地联调不配即刻收，后台的积分一节只显示
// 没有开通收款。
func (m *MemoryQuota) PointCharges(context.Context, string, int) ([]PointCharge, error) {
	return nil, nil
}

// RefreshPoints 在内存实现里没有余额可查，报告没有开通收款。
func (m *MemoryQuota) RefreshPoints(context.Context, string) (bool, error) {
	return false, nil
}

// InstancePortion 返回一次预留里应当记进实例账本的成本微元：只有免费额度内的
// 部分占用实例预算，超出免费额度、由积分承担的量不占（ADR-0070）。内存与
// PostgreSQL 两种实现都调用它，免费额度的口径只维护这一处。
func InstancePortion(reserved, freeRemaining int64, limited bool) int64 {
	if !limited {
		return reserved
	}
	return min(reserved, freeRemaining)
}

// FreeRemaining 返回免费额度在已经占用量之后还剩多少。used 是这次请求开始之前
// 已经结算与在途预留的合计；两种存储都从这里取剩余量，额度口径只维护一处。
func FreeRemaining(limit, used int64) int64 {
	return max(0, limit-used)
}

// InstanceDelta 返回一次结算应当给实例账本加的量：预留与结算都只调整免费额度
// 内的那一段，差额因此是“实际量在免费段内的部分”减去“预留量在免费段内的部分”。
// freeRemaining 是这次请求开始时免费额度的剩余量，由各存储按自己的账目算出；
// limited 为假表示不限额度，整笔都进实例账本（ADR-0070）。
func InstanceDelta(reserved, actual, freeRemaining int64, limited bool) int64 {
	if !limited {
		return actual - reserved
	}
	free := max(0, freeRemaining)
	return min(actual, free) - min(reserved, free)
}

// accountLimitLocked 返回账号当天的额度：覆盖值优先，其次配置的默认值；都没有
// 时 ok 为 false，表示不限额度。调用方必须持有 m.mu。
func (m *MemoryQuota) accountLimitLocked(userID string) (int64, bool) {
	if points, ok := m.limits[userID]; ok {
		return m.pointsToMicroYuanLocked(points), true
	}
	limit := m.dailyMicroYuan
	return limit, limit > 0
}

// SetDailyLimit 调整一个账号的每日免费积分，供本地联调与测试使用；生产上改
// llm_quota 表。它只写额度值，不走管理后台的保存流程，所以在这里补上
// quotaUpdated：QuotaOverride 用 UpdatedAt 的零值表示没有这一行，有额度覆盖却
// 没有保存时间会让后台把这一行当成不存在。
func (m *MemoryQuota) SetDailyLimit(userID string, points int64) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.limits[userID] = points
	m.quotaUpdated[userID] = time.Now().UTC()
}

func (m *MemoryQuota) DailyLimit(_ context.Context, userID string) (int64, bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	points, ok := m.limits[userID]
	if !ok {
		return 0, false, nil
	}
	return m.pointsToMicroYuanLocked(points), true, nil
}

// QuotaOverrides 汇总这一批账号里调整过的额度；没有覆盖的账号不出现在结果里。
func (m *MemoryQuota) QuotaOverrides(_ context.Context, userIDs []string) (map[string]QuotaOverride, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := make(map[string]QuotaOverride, len(userIDs))
	for _, userID := range userIDs {
		override := QuotaOverride{}
		found := false
		if limit, ok := m.limits[userID]; ok {
			value := limit
			override.DailyPoints = &value
			found = true
		}
		if note, ok := m.quotaNotes[userID]; ok {
			override.Note = note
			found = true
		}
		if updated, ok := m.quotaUpdated[userID]; ok {
			override.UpdatedAt = updated
			found = true
		}
		if found {
			out[userID] = override
		}
	}
	return out, nil
}

// SetQuotaOverride 整体替换一个账号的覆盖值；额度与备注都为空时删除覆盖，
// 与 PostgreSQL 的 upsert 分支保持同一语义。
func (m *MemoryQuota) SetQuotaOverride(_ context.Context, userID string, daily *int64, note string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if daily == nil && note == "" {
		m.clearQuotaOverrideLocked(userID)
		return nil
	}
	m.setLimitLocked(userID, daily)
	m.quotaNotes[userID] = note
	m.quotaUpdated[userID] = time.Now().UTC()
	return nil
}

func (m *MemoryQuota) ClearQuotaOverride(_ context.Context, userID string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.clearQuotaOverrideLocked(userID)
	return nil
}

func (m *MemoryQuota) setLimitLocked(userID string, limit *int64) {
	if limit == nil {
		delete(m.limits, userID)
		return
	}
	m.limits[userID] = *limit
}

func (m *MemoryQuota) clearQuotaOverrideLocked(userID string) {
	delete(m.limits, userID)
	delete(m.quotaNotes, userID)
	delete(m.quotaUpdated, userID)
}

// DeleteUser 清掉账号自己的用量与额度覆盖值。实例账本不在这里清：它记录的是
// 提供方已经计费的用量，删号不会让那笔费用消失（ADR-0036）。
func (m *MemoryQuota) DeleteUser(_ context.Context, userID string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	for key := range m.usage {
		if key.userID == userID {
			delete(m.usage, key)
		}
	}
	m.clearQuotaOverrideLocked(userID)
	return nil
}
