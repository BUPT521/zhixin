package pg

import (
	"context"
	"errors"
	"os"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/nowpay"
	"github.com/BUPT521/zhixin/server/internal/store/db"
)

// TestPostgresQuotaSettleFailureIsCompensated 核对结算失败之后预留不会一直占着当天
// 的额度：失败当场记一条待补偿记录并补退，补退没赶上的记录也会在下一次预留之前
// 退掉，用户不会因为上一次结算失败而继续收到 429（ADR-0086）。
func TestPostgresQuotaSettleFailureIsCompensated(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "settle@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	st.SetQuotaLimits(1000, 0, 1)
	const day = "2026-11-18"

	if got, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "", 600); err != nil || got != 600 {
		t.Fatalf("第一次预留应为 600，得到 %d %v", got, err)
	}
	// 取消的上下文让结算在事务开始之前就失败，与请求超时属于同一种失败。
	canceled, cancel := context.WithCancel(ctx)
	cancel()
	if err := st.Settle(canceled, "u1", day, llmproxy.KindChat, "", 600, 120, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err == nil {
		t.Fatal("取消的上下文应让结算失败")
	}
	// 失败当场补退：预留回到 0，用量不记，待补偿记录也处理掉了。
	if reserved := reservedMicroYuan(t, st, "u1", day); reserved != 0 {
		t.Fatalf("结算失败之后预留应退回，得到 %d", reserved)
	}
	if used, err := st.Used(ctx, "u1", day, llmproxy.KindChat); err != nil || used != 0 {
		t.Fatalf("失败的结算不记用量，得到 %d %v", used, err)
	}
	if rows := settlementFailureRows(t, st); rows != 0 {
		t.Fatalf("补退之后不应留下待补偿记录，得到 %d 条", rows)
	}

	// 模拟上一次进程留下的记录：预留还在，补退那一步没有走到。额度只剩 400，
	// 不在预留之前补退的话 900 会被拒。
	if got, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "", 600); err != nil || got != 600 {
		t.Fatalf("第二次预留应为 600，得到 %d %v", got, err)
	}
	if _, err := st.pool.Exec(ctx, `INSERT INTO llm_settlement_failure (user_id, day, kind, reserved_micro_yuan, cost_micro_yuan)
		VALUES ('u1', $1::date, 'chat', 600, 90)`, day); err != nil {
		t.Fatalf("记待补偿: %v", err)
	}
	if got, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "", 900); err != nil || got != 900 {
		t.Fatalf("补退遗留下来的预留之后应能预留 900，得到 %d %v", got, err)
	}
	if rows := settlementFailureRows(t, st); rows != 0 {
		t.Fatalf("补退之后记录应删除，得到 %d 条", rows)
	}
}

// TestPostgresSettlementFailureSweepAndStaleReservations 核对全局补查与过期清理：
// 超过宽限期的待补偿记录会被补退并删除，两天之前的在途预留会被清掉，当天的不动
// （ADR-0086）。
func TestPostgresSettlementFailureSweepAndStaleReservations(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "sweep@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	st.SetQuotaLimits(1000, 0, 1)
	const day = "2026-11-18"
	const staleDay = "2026-11-10"

	if got, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "", 300); err != nil || got != 300 {
		t.Fatalf("当天预留应为 300，得到 %d %v", got, err)
	}
	if got, err := st.Reserve(ctx, "u1", staleDay, llmproxy.KindChat, "", 200); err != nil || got != 200 {
		t.Fatalf("过期那天的预留应为 200，得到 %d %v", got, err)
	}

	// 两天之前的预留清掉，当天的保留。
	cleared, err := st.ClearReservationsBefore(ctx, time.Date(2026, 11, 12, 0, 0, 0, 0, time.UTC))
	if err != nil || cleared != 1 {
		t.Fatalf("应清掉一行过期预留，得到 %d %v", cleared, err)
	}
	if reserved := reservedMicroYuan(t, st, "u1", staleDay); reserved != 0 {
		t.Fatalf("过期那天的预留应清掉，得到 %d", reserved)
	}
	if reserved := reservedMicroYuan(t, st, "u1", day); reserved != 300 {
		t.Fatalf("当天的预留在清理时不应受影响，得到 %d", reserved)
	}

	// 两条待补偿记录：一条已经过了宽限期，一条是刚刚写下的。
	if _, err := st.pool.Exec(ctx, `INSERT INTO llm_settlement_failure
		(user_id, day, kind, reserved_micro_yuan, cost_micro_yuan, created_at)
		VALUES ('u1', $1::date, 'chat', 300, 50, now() - interval '10 minutes'),
		       ('u1', $1::date, 'chat', 1, 0, now())`, day); err != nil {
		t.Fatalf("记待补偿: %v", err)
	}
	count, err := st.SweepSettlementFailures(ctx, time.Now().Add(-time.Minute), 10)
	if err != nil || count != 1 {
		t.Fatalf("补查应处理一条过了宽限期的记录，得到 %d %v", count, err)
	}
	if reserved := reservedMicroYuan(t, st, "u1", day); reserved != 0 {
		t.Fatalf("补查之后预留应退回，得到 %d", reserved)
	}
	if rows := settlementFailureRows(t, st); rows != 1 {
		t.Fatalf("刚写下的记录应留给下一轮，得到 %d 条", rows)
	}
}

// reservedMicroYuan 返回一个账号当天在途预留的合计，用来核对退预留有没有真的落到
// llm_usage 上。
func reservedMicroYuan(t *testing.T, st *Store, userID, day string) int64 {
	t.Helper()
	var reserved int64
	err := st.pool.QueryRow(context.Background(), `SELECT COALESCE(SUM(reserved_micro_yuan), 0)
		FROM llm_usage WHERE user_id = $1 AND day = $2::date`, userID, day).Scan(&reserved)
	if err != nil {
		t.Fatalf("查在途预留: %v", err)
	}
	return reserved
}

// settlementFailureRows 返回待补偿记录的条数。
func settlementFailureRows(t *testing.T, st *Store) int64 {
	t.Helper()
	var rows int64
	if err := st.pool.QueryRow(context.Background(), `SELECT count(*) FROM llm_settlement_failure`).Scan(&rows); err != nil {
		t.Fatalf("查待补偿记录: %v", err)
	}
	return rows
}

func TestReservationCompensationDoesNotReleaseSibling(t *testing.T) {
	st := newTestStore(t)
	ctx := t.Context()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "reservation@b.cn"); err != nil {
		t.Fatal(err)
	}
	st.SetQuotaLimits(1000, 1000, 1)
	const day = "2026-12-25"
	a, b := llmproxy.WithReservation(ctx), llmproxy.WithReservation(ctx)
	for _, c := range []context.Context{a, b} {
		if _, err := st.Reserve(c, "u1", day, llmproxy.KindChat, "", 400); err != nil {
			t.Fatal(err)
		}
	}
	settle := func(c context.Context) error {
		return st.Settle(c, "u1", day, llmproxy.KindChat, "", 400, 200, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1})
	}
	if err := settle(a); err != nil {
		t.Fatal(err)
	}
	// Simulate lost commit acknowledgement and a repeated finish.
	date, _ := pgDate(day)
	st.recordSettlementFailure(ctx, settleParams{reservationID: llmproxy.ReservationID(a), userID: "u1", day: date, kind: llmproxy.KindChat, reserved: 400, actual: 200})
	if err := settle(a); err != nil {
		t.Fatal(err)
	}
	if got := reservedMicroYuan(t, st, "u1", day); got != 400 {
		t.Fatalf("sibling reservation = %d", got)
	}
	if got, err := st.InstanceUsed(ctx, day); err != nil || got != 600 {
		t.Fatalf("instance usage %d %v", got, err)
	}
	canceled, cancel := context.WithCancel(b)
	cancel()
	if err := settle(canceled); err == nil {
		t.Fatal("canceled settle succeeded")
	}
	if got := reservedMicroYuan(t, st, "u1", day); got != 0 {
		t.Fatalf("sibling not refunded: %d", got)
	}
	if got, err := st.InstanceUsed(ctx, day); err != nil || got != 200 {
		t.Fatalf("instance usage %d %v", got, err)
	}
	if n := settlementFailureRows(t, st); n != 0 {
		t.Fatalf("left %d rows", n)
	}
}

func TestPaidReservationsAcrossMidnight(t *testing.T) {
	st := newTestStore(t)
	ctx := t.Context()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "midnight@b.cn"); err != nil {
		t.Fatal(err)
	}
	enablePaidQuota(t, st)
	st.SetNowPay(&fakeRecorder{perPoint: 1000, drop: true})
	st.SetQuotaLimits(100, 0, 1000)
	if err := st.SaveBalance(ctx, "u1", 1, time.Now()); err != nil {
		t.Fatal(err)
	}
	const today = "2026-12-25"
	const tomorrow = "2026-12-26"
	c := llmproxy.WithReservation(ctx)
	if _, err := st.Reserve(c, "u1", today, llmproxy.KindChat, "key", 100); err != nil {
		t.Fatal(err)
	}
	check := func() {
		t.Helper()
		if _, err := st.Reserve(llmproxy.WithReservation(ctx), "u1", tomorrow, llmproxy.KindChat, "key", 1); !errors.Is(err, llmproxy.ErrQuotaExceeded) {
			t.Fatalf("allowed double spend: %v", err)
		}
		if view, err := st.Points(ctx, "u1", tomorrow); err != nil || view.Remaining != 0 {
			t.Fatalf("view=%+v %v", view, err)
		}
	}
	check()
	if _, err := st.Reserve(llmproxy.WithReservation(ctx), "u1", tomorrow, llmproxy.KindChat, "", 100); err != nil {
		t.Fatalf("new free quota: %v", err)
	}
	if err := st.Settle(c, "u1", today, llmproxy.KindChat, "key", 100, 100, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
		t.Fatal(err)
	}
	check()
	date, _ := pgDate(today)
	previous := db.LlmChargePending{UserID: "u1", Day: date, ChargeableMicroYuan: 99}
	if err := st.deletePendingCharge(ctx, previous); err != nil {
		t.Fatal(err)
	}
	if n := pendingChargeRows(t, st); n != 1 {
		t.Fatalf("lost newer charge: %d", n)
	}
}

func TestPurchaseClaimWithSingleConnection(t *testing.T) {
	st := newTestStore(t)
	ctx := t.Context()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "purchase@b.cn"); err != nil {
		t.Fatal(err)
	}
	pool, err := Open(ctx, os.Getenv("ZHIXIN_TEST_DATABASE_URL"), Options{Objects: st.objects, MaxConns: 1})
	if err != nil {
		t.Fatal(err)
	}
	defer pool.Close()
	err = pool.LockPurchase(ctx, "u1", "key", func(txCtx context.Context) error {
		if _, _, err := pool.PurchaseByClientRequestNo(txCtx, "u1", "key"); err != nil {
			return err
		}
		return pool.CreatePurchaseLink(txCtx, "u1", nowpay.Purchase{OutRequestNo: "out", ClientRequestNo: "key", SKU: "sku", State: nowpay.PurchaseCreating, ExpiresAt: time.Now().Add(time.Hour)})
	})
	if err != nil {
		t.Fatal(err)
	}
	if pool.pool.Stat().AcquiredConns() != 0 {
		t.Fatal("claim still holds connection")
	}
}
