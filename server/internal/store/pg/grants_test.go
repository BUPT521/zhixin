package pg

import (
	"context"
	"errors"
	"math"
	"sync"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/nowpay"
)

func TestSplitRemainingPools(t *testing.T) {
	const perPoint = 1000
	cases := []struct {
		name                                 string
		usage, applied, grantAvail, nowAvail int64
		wantGrant, wantNowPay                int64
	}{
		{"两池充足无用量", 0, 0, 3, 5, 3, 5},
		{"零头先占赠送池", 400, 0, 3, 5, 2, 5},
		{"赠送池耗尽后零头占即刻收", 400, 0, 0, 5, 0, 4},
		{"已覆盖的零头不重复扣减", 400, 1, 2, 5, 2, 5},
		{"未覆盖整积分先扣赠送再扣即刻收", 4000, 1, 2, 5, 0, 4},
		{"赠送与即刻收一起耗尽", 3500, 0, 2, 1, 0, 0},
		{"超大余额不溢出", 400, 1, 0, math.MaxInt64, 0, math.MaxInt64},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			g, n := splitRemainingPools(tc.usage, tc.applied, tc.grantAvail, tc.nowAvail, perPoint)
			if g != tc.wantGrant || n != tc.wantNowPay {
				t.Fatalf("got (%d, %d), want (%d, %d)", g, n, tc.wantGrant, tc.wantNowPay)
			}
		})
	}
}

func TestPostgresGrantPointsIdempotencyAndValidation(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "u1@b.cn"); err != nil {
		t.Fatal(err)
	}
	if _, _, err := st.GrantPoints(ctx, "absent", "req-1", 10, "不存在"); !errors.Is(err, auth.ErrNotFound) {
		t.Fatalf("absent user should return ErrNotFound, got %v", err)
	}
	first, created, err := st.GrantPoints(ctx, "u1", "req-1", 100, "内测赠送")
	if err != nil || !created || first.Points != 100 || first.Note != "内测赠送" || first.ID == "" {
		t.Fatalf("first grant: %+v created=%v err=%v", first, created, err)
	}
	replay, created, err := st.GrantPoints(ctx, "u1", "req-1", 100, "内测赠送")
	if err != nil || created || replay.ID != first.ID {
		t.Fatalf("idempotent replay: %+v created=%v err=%v", replay, created, err)
	}
	if _, _, err := st.GrantPoints(ctx, "u1", "req-1", 200, "内测赠送"); !errors.Is(err, llmproxy.ErrGrantConflict) {
		t.Fatalf("different points should conflict, got %v", err)
	}
	if _, _, err := st.GrantPoints(ctx, "u1", "req-1", 100, "别的备注"); !errors.Is(err, llmproxy.ErrGrantConflict) {
		t.Fatalf("different note should conflict, got %v", err)
	}
	if _, _, err := st.GrantPoints(ctx, "u1", "req-2", 50, "第二次赠送"); err != nil {
		t.Fatal(err)
	}
	list, err := st.PointGrants(ctx, "u1", 10)
	if err != nil || len(list) != 2 || list[0].RequestID != "req-2" || list[1].RequestID != "req-1" {
		t.Fatalf("grants newest first: %+v %v", list, err)
	}
	var wg sync.WaitGroup
	var mu sync.Mutex
	createdCount := 0
	for range 4 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			g, ok, err := st.GrantPoints(ctx, "u1", "req-race", 25, "并发")
			if err != nil || g.Points != 25 {
				t.Errorf("concurrent grant: %+v %v", g, err)
				return
			}
			if ok {
				mu.Lock()
				createdCount++
				mu.Unlock()
			}
		}()
	}
	wg.Wait()
	if createdCount != 1 {
		t.Fatalf("expected exactly one created grant under concurrency, got %d", createdCount)
	}
	if err := st.DeleteUser(ctx, "u1"); err != nil {
		t.Fatal(err)
	}
	var remaining int64
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM point_grant`).Scan(&remaining); err != nil || remaining != 0 {
		t.Fatalf("point_grant should cascade on delete, got %d %v", remaining, err)
	}
}

func TestPostgresGrantPointsWithoutNowPayAndNoClawback(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "u1@b.cn"); err != nil {
		t.Fatal(err)
	}
	const day = "2026-12-29"
	st.SetQuotaLimits(100, 0, 1000)

	// 无赠送无即刻收：开放门拒绝。
	var qe *llmproxy.QuotaExceededError
	if _, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "k1", 100); !errors.As(err, &qe) || qe.Reason != llmproxy.QuotaReasonPoints {
		t.Fatalf("expected points rejection, got %v", err)
	}
	if _, _, err := st.GrantPoints(ctx, "u1", "g1", 2, "测试"); err != nil {
		t.Fatal(err)
	}
	// 应用门免费 100 用完后可使用赠送额度；开放门整额使用赠送额度。
	if got, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "", 100); err != nil || got != 100 {
		t.Fatalf("app free: %d %v", got, err)
	}
	if err := st.Settle(ctx, "u1", day, llmproxy.KindChat, "", 100, 100, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
		t.Fatal(err)
	}
	// 开放门先预留 400（不足 1 积分），占 1 个赠送整积分，剩余 1 整积分与 600 余量。
	if got, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "k1", 400); err != nil || got != 400 {
		t.Fatalf("open reserve 400: %d %v", got, err)
	}
	pts, err := st.Points(ctx, "u1", day)
	if err != nil || pts.ChargedKnown || pts.RemainingKnown || pts.GrantTotal != 2 || pts.GrantRemaining != 1 {
		t.Fatalf("points during partial reserve: %+v %v", pts, err)
	}
	if err := st.Settle(ctx, "u1", day, llmproxy.KindChat, "k1", 400, 400, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
		t.Fatal(err)
	}
	// 已经扣除的 1 分仍有 600 余量；加上剩余 1 整积分，共可再预留 1600。
	if got, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "k1", 600); err != nil || got != 600 {
		t.Fatalf("remainder 600: %d %v", got, err)
	}
	if err := st.Settle(ctx, "u1", day, llmproxy.KindChat, "k1", 600, 600, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
		t.Fatal(err)
	}
	// 超额结算到 3000（3 分），只有 2 分赠送额度：1 分免扣。
	if got, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "", 1000); err != nil || got != 1000 {
		t.Fatalf("app paid 1000: %d %v", got, err)
	}
	if err := st.Settle(ctx, "u1", day, llmproxy.KindChat, "", 1000, 2000, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
		t.Fatal(err)
	}
	pts, err = st.Points(ctx, "u1", day)
	if err != nil || pts.GrantTotal != 2 || pts.GrantUsedToday != 2 || pts.GrantWaivedToday != 1 || pts.GrantRemaining != 0 {
		t.Fatalf("points after overrun: %+v %v", pts, err)
	}
	// 之后再增加 5 分，旧超额不追扣。
	if _, _, err := st.GrantPoints(ctx, "u1", "g2", 5, "补发"); err != nil {
		t.Fatal(err)
	}
	pts, err = st.Points(ctx, "u1", day)
	if err != nil || pts.GrantTotal != 7 || pts.GrantRemaining != 5 {
		t.Fatalf("new grant should not be clawed back: %+v %v", pts, err)
	}
	var waived int64
	if err := st.pool.QueryRow(ctx, `SELECT waived_points FROM point_grant_spend WHERE user_id='u1' AND day=$1::date`, day).Scan(&waived); err != nil || waived != 1 {
		t.Fatalf("expected waived_points=1, got %d %v", waived, err)
	}
}

func TestPostgresGrantPointsConsumedBeforeNowPay(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "u1@b.cn"); err != nil {
		t.Fatal(err)
	}
	const day = "2026-12-29"
	recorder := &fakeRecorder{perPoint: 1000}
	enablePaidQuota(t, st)
	st.SetNowPay(recorder)
	st.SetQuotaLimits(100, 0, 1000)

	if _, _, err := st.GrantPoints(ctx, "u1", "g1", 2, "赠送"); err != nil {
		t.Fatal(err)
	}
	// 即使没有即刻收余额副本，赠送额度足够时也直接放行，不触发余额刷新。
	if got, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "k1", 2000); err != nil || got != 2000 {
		t.Fatalf("grant alone should pass without balance copy: %d %v", got, err)
	}
	if len(recorder.refreshed) != 0 {
		t.Fatalf("should not refresh nowpay balance when grant suffices: %+v", recorder.refreshed)
	}
	pts, err := st.Points(ctx, "u1", day)
	if err != nil || !pts.ChargedKnown || pts.RemainingKnown || pts.GrantTotal != 2 || pts.GrantRemaining != 0 {
		t.Fatalf("points without nowpay copy: %+v %v", pts, err)
	}
	if err := st.Settle(ctx, "u1", day, llmproxy.KindChat, "k1", 2000, 2000, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
		t.Fatal(err)
	}
	if len(recorder.charged) != 0 {
		t.Fatalf("grant covered full charge, nowpay should not be charged: %+v", recorder.charged)
	}
	if rows := pendingChargeRows(t, st); rows != 0 {
		t.Fatalf("no pending nowpay charge expected, got %d", rows)
	}

	// 再请求 1 分：赠送耗尽且无副本，触发刷新并返回 syncing。
	var qe *llmproxy.QuotaExceededError
	if _, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "", 100); err != nil {
		t.Fatal(err)
	}
	if err := st.Settle(ctx, "u1", day, llmproxy.KindChat, "", 100, 100, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
		t.Fatal(err)
	}
	if _, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "", 1000); !errors.As(err, &qe) || qe.Reason != llmproxy.QuotaReasonSyncing {
		t.Fatalf("expected syncing when grant exhausted and copy missing, got %v", err)
	}
	if len(recorder.refreshed) != 1 {
		t.Fatalf("expected 1 refresh, got %d", len(recorder.refreshed))
	}

	// 写入即刻收余额 5 分，再加 1 分跨日验证：赠送用 2，再花 1 从即刻收扣。
	if err := st.SaveBalance(ctx, "u1", 5, time.Now()); err != nil {
		t.Fatal(err)
	}
	if got, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "k1", 1000); err != nil || got != 1000 {
		t.Fatalf("nowpay reserve: %d %v", got, err)
	}
	if err := st.Settle(ctx, "u1", day, llmproxy.KindChat, "k1", 1000, 1000, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
		t.Fatal(err)
	}
	// 结算后 ReservePoints 只应申请差额 1 分，而不是总计 3 分。
	charge, ok, err := st.ReservePoints(ctx, nowpay.Charge{ID: "nc_gap", UserID: "u1", Day: day, CostMicroYuan: 3000})
	if err != nil || !ok || charge.Points != 1 {
		t.Fatalf("expected nowpay charge of 1 pt, got %+v ok=%v err=%v", charge, ok, err)
	}
	// SweepPendingCharges 看到 grant(2)+nowpay(1)>=3 后清除待办。
	if _, err := st.SweepPendingCharges(ctx, time.Now().Add(time.Minute), 10); err != nil {
		t.Fatal(err)
	}
	if rows := pendingChargeRows(t, st); rows != 0 {
		t.Fatalf("pending charge should be cleared after combined coverage, got %d", rows)
	}
	reconcile, err := st.DailyChargeReconciliation(ctx, day)
	if err != nil || len(reconcile) != 1 || reconcile[0].GrantApplied != 2 || reconcile[0].Applied != 1 {
		t.Fatalf("reconciliation mismatch: %+v %v", reconcile, err)
	}
	pts, err = st.Points(ctx, "u1", day)
	if err != nil || !pts.RemainingKnown || pts.GrantRemaining != 0 || pts.Remaining != 4 {
		t.Fatalf("combined points view mismatch: %+v %v", pts, err)
	}
}

func TestPostgresGrantPointsCrossDayAndDirectReservePoints(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "u1@b.cn"); err != nil {
		t.Fatal(err)
	}
	recorder := &fakeRecorder{perPoint: 1000}
	enablePaidQuota(t, st)
	st.SetNowPay(recorder)
	st.SetQuotaLimits(100, 0, 1000)
	if _, _, err := st.GrantPoints(ctx, "u1", "g1", 2, "赠送"); err != nil {
		t.Fatal(err)
	}
	if err := st.SaveBalance(ctx, "u1", 5, time.Now()); err != nil {
		t.Fatal(err)
	}
	// 第 1 天在途预留 3 分（先占 2 分赠送 + 1 分即刻收）。
	if got, err := st.Reserve(ctx, "u1", "2026-12-28", llmproxy.KindChat, "k1", 3000); err != nil || got != 3000 {
		t.Fatalf("day1 reserve: %d %v", got, err)
	}
	pts, err := st.Points(ctx, "u1", "2026-12-29")
	if err != nil || pts.GrantRemaining != 0 || pts.Remaining != 4 {
		t.Fatalf("day2 should reflect cross-day hold: %+v %v", pts, err)
	}
	if _, err := st.Reserve(ctx, "u1", "2026-12-29", llmproxy.KindChat, "k1", 4001); !errors.Is(err, llmproxy.ErrQuotaExceeded) {
		t.Fatalf("day2 should cap at 4000, got %v", err)
	}
	// 直接调 ReservePoints 也会优先扣赠送并提交。
	if err := createAccount(ctx, st, auth.User{ID: "u2", PasswordHash: "h"}, "u2@b.cn"); err != nil {
		t.Fatal(err)
	}
	if _, _, err := st.GrantPoints(ctx, "u2", "g1", 2, "赠送"); err != nil {
		t.Fatal(err)
	}
	if _, ok, err := st.ReservePoints(ctx, nowpay.Charge{ID: "nc_u2_a", UserID: "u2", Day: "2026-12-29", CostMicroYuan: 2000}); err != nil || ok {
		t.Fatalf("grant should fully cover direct ReservePoints: ok=%v err=%v", ok, err)
	}
	pts2, err := st.Points(ctx, "u2", "2026-12-29")
	if err != nil || pts2.GrantUsedToday != 2 || pts2.GrantRemaining != 0 {
		t.Fatalf("u2 grant spend should commit: %+v %v", pts2, err)
	}
}

func TestPostgresGrantPointsConcurrentReserve(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "u1@b.cn"); err != nil {
		t.Fatal(err)
	}
	st.SetQuotaLimits(0, 0, 1000)
	if _, _, err := st.GrantPoints(ctx, "u1", "g1", 3, "并发"); err != nil {
		t.Fatal(err)
	}
	const day = "2026-12-29"
	var wg sync.WaitGroup
	var mu sync.Mutex
	okCount := 0
	for range 8 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if _, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "k1", 1000); err == nil {
				mu.Lock()
				okCount++
				mu.Unlock()
				_ = st.Settle(ctx, "u1", day, llmproxy.KindChat, "k1", 1000, 1000, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1})
			}
		}()
	}
	wg.Wait()
	if okCount != 3 {
		t.Fatalf("expected exactly 3 reservations to succeed, got %d", okCount)
	}
	pts, err := st.Points(ctx, "u1", day)
	if err != nil || pts.GrantUsedToday != 3 || pts.GrantRemaining != 0 {
		t.Fatalf("after concurrent spend: %+v %v", pts, err)
	}
}
