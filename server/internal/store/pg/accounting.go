package pg

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/store/db"
)

func (s *Store) SpendingPolicy(ctx context.Context, userID string) (llmproxy.SpendingPolicy, error) {
	p, err := loadSpendingPolicy(ctx, s.q, userID)
	if err != nil || len(p.KeyLimits) == 0 {
		return p, err
	}
	// 撤销和定期清理密钥后，旧限额不能阻止账号更新下一版消费设置。
	keys, err := s.q.ApiKeysByUser(ctx, userID)
	if err != nil {
		return p, err
	}
	active := make(map[string]int64)
	for _, k := range keys {
		if n, ok := p.KeyLimits[k.ID]; ok && !k.RevokedAt.Valid {
			active[k.ID] = n
		}
	}
	p.KeyLimits = active
	return p, nil
}

func loadSpendingPolicy(ctx context.Context, q *db.Queries, userID string) (llmproxy.SpendingPolicy, error) {
	p := llmproxy.SpendingPolicy{Mode: "ask", KeyLimits: map[string]int64{}}
	row, err := q.GetSpendingPolicy(ctx, userID)
	if errors.Is(err, pgx.ErrNoRows) {
		return p, nil
	}
	if err != nil {
		return p, err
	}
	p.Mode, p.DailyPaidLimit, p.BackgroundPaid, p.ForegroundReserve = row.Mode, row.DailyPaidLimit, row.BackgroundPaid, row.ForegroundReserve
	return p, json.Unmarshal(row.KeyLimits, &p.KeyLimits)
}

// SaveSpendingPolicy replaces the entire policy atomically. The same account
// lock serializes policy updates, concurrent reservations and settlement.
func (s *Store) SaveSpendingPolicy(ctx context.Context, userID string, p llmproxy.SpendingPolicy) error {
	invalid := func(n int64) bool { return n < 0 || n > config.MaxDailyFreePoints }
	if (p.Mode != "auto" && p.Mode != "never" && p.Mode != "ask") || invalid(p.DailyPaidLimit) || invalid(p.ForegroundReserve) {
		return llmproxy.ErrInvalidPolicy
	}
	keys := make([]string, 0, len(p.KeyLimits))
	for id, n := range p.KeyLimits {
		if id == "" || invalid(n) {
			return llmproxy.ErrInvalidPolicy
		}
		keys = append(keys, id)
	}
	if p.KeyLimits == nil {
		p.KeyLimits = map[string]int64{}
	}
	raw, err := json.Marshal(p.KeyLimits)
	if err != nil {
		return err
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	if _, err = tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtext($1))`, quotaLockKey(userID)); err != nil {
		return err
	}
	q := db.New(tx)
	if len(keys) > 0 {
		n, err := q.LimitedKeyCount(ctx, db.LimitedKeyCountParams{UserID: userID, KeyIds: keys})
		if err != nil {
			return err
		}
		if n != int64(len(keys)) {
			return llmproxy.ErrInvalidPolicy
		}
	}
	if err = q.SaveSpendingPolicy(ctx, db.SaveSpendingPolicyParams{UserID: userID, Mode: p.Mode,
		DailyPaidLimit: p.DailyPaidLimit, ForegroundReserve: p.ForegroundReserve, BackgroundPaid: p.BackgroundPaid, KeyLimits: raw}); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

func (s *Store) AccountUsage(ctx context.Context, userID, day string) (llmproxy.AccountUsage, error) {
	return s.AccountUsageForTask(ctx, userID, day, "")
}

func (s *Store) AccountUsageForTask(ctx context.Context, userID, day, taskID string) (llmproxy.AccountUsage, error) {
	out := llmproxy.AccountUsage{Tasks: []llmproxy.TaskReceipt{}}
	date, err := pgDate(day)
	if err != nil {
		return out, err
	}
	tx, err := s.pool.BeginTx(ctx, pgx.TxOptions{IsoLevel: pgx.RepeatableRead, AccessMode: pgx.ReadOnly})
	if err != nil {
		return out, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := db.New(tx)
	limit, limited, err := s.accountLimit(ctx, q, userID)
	if err != nil {
		return out, err
	}
	used, err := usedCost(ctx, q, userID, date)
	if err != nil {
		return out, err
	}
	settled, err := settledCostSplit(ctx, q, userID, date, "")
	if err != nil {
		return out, err
	}
	points := func(n int64) float64 { return float64(n) / float64(max(1, s.microYuanPerPoint)) }
	out.FreeUnlimited = !limited
	out.FreeRemaining = points(llmproxy.FreeRemaining(limit, used.App))
	out.ReservedPoints = points(used.Total() - settled.Total())
	out.PaidUsedPoints = points(settled.Chargeable(limit, limited))
	rows, err := q.RecentTaskReceipts(ctx, db.RecentTaskReceiptsParams{UserID: userID, Day: date, TaskFilter: taskID})
	if err != nil {
		return out, err
	}
	for _, r := range rows {
		receipt := llmproxy.TaskReceipt{TaskID: r.TaskID, IsKey: r.IsKey, Purpose: r.Purpose, Outcome: r.Outcome,
			Points: points(r.BilledUnits), FreePoints: points(r.FreeUnits), PaidPoints: points(r.BilledUnits - r.FreeUnits), CreatedAt: r.CreatedAt.Time}
		end := time.Now()
		if r.SettledAt.Valid {
			end = r.SettledAt.Time
			receipt.SettledAt = &end
		}
		receipt.DurationMS = max(0, end.Sub(receipt.CreatedAt).Milliseconds())
		out.Tasks = append(out.Tasks, receipt)
	}
	return out, nil
}

// spendingCeiling measures how much of the requested task the user authorized.
// The caller has already removed the current reservation from used when settling.
// A protected foreground balance pauses background work until it can resume
// without crossing the free-first boundary.
func (s *Store) spendingCeiling(ctx context.Context, q *db.Queries, userID string, day pgtype.Date, keyID string,
	used llmproxy.SplitCost, limit int64, limited bool, ownReserve int64, kind llmproxy.Kind, a llmproxy.Accounting) (int64, llmproxy.QuotaReason, error) {
	p, err := loadSpendingPolicy(ctx, q, userID)
	if err != nil {
		return 0, "", err
	}
	units := func(n int64) int64 {
		return llmproxy.PointsToMicroYuan(min(n, config.MaxDailyFreePoints), s.microYuanPerPoint)
	}
	ceiling := int64(math.MaxInt64)
	reason := llmproxy.QuotaReasonPolicy
	if a.MaxPoints > 0 {
		previous, err := q.OtherTaskUnits(ctx, db.OtherTaskUnitsParams{UserID: userID, ApiKeyID: keyID, TaskID: a.TaskID, AttemptID: a.AttemptID})
		if err != nil {
			return 0, "", err
		}
		ceiling = max(0, units(a.MaxPoints)-previous)
	}
	free := int64(0)
	if keyID == "" {
		if !limited {
			return ceiling, reason, nil
		}
		free = llmproxy.FreeRemaining(limit, used.App)
		if a.Background && free > 0 && p.ForegroundReserve > 0 {
			return min(ceiling, max(0, free-units(p.ForegroundReserve))), reason, nil
		}
		if p.Mode == "never" || (a.Background && !p.BackgroundPaid) {
			return min(ceiling, free), reason, nil
		}
		if p.Mode == "ask" && kind == llmproxy.KindChat && !a.Background && a.AllowPaid && a.MaxPoints > 0 {
			reason = llmproxy.QuotaReasonConsent
		}
		if p.Mode == "ask" && !a.AllowPaid && !a.Background && free < ceiling {
			ceiling = free
			reason = llmproxy.QuotaReasonConsent
		}
	} else if cap := p.KeyLimits[keyID]; cap > 0 {
		occupied, err := q.ApiKeyUsageUnits(ctx, db.ApiKeyUsageUnitsParams{UserID: userID, Day: day, ApiKeyID: keyID})
		if err != nil {
			return 0, "", err
		}
		ceiling = min(ceiling, max(0, units(cap)-max(0, occupied-ownReserve)))
	}
	if p.DailyPaidLimit > 0 {
		left := max(0, units(p.DailyPaidLimit)-used.Chargeable(limit, limited))
		if free+left <= ceiling {
			ceiling = free + left
			reason = llmproxy.QuotaReasonPolicy
		}
	}
	return ceiling, reason, nil
}

func reserveAttempt(ctx context.Context, q *db.Queries, userID, keyID string, date pgtype.Date, kind llmproxy.Kind, want, reservedFree int64, a llmproxy.Accounting) error {
	if a.AttemptID == "" || a.ProviderReserved < 0 {
		return llmproxy.ErrTaskConflict
	}
	if a.TaskID == "" {
		a.TaskID = a.AttemptID
	}
	if a.Purpose == "" {
		a.Purpose = string(kind)
	}
	conflict, err := q.HasAttemptConflict(ctx, db.HasAttemptConflictParams{UserID: userID, ApiKeyID: keyID, TaskID: a.TaskID, StepID: a.StepID,
		RequestHash: a.RequestHash, Kind: string(kind)})
	if err != nil {
		return err
	}
	if conflict {
		return llmproxy.ErrTaskConflict
	}
	return q.StartAttempt(ctx, db.StartAttemptParams{IsBackup: a.IsBackup, RouteWeight: int32(a.RouteWeight), AttemptID: a.AttemptID, UserID: text(userID), ApiKeyID: keyID, Day: date,
		TaskID: a.TaskID, StepID: a.StepID, RequestHash: a.RequestHash, Kind: string(kind), Purpose: a.Purpose,
		Model: a.Model, ProviderID: a.ProviderID, Route: a.Route, Priority: int32(a.Priority), AttemptNo: int32(a.AttemptNo),
		Background: a.Background, PriceVersion: a.PriceVersion, ProcurementVersion: a.ProcurementVersion, Reason: a.Reason,
		ReservedUnits: want, ReservedFree: reservedFree, ProviderReserved: a.ProviderReserved})
}

func finishAttempt(ctx context.Context, q *db.Queries, p settleParams, free int64) (int64, error) {
	a := p.accounting
	if a.Outcome == "" {
		a.Outcome = "failed"
	}
	if a.CostStatus == "" {
		a.CostStatus = "unknown"
	}
	reserved, err := q.FinishAttempt(ctx, db.FinishAttemptParams{FailureScope: a.FailureScope, FailureReason: a.FailureReason, Outcome: a.Outcome, CostStatus: a.CostStatus, Reason: a.Reason,
		BilledUnits: p.actual, FreeUnits: free, ProviderActual: max(0, a.ProviderActual), CacheSavedMicroYuan: max(0, a.CacheSavedMicroYuan),
		InputTokens: p.usage.Input, CachedTokens: p.usage.Cached, OutputTokens: p.usage.Output, CachedReported: p.usage.CachedReported || a.CachedReported,
		LatencyMs: a.LatencyMS, FirstTokenMs: a.FirstTokenMS, AttemptID: a.AttemptID, UserID: p.userID, ApiKeyID: p.keyID, Day: p.day, Kind: string(p.kind), ReservedUnits: p.reserved})
	if err != nil {
		return 0, fmt.Errorf("pg: 结算供应商尝试失败: %w", err)
	}
	if needed := min(p.actual, reserved.ReservedFree) - free; needed > 0 {
		if err := q.RestoreReservedFree(ctx, db.RestoreReservedFreeParams{UserID: p.userID, Day: p.day, Needed: needed, AttemptID: a.AttemptID}); err != nil {
			return 0, err
		}
	}
	return reserved.ProviderReserved, nil
}
