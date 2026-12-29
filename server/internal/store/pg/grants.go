package pg

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"math"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/nowpay"
	"github.com/BUPT521/zhixin/server/internal/store/db"
)

// grantLedger 保存账号的本地赠送额度池汇总：累计发放、跨日已消费、当天已消费与当天免扣。
type grantLedger struct {
	total     int64
	spentAll  int64
	spentDay  int64
	waivedDay int64
}

func (g grantLedger) appliedDay() int64 { return g.spentDay + g.waivedDay }
func (g grantLedger) available() int64  { return max(0, g.total-g.spentAll) }

func (s *Store) effectivePerPoint() int64 {
	if s.nowpay != nil && s.nowpay.MicroYuanPerPoint() > 0 {
		return s.nowpay.MicroYuanPerPoint()
	}
	if s.microYuanPerPoint > 0 {
		return s.microYuanPerPoint
	}
	return config.PointUnits
}

func addClamped(a, b int64) int64 {
	if a <= 0 {
		return max(0, b)
	}
	if b <= 0 {
		return a
	}
	if a > math.MaxInt64-b {
		return math.MaxInt64
	}
	return a + b
}

func readGrantLedger(ctx context.Context, q *db.Queries, userID string, date pgtype.Date) (grantLedger, error) {
	row, err := q.PointGrantSummary(ctx, db.PointGrantSummaryParams{UserID: userID, Day: date})
	if err != nil {
		return grantLedger{}, fmt.Errorf("pg: 读取赠送额度汇总失败: %w", err)
	}
	return grantLedger{
		total:     row.TotalGranted,
		spentAll:  row.TotalSpent,
		spentDay:  row.SpentDay,
		waivedDay: row.WaivedDay,
	}, nil
}

func nowpayAppliedForDay(ctx context.Context, q *db.Queries, userID string, date pgtype.Date) (int64, error) {
	totals, err := q.DailyChargeTotals(ctx, db.DailyChargeTotalsParams{UserID: text(userID), Day: date})
	if err != nil {
		return 0, fmt.Errorf("pg: 读取当日即刻收已申请积分失败: %w", err)
	}
	return totals.Applied, nil
}

// GrantPoints 为账号向本地赠送额度池追加正整数积分，按 (user_id, request_id) 幂等。
// 同号记录参数一致时返回原记录与 created=false；参数不一致时返回 llmproxy.ErrGrantConflict；
// 账号不存在时返回 auth.ErrNotFound。
func (s *Store) GrantPoints(ctx context.Context, userID, requestID string, points int64, note string) (llmproxy.PointGrant, bool, error) {
	if userID == "" || requestID == "" || points < 1 || points > config.MaxDailyFreePoints {
		return llmproxy.PointGrant{}, false, errors.New("pg: 无效的额度发放参数")
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return llmproxy.PointGrant{}, false, fmt.Errorf("pg: 开始额度发放事务失败: %w", err)
	}
	defer func() { _ = tx.Rollback(ctx) }()
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtext($1))`, quotaLockKey(userID)); err != nil {
		return llmproxy.PointGrant{}, false, fmt.Errorf("pg: 锁定账号额度发放失败: %w", err)
	}
	q := db.New(tx)
	existing, err := q.PointGrantByRequestID(ctx, db.PointGrantByRequestIDParams{
		UserID: userID, RequestID: requestID,
	})
	switch {
	case err == nil:
		if existing.Points != points || existing.Note != note {
			return llmproxy.PointGrant{}, false, llmproxy.ErrGrantConflict
		}
		return llmproxy.PointGrant{
			ID: existing.ID, RequestID: existing.RequestID,
			Points: existing.Points, Note: existing.Note, CreatedAt: existing.CreatedAt.Time,
		}, false, nil
	case !errors.Is(err, pgx.ErrNoRows):
		return llmproxy.PointGrant{}, false, fmt.Errorf("pg: 查询额度发放幂等记录失败: %w", err)
	}
	summary, err := q.PointGrantSummary(ctx, db.PointGrantSummaryParams{
		UserID: userID, Day: pgtype.Date{Time: time.Date(2000, 1, 1, 0, 0, 0, 0, time.UTC), Valid: true},
	})
	if err != nil {
		return llmproxy.PointGrant{}, false, fmt.Errorf("pg: 读取赠送额度总量失败: %w", err)
	}
	maxTotal := math.MaxInt64 / max(1, s.effectivePerPoint())
	if summary.TotalGranted > maxTotal-points {
		return llmproxy.PointGrant{}, false, llmproxy.ErrGrantLimitExceeded
	}
	id := newGrantID()
	if err := q.InsertPointGrant(ctx, db.InsertPointGrantParams{
		ID: id, UserID: userID, RequestID: requestID, Points: points, Note: note,
	}); err != nil {
		var pgErr *pgconn.PgError
		if errors.As(err, &pgErr) && pgErr.Code == "23503" {
			return llmproxy.PointGrant{}, false, auth.ErrNotFound
		}
		return llmproxy.PointGrant{}, false, fmt.Errorf("pg: 写入额度发放记录失败: %w", err)
	}
	row, err := q.PointGrantByRequestID(ctx, db.PointGrantByRequestIDParams{
		UserID: userID, RequestID: requestID,
	})
	if err != nil {
		return llmproxy.PointGrant{}, false, fmt.Errorf("pg: 读取新建额度发放记录失败: %w", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return llmproxy.PointGrant{}, false, fmt.Errorf("pg: 提交额度发放事务失败: %w", err)
	}
	return llmproxy.PointGrant{
		ID: row.ID, RequestID: row.RequestID,
		Points: row.Points, Note: row.Note, CreatedAt: row.CreatedAt.Time,
	}, true, nil
}

// PointGrants 返回账号最近的手动发放流水，新到旧。
func (s *Store) PointGrants(ctx context.Context, userID string, limit int) ([]llmproxy.PointGrant, error) {
	if limit < 1 {
		return nil, nil
	}
	rows, err := s.q.RecentPointGrantsByUser(ctx, db.RecentPointGrantsByUserParams{
		UserID: userID, MaxRows: int32(limit),
	})
	if err != nil {
		return nil, fmt.Errorf("pg: 读取额度发放流水失败: %w", err)
	}
	out := make([]llmproxy.PointGrant, 0, len(rows))
	for _, row := range rows {
		out = append(out, llmproxy.PointGrant{
			ID: row.ID, RequestID: row.RequestID,
			Points: row.Points, Note: row.Note, CreatedAt: row.CreatedAt.Time,
		})
	}
	return out, nil
}

// consumeGrantedPoints 在结算事务内优先消耗本地赠送额度池；未开通即刻收且余额不足时，
// 超额部分记为 waived_points，避免之后新增额度被旧超额抵扣（ADR-0104）。
func (s *Store) consumeGrantedPoints(ctx context.Context, q *db.Queries, userID string, date pgtype.Date, chargeable int64, waiveShortfall bool) error {
	required := nowpay.Points(chargeable, s.effectivePerPoint())
	if required <= 0 {
		return nil
	}
	grantState, err := readGrantLedger(ctx, q, userID, date)
	if err != nil {
		return err
	}
	nowpayApplied := int64(0)
	if s.nowpay != nil {
		nowpayApplied, err = nowpayAppliedForDay(ctx, q, userID, date)
		if err != nil {
			return err
		}
	}
	owed := max(0, required-(grantState.appliedDay()+nowpayApplied))
	if owed <= 0 {
		return nil
	}
	spend := min(owed, grantState.available())
	waived := int64(0)
	if waiveShortfall {
		waived = owed - spend
	}
	if spend == 0 && waived == 0 {
		return nil
	}
	if err := q.AddPointGrantSpend(ctx, db.AddPointGrantSpendParams{
		UserID: userID, Day: date, Points: spend, WaivedPoints: waived,
	}); err != nil {
		return fmt.Errorf("pg: 记录赠送积分扣减失败: %w", err)
	}
	return nil
}

// splitRemainingPools 将当天已结算及在途用量从两池（先赠送、后即刻收）扣除后，
// 返回各自尚未占用的整积分。两个返回值之和等于 pointBudgetFor 对合并可用量的 Points。
func splitRemainingPools(paidUsage, totalAppliedDay, grantAvail, nowpayAvail, perPoint int64) (grantRemain, nowpayRemain int64) {
	if perPoint <= 0 {
		return max(0, grantAvail), max(0, nowpayAvail)
	}
	grantAvail = max(0, grantAvail)
	nowpayAvail = max(0, nowpayAvail)
	wholeUsed, partialUsed := paidUsage/perPoint, paidUsage%perPoint
	prepaid := max(0, totalAppliedDay-wholeUsed)
	uncoveredWhole := max(0, wholeUsed-totalAppliedDay)
	gTake := min(uncoveredWhole, grantAvail)
	grantAvail -= gTake
	nTake := min(uncoveredWhole-gTake, nowpayAvail)
	nowpayAvail -= nTake
	if gTake+nTake < uncoveredWhole {
		return 0, 0
	}
	if partialUsed > 0 {
		switch {
		case prepaid > 0:
		case grantAvail > 0:
			grantAvail--
		case nowpayAvail > 0:
			nowpayAvail--
		default:
			return 0, 0
		}
	}
	return grantAvail, nowpayAvail
}

func newGrantID() string {
	var raw [16]byte
	_, _ = rand.Read(raw[:])
	return "pg_" + hex.EncodeToString(raw[:])
}
