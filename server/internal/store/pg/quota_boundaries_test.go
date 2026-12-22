package pg

import (
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
)

// TestQuotaAndPendingChargeBoundaries 覆盖额度覆盖清除、结算失败补偿、待办核销清理
// 与 settledCost / InstanceUsed 的边界条件。
func TestQuotaAndPendingChargeBoundaries(t *testing.T) {
	st := newTestStore(t)
	ctx := t.Context()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "qb@b.cn"); err != nil {
		t.Fatalf("create account: %v", err)
	}

	// QuotaOverrides 空切片不查库直接返回空 map。
	empty, err := st.QuotaOverrides(ctx, nil)
	if err != nil || len(empty) != 0 {
		t.Fatalf("空 userIDs QuotaOverrides 应返回空 map，得到 %+v %v", empty, err)
	}

	// SetQuotaOverride 传入 nil 额度且空备注时删除覆盖行。
	daily := int64(50)
	if err := st.SetQuotaOverride(ctx, "u1", &daily, "临时调高"); err != nil {
		t.Fatalf("set override: %v", err)
	}
	if err := st.SetQuotaOverride(ctx, "u1", nil, ""); err != nil {
		t.Fatalf("clear via SetQuotaOverride: %v", err)
	}
	got, err := st.QuotaOverrides(ctx, []string{"u1"})
	if err != nil || len(got) != 0 {
		t.Fatalf("清除后不应有覆盖行，得到 %+v %v", got, err)
	}
	// 对不存在覆盖行的账号重复 ClearQuotaOverride 应幂等。
	if err := st.ClearQuotaOverride(ctx, "u1"); err != nil {
		t.Fatalf("idempotent ClearQuotaOverride: %v", err)
	}

	// Settle 全零直接返回；非法日期报错。
	if err := st.Settle(ctx, "u1", "bad-day", llmproxy.KindChat, "", 0, 0, llmproxy.Usage{}, llmproxy.SettleAttempt{}); err != nil {
		t.Fatalf("全零 Settle 应在解析日期前返回 nil，得到 %v", err)
	}
	if err := st.Settle(ctx, "u1", "bad-day", llmproxy.KindChat, "", 10, 0, llmproxy.Usage{}, llmproxy.SettleAttempt{}); err == nil {
		t.Fatal("非法日期 Settle 应报错")
	}

	// settledCost: 无记录返回 0，有记录只统计已结算成本不含在途预留。
	const day = "2026-12-02"
	date, err := pgDate(day)
	if err != nil {
		t.Fatalf("pgDate: %v", err)
	}
	if sc, err := settledCost(ctx, st.q, "u1", date, llmproxy.KindChat); err != nil || sc != 0 {
		t.Fatalf("无记录时 settledCost 应为 0，得到 %d %v", sc, err)
	}
	st.SetQuotaLimits(1000, 0, 1)
	if _, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "", 300); err != nil {
		t.Fatalf("reserve: %v", err)
	}
	if err := st.Settle(ctx, "u1", day, llmproxy.KindChat, "", 100, 75, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
		t.Fatalf("settle: %v", err)
	}
	if sc, err := settledCost(ctx, st.q, "u1", date, llmproxy.KindChat); err != nil || sc != 75 {
		t.Fatalf("settledCost 应只返回已结算 75（不含在途 200），得到 %d %v", sc, err)
	}

	// recordSettlementFailure: reserved<=0 直接返回；reserved>0 时落库并立即补退释放预留。
	st.recordSettlementFailure(ctx, settleParams{userID: "u1", day: date, kind: llmproxy.KindChat, reserved: 0})
	st.recordSettlementFailure(ctx, settleParams{userID: "u1", day: date, kind: llmproxy.KindChat, reserved: 200, actual: 50})
	totalUsed, err := usedCost(ctx, st.q, "u1", date)
	if err != nil || totalUsed.App != 75 || totalUsed.Key != 0 {
		t.Fatalf("补偿后在途预留应归零且已结算保持 75，得到 %+v %v", totalUsed, err)
	}
	if _, err := st.Used(ctx, "u1", "bad-day", llmproxy.KindChat); err == nil {
		t.Fatal("非法日期 Used 应报错")
	}
	// 未知账号导致 AddSettlementFailure 外键失败时只记日志不 panic。
	st.recordSettlementFailure(ctx, settleParams{userID: "missing-user", day: date, kind: llmproxy.KindChat, reserved: 10})

	// SweepSettlementFailures 与 InstanceUsed 的边界参数。
	if n, err := st.SweepSettlementFailures(ctx, time.Now(), 0); err != nil || n != 0 {
		t.Fatalf("maxRows=0 SweepSettlementFailures 应返回 (0, nil)，得到 %d %v", n, err)
	}
	if _, err := st.SweepSettlementFailures(ctx, time.Time{}, 5); err == nil {
		t.Fatal("零值 before SweepSettlementFailures 应报错")
	}
	if _, err := st.InstanceUsed(ctx, "bad-day"); err == nil {
		t.Fatal("非法日期 InstanceUsed 应报错")
	}

	// SweepPendingCharges: nowpay==nil、limit<1、零值 before 保护分支。
	if n, err := st.SweepPendingCharges(ctx, time.Now(), 10); err != nil || n != 0 {
		t.Fatalf("nowpay==nil SweepPendingCharges 应返回 (0, nil)，得到 %d %v", n, err)
	}
	st.SetNowPay(&fakeRecorder{perPoint: 1000})
	if n, err := st.SweepPendingCharges(ctx, time.Now(), 0); err != nil || n != 0 {
		t.Fatalf("limit=0 SweepPendingCharges 应返回 (0, nil)，得到 %d %v", n, err)
	}
	if _, err := st.SweepPendingCharges(ctx, time.Time{}, 5); err == nil {
		t.Fatal("零值 before SweepPendingCharges 应报错")
	}
}
