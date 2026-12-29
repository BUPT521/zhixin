package pg

import (
	"context"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/nowpay"
	"github.com/BUPT521/zhixin/server/internal/store/db"
)

// SetQuotaLimits 使用固定的积分子单位。中间位置不再承载任何全站免费限制。
func (s *Store) SetQuotaLimits(dailyMicroYuan, _, microYuanPerPoint int64) {
	s.dailyMicroYuan = dailyMicroYuan
	if microYuanPerPoint <= 0 {
		microYuanPerPoint = config.PointUnits
	}
	s.microYuanPerPoint = microYuanPerPoint
}

// SetProviderBudget 设置免费与付费调用共用的每日总预算，单位为微元。
func (s *Store) SetProviderBudget(limit int64) {
	s.providerDailyMicroYuan = limit
}

// 购买积分跨日共用，预留、结算与积分核销申请必须使用同一把账号锁。
func quotaLockKey(userID string) string {
	return "nowpay:charge:" + userID
}

// Reserve 用账号锁原子核对用户积分、消费授权和幂等编号。供应商预留采用独立报价，
// 在同一事务的最后一步更新采购账，任一检查失败都不留下用户占用。
func (s *Store) Reserve(ctx context.Context, userID, day string, kind llmproxy.Kind, keyID string, want int64) (int64, error) {
	if want < 0 {
		return 0, &llmproxy.QuotaExceededError{Reason: llmproxy.QuotaReasonAccount}
	}
	// 上一次结算失败留下的预留先补退，再判断额度：不退的话这笔预留一直占着当天
	// 的额度，用户只看到 429 却看不到用量（ADR-0086）。补退失败只记日志，不影响
	// 这一次预留，全局补查与下一次请求还会再试。
	if _, err := s.retrySettlements(ctx, userID); err != nil {
		s.log.Warn("retry the failed settlement", "user_id", userID, "error", err)
	}
	// 先安排补查尚未确认的核销，不在请求路径上调用即刻收。
	if s.nowpay != nil {
		s.nowpay.Resume(ctx, userID)
	}
	date, err := pgDate(day)
	if err != nil {
		return 0, err
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return 0, fmt.Errorf("pg: 开始额度预留事务失败: %w", err)
	}
	// 提交成功之后 Rollback 是空操作；任何失败路径都由这里回滚。
	defer func() { _ = tx.Rollback(ctx) }()
	// 锁随事务结束自动释放，按 userID 隔离，进程崩溃也不会留下锁。
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtext($1))`, quotaLockKey(userID)); err != nil {
		return 0, fmt.Errorf("pg: 锁定账号当日额度失败: %w", err)
	}
	q := db.New(tx)
	limit, limited, err := s.accountLimit(ctx, q, userID)
	if err != nil {
		return 0, err
	}
	used, err := usedCost(ctx, q, userID, date)
	if err != nil {
		return 0, err
	}
	a, tracked := llmproxy.AccountingFrom(ctx)
	providerWant := want
	// 免费额度只冲抵应用门的用量：开放门的用量从免费额度的判定里剥离，不享每日
	// 免费积分（ADR-0156 决定 4）。
	freeRemaining := int64(0)
	if limited {
		freeRemaining = used.FreeRemaining(limit)
	}
	if tracked {
		reservedFree := int64(0)
		if keyID == "" {
			reservedFree = want
			if limited {
				reservedFree = min(want, freeRemaining)
			}
		}
		if err := reserveAttempt(ctx, q, userID, keyID, date, kind, want, reservedFree, a); err != nil {
			return 0, err
		}
		providerWant = a.ProviderReserved
	}
	// 这次预留里应当由购买积分承担的量：应用门是免费额度之外的部分，开放门是整额。
	paidDue := want - freeRemaining
	if keyID != "" {
		paidDue = want
	}
	// 应用门只在免费额度不够这一次预留时才读付费余额（额度内的请求不读余额，也不触发
	// 查询）；want 为 0 且免费额度已耗尽时同样检查是否仍有积分可用。开放门一律核对
	// 付费余额（本地赠送池 + 即刻收余额副本），没有余额时回 points。
	if keyID != "" || (limited && (paidDue > 0 || (want == 0 && freeRemaining <= 0))) {
		// 可用积分的判定按两扇门的累计用量算：免费额度只冲抵应用门这一份。
		paidUsage := used.Chargeable(limit, limited)
		paid, hasPoints, syncing, err := s.paidMicroYuan(ctx, q, userID, date, paidUsage, paidDue, limit)
		if err != nil {
			return 0, err
		}
		if paidDue > paid || (want == 0 && paid <= 0 && !hasPoints) {
			// 余额副本缺失或过期、刷新刚刚入队时，这一轮说不准是不是真的不够，
			// 回 syncing 让应用门的客户端稍后重试；副本新鲜却不够时，有积分是
			// points，没有积分是 account（ADR-0073）。开放门一律回 points，脚本
			// 据此去充值（ADR-0156 决定 4）。
			reason := llmproxy.QuotaReasonAccount
			switch {
			case keyID != "":
				reason = llmproxy.QuotaReasonPoints
			case syncing:
				reason = llmproxy.QuotaReasonSyncing
			case hasPoints:
				reason = llmproxy.QuotaReasonPoints
			}
			return 0, &llmproxy.QuotaExceededError{Reason: reason}
		}
	}
	if tracked {
		maxUnits, reason, err := s.spendingCeiling(ctx, q, userID, date, keyID, used, limit, limited, 0, kind, a)
		if err != nil {
			return 0, err
		}
		if want > maxUnits {
			return 0, &llmproxy.QuotaExceededError{Reason: reason}
		}
	}
	if id := a.AttemptID; id != "" && (want > 0 || tracked) {
		if err := q.StartReservation(ctx, db.StartReservationParams{ID: id, UserID: userID, Day: date, Kind: string(kind), ApiKeyID: keyID, ReservedMicroYuan: want}); err != nil {
			return 0, fmt.Errorf("pg: 登记预留编号失败: %w", err)
		}
	}
	if want > 0 {
		if err := q.AddReservedCostMicroYuan(ctx, db.AddReservedCostMicroYuanParams{
			UserID: userID, Day: date, Kind: string(kind), ApiKeyID: keyID, ReservedMicroYuan: want,
		}); err != nil {
			return 0, fmt.Errorf("pg: 写入额度预留失败: %w", err)
		}
	}
	var providerUsed int64
	if providerWant > 0 {
		providerUsed, err = q.AdjustProviderUsage(ctx, db.AdjustProviderUsageParams{Day: date, Delta: providerWant})
		if err != nil {
			return 0, fmt.Errorf("pg: 预留采购费用失败: %w", err)
		}
		if s.providerDailyMicroYuan > 0 && providerUsed > s.providerDailyMicroYuan {
			return 0, &llmproxy.QuotaExceededError{Reason: llmproxy.QuotaReasonProvider}
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return 0, fmt.Errorf("pg: 提交额度预留失败: %w", err)
	}
	s.warnProviderBudget(day, providerUsed, providerWant)
	return want, nil
}

func (s *Store) warnProviderBudget(day string, used, delta int64) {
	limit := s.providerDailyMicroYuan
	if limit <= 0 || delta <= 0 {
		return
	}
	for _, percent := range []int64{70, 90, 100} {
		threshold := limit/100*percent + (limit%100*percent+99)/100
		if used-delta < threshold && used >= threshold {
			s.log.Warn("provider_daily_budget", "day", day, "threshold_percent", percent,
				"used_micro_yuan", used, "limit_micro_yuan", limit)
		}
	}
}

// accountLimit 返回账号当天的额度：覆盖值优先，其次配置的默认值；都没有时 ok 为
// false，表示不限额度。
func (s *Store) accountLimit(ctx context.Context, q *db.Queries, userID string) (int64, bool, error) {
	points, limited, err := quotaOverride(ctx, q, userID)
	limit := llmproxy.PointsToMicroYuan(points, s.microYuanPerPoint)
	if !limited && s.dailyMicroYuan > 0 {
		limit, limited = s.dailyMicroYuan, true
	}
	return limit, limited, err
}

// Used 返回当天已结算积分子单位。用途为空时返回两类合计。
func (s *Store) Used(ctx context.Context, userID, day string, kind llmproxy.Kind) (int64, error) {
	date, err := pgDate(day)
	if err != nil {
		return 0, err
	}
	return settledCost(ctx, s.q, userID, date, kind)
}

// DailyLimit 返回按账号调整的每日免费额度，以积分子单位表示。
func (s *Store) DailyLimit(ctx context.Context, userID string) (int64, bool, error) {
	points, ok, err := quotaOverride(ctx, s.q, userID)
	return llmproxy.PointsToMicroYuan(points, s.microYuanPerPoint), ok, err
}

// quotaOverride 读出按账号调整的每日免费积分；没有行或者列为空时 ok 为 false。
func quotaOverride(ctx context.Context, q *db.Queries, userID string) (int64, bool, error) {
	limit, err := q.LLMQuotaOverride(ctx, userID)
	if errors.Is(err, pgx.ErrNoRows) {
		return 0, false, nil
	}
	if err != nil {
		return 0, false, err
	}
	return limit.Int64, limit.Valid, nil
}

// usedCost 返回账号当天占用的积分子单位，即已结算成本与在途预留之和，按调用凭据
// 拆成应用门与开放门两份；额度判定必须看这个合计，否则同时发起的请求会各自按
// 旧值通过。没有行时两份都是 0（聚合查询总会返回一行）。
func usedCost(ctx context.Context, q *db.Queries, userID string, day pgtype.Date) (llmproxy.SplitCost, error) {
	return usedExcludingAttempt(ctx, q, userID, day, "")
}

// 结算超出预留时，额度检查从总用量和任务明细中一起扣除当前预留。
func usedExcludingAttempt(ctx context.Context, q *db.Queries, userID string, day pgtype.Date, exclude string) (llmproxy.SplitCost, error) {
	used, err := q.UsedCostMicroYuan(ctx, db.UsedCostMicroYuanParams{UserID: userID, Day: day, ExcludeAttempt: exclude})
	if err != nil {
		return llmproxy.SplitCost{}, fmt.Errorf("pg: 读取账号当日用量失败: %w", err)
	}
	return llmproxy.SplitCost{App: used.AppMicroYuan, Key: used.KeyMicroYuan, AppFree: used.AppFree, AppPaid: used.AppPaid}, nil
}

// settledCost 返回账号当天已结算积分子单位，核销与展示只看这一份：在途
// 预留还没有产生实际费用，算进去会在并发时多扣积分（ADR-0071、ADR-0072）。
func settledCost(ctx context.Context, q *db.Queries, userID string, day pgtype.Date, kind llmproxy.Kind) (int64, error) {
	settled, err := q.SettledCostMicroYuan(ctx, db.SettledCostMicroYuanParams{UserID: userID, Day: day, Kind: string(kind)})
	if errors.Is(err, pgx.ErrNoRows) {
		return 0, nil
	}
	if err != nil {
		return 0, fmt.Errorf("pg: 读取账号已结算用量失败: %w", err)
	}
	return settled, nil
}

// settledCostSplit 返回账号当天已结算积分子单位，按调用凭据拆成应用门与开放门
// 两份；核销与购买积分放行看这一份，用途为空时汇总全部用途。聚合查询总会返回
// 一行，没有用量时两份都是 0。
func settledCostSplit(ctx context.Context, q *db.Queries, userID string, day pgtype.Date, kind llmproxy.Kind) (llmproxy.SplitCost, error) {
	settled, err := q.SettledCostMicroYuanBySource(ctx, db.SettledCostMicroYuanBySourceParams{
		UserID: userID, Day: day, Kind: string(kind),
	})
	if err != nil {
		return llmproxy.SplitCost{}, fmt.Errorf("pg: 读取账号已结算用量失败: %w", err)
	}
	return llmproxy.SplitCost{App: settled.AppMicroYuan, Key: settled.KeyMicroYuan, AppFree: settled.AppFree, AppPaid: settled.AppPaid}, nil
}

// QuotaOverrides 批量读取管理后台用到的额度覆盖行；没有覆盖的账号不出现在
// 结果里，调用方按实例默认值显示。一次查询取回一页账号，列表不必逐行读库。
func (s *Store) QuotaOverrides(ctx context.Context, userIDs []string) (map[string]llmproxy.QuotaOverride, error) {
	out := make(map[string]llmproxy.QuotaOverride, len(userIDs))
	if len(userIDs) == 0 {
		return out, nil
	}
	rows, err := s.q.AccountQuotasByUsers(ctx, userIDs)
	if err != nil {
		return nil, fmt.Errorf("pg: 读取账号额度失败: %w", err)
	}
	for _, row := range rows {
		override := llmproxy.QuotaOverride{Note: row.Note}
		if row.DailyPoints.Valid {
			value := row.DailyPoints.Int64
			override.DailyPoints = &value
		}
		if row.UpdatedAt.Valid {
			override.UpdatedAt = row.UpdatedAt.Time
		}
		out[row.UserID] = override
	}
	return out, nil
}

// SetQuotaOverride 整体替换一个账号的额度覆盖值；额度与备注都为空时删除
// 覆盖行。账号不存在时外键会拒绝写入，调用方先用
// UserByID 核对。
func (s *Store) SetQuotaOverride(ctx context.Context, userID string, daily *int64, note string) error {
	if daily == nil && note == "" {
		return s.ClearQuotaOverride(ctx, userID)
	}
	if err := s.q.UpsertAccountQuota(ctx, db.UpsertAccountQuotaParams{
		UserID:      userID,
		DailyPoints: pgInt8(daily),
		Note:        note,
	}); err != nil {
		return fmt.Errorf("pg: 保存账号额度失败: %w", err)
	}
	return nil
}

func (s *Store) ClearQuotaOverride(ctx context.Context, userID string) error {
	if err := s.q.DeleteAccountQuota(ctx, userID); err != nil {
		return fmt.Errorf("pg: 清除账号额度失败: %w", err)
	}
	return nil
}

// pgInt8 把可空的 int64 转成 pgtype.Int8；nil 写成 NULL，与 llm_quota 的可空列
// 一致。零值不是合法的额度，调用方在处理器里已经拒绝。
func pgInt8(value *int64) pgtype.Int8 {
	if value == nil {
		return pgtype.Int8{}
	}
	return pgtype.Int8{Int64: *value, Valid: true}
}

// settlementRetryBatch 是一个账号在一次预留之前最多补退的记录条数：同一个账号同时
// 失败的结算不会很多，处理完这一批还会剩下的由全局补查接手。
const settlementRetryBatch = 4

// settleParams 是一次结算需要的全部参数。Settle 与补退共用同一份，避免两处各写
// 一遍字段清单。
type settleParams struct {
	reservationID string
	userID        string
	day           pgtype.Date
	kind          llmproxy.Kind
	keyID         string
	reserved      int64
	actual        int64
	usage         llmproxy.Usage
	attempt       llmproxy.SettleAttempt
	accounting    llmproxy.Accounting
	tracked       bool
}

// settleDay 返回这次结算的自然日，advisory lock 与日志都用它；Date 由 pgDate 解析
// 或由数据库读出，两种来源都按同一天表示。
func (p settleParams) settleDay() string { return p.day.Time.Format("2006-01-02") }

// Settle 交易内核对预留编号并分别结算积分和供应商采购费。提交确认丢失后的重放由预留编号去重。
func (s *Store) Settle(ctx context.Context, userID, day string, kind llmproxy.Kind, keyID string, reserved, actual int64, usage llmproxy.Usage, attempt llmproxy.SettleAttempt) error {
	a, tracked := llmproxy.AccountingFrom(ctx)
	if !tracked && reserved == 0 && actual == 0 && usage.Total() == 0 && attempt.Attempts == 0 {
		return nil
	}
	date, err := pgDate(day)
	if err != nil {
		return err
	}
	p := settleParams{
		userID: userID, day: date, kind: kind, keyID: keyID, reservationID: a.AttemptID, accounting: a, tracked: tracked,
		reserved: reserved, actual: actual, usage: usage, attempt: attempt,
	}
	if err := s.settleTx(ctx, p, ""); err != nil {
		s.recordSettlementFailure(ctx, p)
		return err
	}
	return nil
}

// settleTx 在一个事务里完成一次结算。deleteID 不为空表示这是补退一条待补偿记录：
// 先删记录再退预留，删不到说明别的进程已经补退过，整个事务回滚，不重复退。
func (s *Store) settleTx(ctx context.Context, p settleParams, deleteID string) error {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return fmt.Errorf("pg: 开始额度结算事务失败: %w", err)
	}
	defer func() { _ = tx.Rollback(ctx) }()
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtext($1))`, quotaLockKey(p.userID)); err != nil {
		return fmt.Errorf("pg: 锁定账号当日额度失败: %w", err)
	}
	q := db.New(tx)
	if p.reservationID != "" && (p.reserved > 0 || p.tracked) {
		removed, err := q.FinishReservation(ctx, db.FinishReservationParams{ID: p.reservationID, UserID: p.userID, Day: p.day, Kind: string(p.kind), ApiKeyID: p.keyID, ReservedMicroYuan: p.reserved})
		if err != nil {
			return fmt.Errorf("pg: 结算预留编号失败: %w", err)
		}
		if removed == 0 {
			return nil
		}
	}
	if deleteID != "" {
		removed, err := q.DeleteSettlementFailure(ctx, deleteID)
		if err != nil {
			return fmt.Errorf("pg: 删除待补偿结算记录失败: %w", err)
		}
		if removed == 0 {
			return nil
		}
	}
	limit, limited, err := s.accountLimit(ctx, q, p.userID)
	if err != nil {
		return err
	}
	providerDelta := p.actual - p.reserved
	if p.tracked {
		if p.actual > p.reserved {
			used, err := usedExcludingAttempt(ctx, q, p.userID, p.day, p.accounting.AttemptID)
			if err != nil {
				return err
			}
			if p.keyID == "" {
				used.App = max(0, used.App-p.reserved)
			} else {
				used.Key = max(0, used.Key-p.reserved)
			}
			ceiling, _, err := s.spendingCeiling(ctx, q, p.userID, p.day, p.keyID, used, limit, limited, p.reserved, p.kind, p.accounting)
			if err != nil {
				return err
			}
			p.actual = min(p.actual, max(p.reserved, ceiling))
		}
		free := int64(0)
		if p.keyID == "" && p.actual > 0 {
			free = p.actual
			if limited {
				settled, err := settledCostSplit(ctx, q, p.userID, p.day, "")
				if err != nil {
					return err
				}
				free = min(free, settled.FreeRemaining(limit))
			}
		}
		providerReserved, err := finishAttempt(ctx, q, p, free)
		if err != nil {
			return err
		}
		providerDelta = max(0, p.accounting.ProviderActual) - providerReserved
	} else if deleteID != "" {
		providerReserved, err := q.FailPendingAttempt(ctx, db.FailPendingAttemptParams{AttemptID: deleteID, UserID: p.userID, ProviderActual: p.accounting.ProviderActual})
		switch {
		case err == nil:
			providerDelta = p.accounting.ProviderActual - providerReserved
		case !errors.Is(err, pgx.ErrNoRows):
			return err
		}
	}
	if err := q.SettleCost(ctx, db.SettleCostParams{
		UserID: p.userID, Day: p.day, Kind: string(p.kind), ApiKeyID: p.keyID,
		Reserved: p.reserved, Actual: p.actual, InputTokens: p.usage.Input, CachedTokens: p.usage.Cached,
		Attempts: p.attempt.Attempts, Failures: p.attempt.Failures,
	}); err != nil {
		return fmt.Errorf("pg: 结算额度失败: %w", err)
	}
	// 上游实际成本可能超过估算，结算仍要如实入账，下一次预留按余额判断。
	var providerUsed int64
	if providerDelta != 0 {
		providerUsed, err = q.AdjustProviderUsage(ctx, db.AdjustProviderUsageParams{Day: p.day, Delta: providerDelta})
		if err != nil {
			return fmt.Errorf("pg: 核对采购费用失败: %w", err)
		}
	}
	// 先在结算事务内扣除本地赠送额度池（未开通即刻收且余额不足时记录免扣）。
	// 若已开通即刻收且仍有差额需由支付宝购买积分承担，则用量与待办在同一个事务里落库：
	// 进程在核销申请之前退出、或者申请那一步读失败时，待办让补查按当天的累计成本
	// 重新申请，跨日也不会漏（ADR-0087）。只算已经结算的成本（ADR-0071）。
	if p.actual > 0 {
		settled, err := settledCostSplit(ctx, q, p.userID, p.day, "")
		if err != nil {
			return err
		}
		if chargeable := chargeableMicroYuan(settled, limit, limited); chargeable > 0 {
			if err := s.consumeGrantedPoints(ctx, q, p.userID, p.day, chargeable, s.nowpay == nil); err != nil {
				return err
			}
			if s.nowpay != nil {
				grantState, err := readGrantLedger(ctx, q, p.userID, p.day)
				if err != nil {
					return err
				}
				nowpayApplied, err := nowpayAppliedForDay(ctx, q, p.userID, p.day)
				if err != nil {
					return err
				}
				if nowpay.Points(chargeable, s.effectivePerPoint()) > grantState.appliedDay()+nowpayApplied {
					if err := q.UpsertPendingCharge(ctx, db.UpsertPendingChargeParams{
						UserID: p.userID, Day: p.day, ChargeableMicroYuan: chargeable,
					}); err != nil {
						return fmt.Errorf("pg: 写入待申请的核销用量失败: %w", err)
					}
				}
			}
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return fmt.Errorf("pg: 提交额度结算失败: %w", err)
	}
	s.warnProviderBudget(p.settleDay(), providerUsed, providerDelta)
	// 结算提交之后才申请核销。未确认的核销保留在流水里，下次请求前补查。
	if s.nowpay != nil {
		s.chargeNowPay(ctx, p.userID, p.settleDay(), p.day)
	}
	return nil
}

// recordSettlementFailure 在结算事务失败之后记一条待补偿记录并马上补退一次：结算
// 超时一类的一次性故障在这一步就能收掉，不必等到下一次请求。记录写不进去时这笔
// 预留会留到当天结束，由每日清掉过去几天的在途预留兜底（ADR-0086）。
//
// 这里用脱离请求的上下文与自己的时限：结算失败常常正是因为请求的截止时间到了，
// 记录不能跟着一起失败。
func (s *Store) recordSettlementFailure(ctx context.Context, p settleParams) {
	if p.reserved <= 0 && !p.tracked {
		return
	}
	ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 5*time.Second)
	defer cancel()
	if p.reservationID != "" {
		// COMMIT 确认丢失时，已删除的编号不会被重新创建，其他在途请求不受影响。
		marked, err := s.q.MarkReservationFailed(ctx, db.MarkReservationFailedParams{ID: p.reservationID, CostMicroYuan: p.actual, ProviderActual: max(0, p.accounting.ProviderActual)})
		if err != nil {
			s.log.Error("mark failed settlement", "error", err)
			return
		}
		if marked == 0 {
			return
		}
	} else if err := s.q.AddSettlementFailure(ctx, db.AddSettlementFailureParams{
		UserID: p.userID, Day: p.day, Kind: string(p.kind), ApiKeyID: p.keyID,
		ReservedMicroYuan: p.reserved, CostMicroYuan: p.actual,
	}); err != nil {
		s.log.Error("record the failed settlement",
			"user_id", p.userID, "day", p.settleDay(), "kind", string(p.kind),
			"reserved_micro_yuan", p.reserved, "cost_micro_yuan", p.actual, "error", err)
		return
	}
	released, err := s.retrySettlements(ctx, p.userID)
	if err != nil {
		s.log.Warn("retry the failed settlement", "user_id", p.userID, "error", err)
		return
	}
	if released > 0 {
		s.log.Warn("released a reservation whose settlement failed",
			"user_id", p.userID, "day", p.settleDay(), "kind", string(p.kind),
			"reserved_micro_yuan", p.reserved, "cost_micro_yuan", p.actual)
	}
}

// retrySettlements 补退一个账号还没有退掉的预留，返回处理掉的条数。它在每次预留
// 之前调用：上一次结算失败留下的预留如果还在，额度判定会先被它挡掉，用户看到的是
// “没用多少却一直 429”（ADR-0086）。
func (s *Store) retrySettlements(ctx context.Context, userID string) (int, error) {
	rows, err := s.q.SettlementFailuresByUser(ctx, db.SettlementFailuresByUserParams{
		UserID: userID, MaxRows: settlementRetryBatch,
	})
	if err != nil {
		return 0, fmt.Errorf("pg: 读取待补偿结算失败: %w", err)
	}
	return s.releaseSettlements(ctx, rows)
}

// SweepSettlementFailures 补退全局创建早于 before 的一批预留，供每十分钟一次的
// 补查兜底：账号不再发请求、或者进程退出之后没有人在请求路径上补退时，由它收尾。
func (s *Store) SweepSettlementFailures(ctx context.Context, before time.Time, maxRows int) (int, error) {
	if maxRows < 1 {
		return 0, nil
	}
	at, err := pgTime(before)
	if err != nil {
		return 0, err
	}
	rows, err := s.q.SettlementFailuresDue(ctx, db.SettlementFailuresDueParams{
		Before: at, MaxRows: int32(maxRows),
	})
	if err != nil {
		return 0, fmt.Errorf("pg: 读取待补偿结算失败: %w", err)
	}
	return s.releaseSettlements(ctx, rows)
}

// releaseSettlements 逐条补退：退预留与删除记录在同一个事务里完成，一条失败就停下，
// 把错误交给调用方记日志，剩下的下一次再处理。
func (s *Store) releaseSettlements(ctx context.Context, rows []db.LlmSettlementFailure) (int, error) {
	done := 0
	for _, row := range rows {
		// 只退预留，不补记已经发生的用量：结算事务是否提交成功在报错时无法判断，
		// 重记一次可能变成重复扣减，少记一次只是这一次的用量没有算进去（ADR-0086）。
		p := settleParams{
			userID: row.UserID, day: row.Day, kind: llmproxy.Kind(row.Kind), keyID: row.ApiKeyID,
			reserved: row.ReservedMicroYuan, accounting: llmproxy.Accounting{ProviderActual: row.ProviderActual},
		}
		if err := s.settleTx(ctx, p, row.ID); err != nil {
			return done, err
		}
		done++
	}
	return done, nil
}

// ClearReservationsBefore 清掉 before 之前那些已经不可能再结算的在途预留，返回清掉
// 的行数。一次请求活不过两天，这些预留既没有结算也没有补退记录（进程在结算之前
// 退出，或者失败记录也写不进去），留着只会让当天之后的账一直挂着一份占用量。
func (s *Store) ClearReservationsBefore(ctx context.Context, before time.Time) (int64, error) {
	date, err := pgDate(before.Format("2006-01-02"))
	if err != nil {
		return 0, err
	}
	cleared, err := s.q.ClearReservationsBefore(ctx, date)
	if err != nil {
		return 0, fmt.Errorf("pg: 清理过期的在途预留失败: %w", err)
	}
	return cleared, nil
}

// InstanceUsed 返回当天已结算与在途的采购费用，单位为微元。读数来自
// llm_instance_usage，与账号是否还在无关。
func (s *Store) InstanceUsed(ctx context.Context, day string) (int64, error) {
	date, err := pgDate(day)
	if err != nil {
		return 0, err
	}
	used, err := s.q.ProviderUsed(ctx, date)
	if err != nil {
		return 0, fmt.Errorf("pg: 读取实例当日用量失败: %w", err)
	}
	return used, nil
}
