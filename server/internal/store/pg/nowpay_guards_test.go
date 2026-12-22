package pg

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/nowpay"
)

// TestNowPaySchemaGuardRejectsMissingTables 覆盖 CheckNowPaySchema 缺表拒绝分支，
// 确保失败时不会把 balanceReady 置为 true。
func TestNowPaySchemaGuardRejectsMissingTables(t *testing.T) {
	st := newTestStore(t)
	ctx := t.Context()

	if _, err := st.pool.Exec(ctx, `DROP TABLE llm_charge_pending`); err != nil {
		t.Fatalf("drop llm_charge_pending: %v", err)
	}
	if err := st.CheckNowPaySchema(ctx); err == nil || !strings.Contains(err.Error(), "llm_charge_pending") {
		t.Fatalf("缺少 llm_charge_pending 应拒绝，得到 %v", err)
	}
	if st.balanceReady.Load() {
		t.Fatal("CheckNowPaySchema 失败后 balanceReady 不应为 true")
	}

	if _, err := st.pool.Exec(ctx, `DROP TABLE nowpay_charge`); err != nil {
		t.Fatalf("drop nowpay_charge: %v", err)
	}
	if err := st.CheckNowPaySchema(ctx); err == nil || !strings.Contains(err.Error(), "nowpay_charge") {
		t.Fatalf("缺少 nowpay_charge 应拒绝，得到 %v", err)
	}
}

// TestNowPayGuardsAndPurchaseErrors 覆盖即刻收存储方法的参数保护、零值时间校验、
// 不存在行的 ErrNoRows 与 SaveBalance 外键/空账号边界。
func TestNowPayGuardsAndPurchaseErrors(t *testing.T) {
	st := newTestStore(t)
	ctx := t.Context()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "np-guard@b.cn"); err != nil {
		t.Fatalf("create account: %v", err)
	}
	now := time.Now().UTC().Truncate(time.Microsecond)

	// SaveBalance: 未开启 balanceReady 或空账号直接 no-op；开启后未知账号返回外键错误。
	if err := st.SaveBalance(ctx, "", 10, now); err != nil {
		t.Fatalf("空 userID 应 no-op，得到 %v", err)
	}
	if err := st.SaveBalance(ctx, "no-such-user", 10, now); err != nil {
		t.Fatalf("balanceReady 为 false 时应 no-op，得到 %v", err)
	}
	enablePaidQuota(t, st)
	if err := st.SaveBalance(ctx, "no-such-user", 10, now); err == nil {
		t.Fatal("balanceReady 为 true 时未知账号 SaveBalance 应报外键错误")
	}

	// ReservePoints: 空参数、s.nowpay==nil、非法日期。
	if _, ok, err := st.ReservePoints(ctx, nowpay.Charge{ID: "c1", UserID: "u1", Day: "2026-12-01", CostMicroYuan: 0}); err != nil || ok {
		t.Fatalf("成本为 0 应返回 (false, nil)，得到 ok=%v err=%v", ok, err)
	}
	if _, ok, err := st.ReservePoints(ctx, nowpay.Charge{ID: "c1", UserID: "u1", Day: "2026-12-01", CostMicroYuan: 100}); err != nil || ok {
		t.Fatalf("nowpay 为 nil 时应返回 (false, nil)，得到 ok=%v err=%v", ok, err)
	}
	st.SetNowPay(&fakeRecorder{perPoint: 1000})
	if _, _, err := st.ReservePoints(ctx, nowpay.Charge{ID: "c1", UserID: "u1", Day: "bad-day", CostMicroYuan: 100}); err == nil {
		t.Fatal("非法日期 ReservePoints 应报错")
	}

	// ClaimCharge / NoteAttempt 空参数与零上限保护。
	if claimed, err := st.ClaimCharge(ctx, "", time.Minute); err != nil || claimed {
		t.Fatalf("空 id ClaimCharge 应返回 (false, nil)，得到 %v %v", claimed, err)
	}
	if status, err := st.NoteAttempt(ctx, "", 3); err != nil || status != "" {
		t.Fatalf("空 id NoteAttempt 应返回 (\"\", nil)，得到 %q %v", status, err)
	}
	if status, err := st.NoteAttempt(ctx, "c_missing", 0); err != nil || status != "" {
		t.Fatalf("maxAttempts=0 NoteAttempt 应返回 (\"\", nil)，得到 %q %v", status, err)
	}

	// 购买入口的零值时间、URL 回读与 ErrNoRows 分支。
	if _, _, err := st.LatestPurchaseLink(ctx, "u1", time.Time{}); err == nil {
		t.Fatal("零值 now LatestPurchaseLink 应报错")
	}
	if _, ok, err := st.PurchaseByClientRequestNo(ctx, "u1", "missing-req"); err != nil || ok {
		t.Fatalf("不存在的幂等键应返回 (false, nil)，得到 ok=%v err=%v", ok, err)
	}
	if err := st.CreatePurchaseLink(ctx, "u1", nowpay.Purchase{
		OutRequestNo: "out_zero", ClientRequestNo: "cli_zero", SKU: "sku1", State: "creating",
	}); err == nil {
		t.Fatal("零值 ExpiresAt CreatePurchaseLink 应报错")
	}
	p := nowpay.Purchase{
		OutRequestNo: "out_url", ClientRequestNo: "cli_url", SKU: "sku1",
		State: "ready", URL: "https://pay.example.test/p/1", ExpiresAt: now.Add(time.Hour),
	}
	if err := st.CreatePurchaseLink(ctx, "u1", p); err != nil {
		t.Fatalf("CreatePurchaseLink with URL: %v", err)
	}
	got, ok, err := st.PurchaseByClientRequestNo(ctx, "u1", "cli_url")
	if err != nil || !ok || got.URL != p.URL || got.State != "ready" {
		t.Fatalf("回读购买入口异常: ok=%v got=%+v err=%v", ok, got, err)
	}
	if err := st.ReplacePurchaseLink(ctx, "u1", nowpay.Purchase{
		OutRequestNo: "out_x", ClientRequestNo: "cli_x", SKU: "sku1",
	}); err == nil {
		t.Fatal("零值 ExpiresAt ReplacePurchaseLink 应报错")
	}
	if err := st.ReplacePurchaseLink(ctx, "u1", nowpay.Purchase{
		OutRequestNo: "out_missing", ClientRequestNo: "cli_missing", SKU: "sku1", ExpiresAt: now.Add(time.Hour),
	}); !errors.Is(err, pgx.ErrNoRows) {
		t.Fatalf("不存在的幂等键 ReplacePurchaseLink 应返回 ErrNoRows，得到 %v", err)
	}
	if err := st.ReadyPurchaseLink(ctx, "out_url", "https://pay.example.test/p/2", time.Time{}); err == nil {
		t.Fatal("零值 ExpiresAt ReadyPurchaseLink 应报错")
	}
	if err := st.ReadyPurchaseLink(ctx, "out_missing", "https://pay.example.test/p/2", now.Add(time.Hour)); !errors.Is(err, pgx.ErrNoRows) {
		t.Fatalf("不存在的 out_request_no ReadyPurchaseLink 应返回 ErrNoRows，得到 %v", err)
	}

	// LockPurchase: 已取消的 context 应在获取连接或加锁时失败。
	canceled, cancel := context.WithCancel(ctx)
	cancel()
	called := false
	if err := st.LockPurchase(canceled, "u1", "cli_url", func(context.Context) error {
		called = true
		return nil
	}); err == nil || called {
		t.Fatalf("已取消 context 的 LockPurchase 应报错且不执行回调: err=%v called=%v", err, called)
	}
}
