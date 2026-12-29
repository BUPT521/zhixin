package pg

import (
	"context"
	"fmt"
	"math"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/nowpay"
	"github.com/BUPT521/zhixin/server/internal/store/db"
)

// pointLedger 是积分换算需要的原始量：当天已经申请与已经确认的积分、余额副本的
// 原始余额，以及副本还没有反映的核销。换算统一由 pointBudgetFor 完成，展示、放行
// 与扣减不再各自从这些原始量出发（ADR-0073）。
type pointLedger struct {
	applied            int64
	charged            int64
	balance            int64 // 余额副本的原始值
	unsettled          int64 // 所有记账日还没有结论的核销
	succeededAfterSync int64 // 快照之后才确认成功的核销
	balanceKnown       bool
	syncedAt           time.Time
}

// unreflected 返回余额副本还没有反映的扣减：还没有结论的核销，加上快照之后才
// 确认成功的核销。failed 不在两者的统计范围内。
func (l pointLedger) unreflected() int64 {
	return l.unsettled + l.succeededAfterSync
}

// available 返回副本里尚未被未反映核销占用的积分。它是积分换算唯一的可用余额
// 入口，展示、放行与扣减都从这里取（ADR-0073）。
func (l pointLedger) available() int64 {
	return max(0, l.balance-l.unreflected())
}

func (s *Store) readPointLedger(ctx context.Context, q *db.Queries, userID string, date pgtype.Date) (pointLedger, error) {
	if !s.balanceReady.Load() {
		totals, err := q.DailyChargeTotals(ctx, db.DailyChargeTotalsParams{UserID: text(userID), Day: date})
		if err != nil {
			return pointLedger{}, fmt.Errorf("pg: 读取当日积分核销汇总失败: %w", err)
		}
		return pointLedger{applied: totals.Applied, charged: totals.Charged}, nil
	}
	row, err := q.PointLedgerWithBalance(ctx, db.PointLedgerWithBalanceParams{UserID: userID, Day: date})
	if err != nil {
		return pointLedger{}, fmt.Errorf("pg: 读取积分余额与核销汇总失败: %w", err)
	}
	return pointLedger{
		applied: row.Applied, charged: row.Charged,
		balance:   row.BalancePoints,
		unsettled: row.Unsettled, succeededAfterSync: row.SucceededAfterSync,
		balanceKnown: row.SyncedAt.Valid,
		syncedAt:     row.SyncedAt.Time,
	}, nil
}

// Points 为账号页和管理后台读取积分。本地赠送池与即刻收余额副本分开汇总，
// 已结算用量及在途预留统一按同一份数据库快照计算；未开通即刻收但存在赠送记录时
// 仍返回赠送池信息。
func (s *Store) Points(ctx context.Context, userID, day string) (llmproxy.PointsView, error) {
	date, err := pgDate(day)
	if err != nil {
		return llmproxy.PointsView{}, err
	}
	tx, err := s.pool.BeginTx(ctx, pgx.TxOptions{IsoLevel: pgx.RepeatableRead, AccessMode: pgx.ReadOnly})
	if err != nil {
		return llmproxy.PointsView{}, fmt.Errorf("pg: 开始积分统计查询失败: %w", err)
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := db.New(tx)
	grantState, err := readGrantLedger(ctx, q, userID, date)
	if err != nil {
		return llmproxy.PointsView{}, err
	}
	points := llmproxy.PointsView{
		GrantTotal:       grantState.total,
		GrantUsedToday:   grantState.spentDay,
		GrantWaivedToday: grantState.waivedDay,
	}
	var ledger pointLedger
	if s.nowpay != nil {
		ledger, err = s.readPointLedger(ctx, q, userID, date)
		if err != nil {
			return llmproxy.PointsView{}, err
		}
		points.Charged = ledger.charged
		points.ChargedKnown = true
		if ledger.balanceKnown {
			points.RemainingKnown = true
			points.SyncedAt = ledger.syncedAt
		}
	}
	if !points.RemainingKnown && grantState.total == 0 {
		return points, nil
	}
	limit, limited, err := s.accountLimit(ctx, q, userID)
	if err != nil {
		return llmproxy.PointsView{}, err
	}
	// 可用积分要扣掉两扇门的用量：应用门只算超出免费额度的部分，开放门整额
	// （ADR-0156 决定 4）。
	used, err := usedCost(ctx, q, userID, date)
	if err != nil {
		return llmproxy.PointsView{}, err
	}
	paidUsage := chargeableMicroYuan(used, limit, limited)
	nowpayAvail := int64(0)
	if points.RemainingKnown {
		nowpayAvail = ledger.available()
	}
	grantAvail, nowpayAvail, err := s.availablePoolsAcrossDays(ctx, q, userID, date, limit, grantState.available(), nowpayAvail)
	if err != nil {
		return llmproxy.PointsView{}, err
	}
	totalApplied := grantState.appliedDay() + ledger.applied
	grantRemain, nowpayRemain := splitRemainingPools(paidUsage, totalApplied, grantAvail, nowpayAvail, s.effectivePerPoint())
	points.GrantRemaining = grantRemain
	if points.RemainingKnown {
		points.Remaining = nowpayRemain
	}
	return points, nil
}

// paidMicroYuan 返回免费额度之外还能预留的积分子单位（本地赠送池 + 即刻收余额副本）、
// 是否还有积分可用，以及是否已安排一次余额刷新。paidUsage 是当天两扇门按购买积分口径
// 累计的积分子单位；paidDue 是本次请求需由付费池承担的部分。赠送池足够覆盖本次请求时
// 不触发即刻收余额刷新。
func (s *Store) paidMicroYuan(ctx context.Context, q *db.Queries, userID string, date pgtype.Date, paidUsage, paidDue, freeLimit int64) (microYuan int64, hasPoints, syncing bool, err error) {
	grantState, err := readGrantLedger(ctx, q, userID, date)
	if err != nil {
		return 0, false, false, err
	}
	var ledger pointLedger
	nowpayEnabled := s.nowpay != nil && s.balanceReady.Load()
	if nowpayEnabled {
		ledger, err = s.readPointLedger(ctx, q, userID, date)
		if err != nil {
			return 0, false, false, err
		}
	}
	nowpayAvail := int64(0)
	if nowpayEnabled && ledger.balanceKnown {
		nowpayAvail = ledger.available()
	}
	grantAvail, nowpayAvail, err := s.availablePoolsAcrossDays(ctx, q, userID, date, freeLimit, grantState.available(), nowpayAvail)
	if err != nil {
		return 0, false, false, err
	}
	perPoint := s.effectivePerPoint()
	totalApplied := grantState.appliedDay() + ledger.applied
	grantBudget := pointBudgetFor(paidUsage, totalApplied, grantAvail, perPoint)
	if nowpayEnabled && (!ledger.balanceKnown || time.Since(ledger.syncedAt) > nowpay.BalanceRefreshAfter) {
		needNowPay := paidDue > grantBudget.MicroYuan || (paidDue == 0 && grantAvail == 0 && grantBudget.MicroYuan == 0)
		if needNowPay {
			syncing = s.nowpay.RefreshBalance(ctx, userID)
		}
	}
	totalAvail := addClamped(grantAvail, nowpayAvail)
	budget := pointBudgetFor(paidUsage, totalApplied, totalAvail, perPoint)
	return budget.MicroYuan, totalAvail > 0 || budget.MicroYuan > 0, syncing, nil
}

func (s *Store) availablePoolsAcrossDays(ctx context.Context, q *db.Queries, userID string, date pgtype.Date, freeLimit, grantAvail, nowpayAvail int64) (int64, int64, error) {
	grantAvail = max(0, grantAvail)
	nowpayAvail = max(0, nowpayAvail)
	if grantAvail == 0 && nowpayAvail == 0 {
		return 0, 0, nil
	}
	days, err := q.HeldPointsOtherDays(ctx, db.HeldPointsOtherDaysParams{UserID: text(userID), CurrentDay: date})
	if err != nil {
		return 0, 0, fmt.Errorf("pg: 读取跨日占用积分失败: %w", err)
	}
	perPoint := max(1, s.effectivePerPoint())
	for _, day := range days {
		totalAvail := addClamped(grantAvail, nowpayAvail)
		if totalAvail == 0 {
			return 0, 0, nil
		}
		used := llmproxy.SplitCost{App: day.AppMicroYuan, Key: day.KeyMicroYuan, AppFree: day.AppFree, AppPaid: day.AppPaid}
		due := used.Chargeable(freeLimit, freeLimit > 0)
		needed := pointBudgetFor(due, day.Applied, totalAvail, perPoint).Due
		gTake := min(needed, grantAvail)
		grantAvail -= gTake
		nTake := min(needed-gTake, nowpayAvail)
		nowpayAvail -= nTake
	}
	return grantAvail, nowpayAvail, nil
}

// pointBudget 是一次积分换算的三个结果：展示用的尚未占用整积分、放行用的剩余
// 积分子单位、扣减用的本次应申请积分。
type pointBudget struct {
	Points    int64
	MicroYuan int64
	Due       int64
}

// pointBudgetFor 是积分口径唯一的换算函数。paidUsage 是当天已经结算、超出免费
// 额度的积分子单位；applied 是当天已经申请的积分；available 是余额副本减去未反映
// 核销之后的可用积分，负值表示副本未知；perPoint 是一个积分覆盖的积分子单位。
//
// 展示与放行先按已结算用量占用的整积分与不足一分的余量收口，剩下的才是尚未占用
// 的整积分与还能预留的积分子单位；扣减只看当天还没有申请的差额，再按可用积分截断。
// 两者从同一份原始量与同一段换算里来，不再各自维护一套修正（ADR-0073）。
func pointBudgetFor(paidUsage, applied, available, perPoint int64) pointBudget {
	if perPoint <= 0 {
		return pointBudget{Points: max(0, available)}
	}
	required := paidUsage / perPoint
	if paidUsage%perPoint != 0 {
		required++
	}
	due := max(0, required-applied)
	if available >= 0 {
		due = min(due, available)
	}
	if available < 0 {
		return pointBudget{Due: due}
	}
	wholeUsed, partialUsed := paidUsage/perPoint, paidUsage%perPoint
	prepaid := max(0, applied-wholeUsed)
	wallet := available - max(0, wholeUsed-applied)
	if wallet < 0 {
		return pointBudget{Due: due}
	}
	var remainder int64
	if partialUsed > 0 {
		switch {
		case prepaid > 0:
			prepaid--
		case wallet > 0:
			wallet--
		default:
			return pointBudget{Due: due}
		}
		remainder = perPoint - partialUsed
	}
	maxWhole := (math.MaxInt64 - remainder) / perPoint
	if wallet > maxWhole || prepaid > maxWhole-wallet {
		return pointBudget{Points: wallet, MicroYuan: math.MaxInt64, Due: due}
	}
	return pointBudget{Points: wallet, MicroYuan: (wallet+prepaid)*perPoint + remainder, Due: due}
}
