package pg

import (
	"context"
	"errors"
	"fmt"
	"sync"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
)

// TestPostgresQuotaReserveAndSettle 核对额度预留、结算与覆盖额度落库，以及实例
// 用量按天汇总、另一个自然日独立计算。预留要么拿满、要么返回带原因的错误；额度
// 判定看已结算与在途预留之和，展示只看已结算量（ADR-0071）。
func TestPostgresQuotaReserveAndSettle(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	for _, id := range []string{"u1", "u2"} {
		if err := createAccount(ctx, st, auth.User{ID: id, PasswordHash: "h"}, id+"@b.cn"); err != nil {
			t.Fatalf("user %s: %v", id, err)
		}
	}
	// 实例预算为 0 表示不限制，先只验账号额度。
	st.SetQuotaLimits(100, 0, 1)
	const day = "2026-11-18"

	if got, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "", 40); err != nil || got != 40 {
		t.Fatalf("第一次预留应为 40，得到 %d %v", got, err)
	}
	// 只剩 60：请求 100 拿不到整份，返回账号额度原因，也不写入预留。
	var quota *llmproxy.QuotaExceededError
	if _, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "", 100); !errors.As(err, &quota) || quota.Reason != llmproxy.QuotaReasonAccount {
		t.Fatalf("剩余 60 时请求 100 应返回 account，得到 %v", err)
	}
	if used, err := st.Used(ctx, "u1", day, llmproxy.KindChat); err != nil || used != 0 {
		t.Fatalf("在途预留不算已结算用量，展示应为 0，得到 %d %v", used, err)
	}
	// 拿满剩余 60，账号额度占满。
	if got, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "", 60); err != nil || got != 60 {
		t.Fatalf("剩余 60 时请求 60 应拿满，得到 %d %v", got, err)
	}
	if _, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "", 1); !errors.Is(err, llmproxy.ErrQuotaExceeded) {
		t.Fatalf("额度用完应返回 ErrQuotaExceeded，得到 %v", err)
	}

	// 结算把预留转成已结算用量：对外的用量这时才增加，多退少补。
	if err := st.Settle(ctx, "u1", day, llmproxy.KindChat, "", 60, 90, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
		t.Fatalf("settle 补记: %v", err)
	}
	if used, err := st.Used(ctx, "u1", day, llmproxy.KindChat); err != nil || used != 90 {
		t.Fatalf("实际超过预留后已结算用量应为 90，得到 %d %v", used, err)
	}
	if err := st.Settle(ctx, "u1", day, llmproxy.KindChat, "", 40, 10, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
		t.Fatalf("settle 退回: %v", err)
	}
	if used, err := st.Used(ctx, "u1", day, llmproxy.KindChat); err != nil || used != 100 {
		t.Fatalf("退回之后已结算用量应为 100，得到 %d %v", used, err)
	}

	// llm_quota 的覆盖额度优先于配置的默认值。
	if _, err := st.pool.Exec(ctx, `INSERT INTO llm_quota (user_id, daily_points, note) VALUES ('u2', 5000, '测试')`); err != nil {
		t.Fatalf("insert override: %v", err)
	}
	if got, err := st.Reserve(ctx, "u2", day, llmproxy.KindChat, "", 1000); err != nil || got != 1000 {
		t.Fatalf("覆盖额度应允许预留 1000，得到 %d %v", got, err)
	}

	// 自然日互不影响。
	if got, err := st.Reserve(ctx, "u1", "2026-11-19", llmproxy.KindChat, "", 80); err != nil || got != 80 {
		t.Fatalf("另一个自然日应独立计额度，得到 %d %v", got, err)
	}

	if used, err := st.InstanceUsed(ctx, day); err != nil || used != 1100 {
		t.Fatalf("实例用量应为两个账号合计 1100，得到 %d %v", used, err)
	}
}

// TestPostgresQuotaInstanceBudget 核对实例预算：所有账号的合计达到上限之后任何
// 账号都预留不到，结算退回的部分重新变成可用预算。
func TestPostgresQuotaInstanceBudget(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	for _, id := range []string{"u1", "u2"} {
		if err := createAccount(ctx, st, auth.User{ID: id, PasswordHash: "h"}, id+"@b.cn"); err != nil {
			t.Fatalf("user %s: %v", id, err)
		}
	}
	st.SetQuotaLimits(1000, 250, 1)
	const day = "2026-11-18"

	if got, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "", 200); err != nil || got != 200 {
		t.Fatalf("第一次预留应为 200，得到 %d %v", got, err)
	}
	// 实例只剩 50：放不下整份 100，返回实例预算原因，也不写入预留。
	var quota *llmproxy.QuotaExceededError
	if _, err := st.Reserve(ctx, "u2", day, llmproxy.KindEmbedding, "", 100); !errors.As(err, &quota) || quota.Reason != llmproxy.QuotaReasonInstance {
		t.Fatalf("实例只剩 50 时应返回 instance，得到 %v", err)
	}
	if used, err := st.InstanceUsed(ctx, day); err != nil || used != 200 {
		t.Fatalf("只有成功的那笔进实例账本，应为 200，得到 %d %v", used, err)
	}
	// 再占满剩下的 50，实例预算用完之后谁都预留不到。
	if got, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "", 50); err != nil || got != 50 {
		t.Fatalf("实例还剩 50 时应能预留 50，得到 %d %v", got, err)
	}
	if _, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "", 1); !errors.Is(err, llmproxy.ErrQuotaExceeded) {
		t.Fatalf("实例预算用完应返回 ErrQuotaExceeded，得到 %v", err)
	}
	if used, err := st.InstanceUsed(ctx, day); err != nil || used != 250 {
		t.Fatalf("实例用量应为 250，得到 %d %v", used, err)
	}

	// 结算退回 30，实例预算重新有 30 可用。
	if err := st.Settle(ctx, "u1", day, llmproxy.KindChat, "", 200, 170, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
		t.Fatalf("settle: %v", err)
	}
	if err := st.Settle(ctx, "u1", day, llmproxy.KindChat, "", 50, 50, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
		t.Fatalf("settle: %v", err)
	}
	if used, err := st.InstanceUsed(ctx, day); err != nil || used != 220 {
		t.Fatalf("退回之后实例用量应为 220，得到 %d %v", used, err)
	}
	if got, err := st.Reserve(ctx, "u2", day, llmproxy.KindEmbedding, "", 30); err != nil || got != 30 {
		t.Fatalf("退回之后应能再预留 30，得到 %d %v", got, err)
	}
}

// TestPostgresQuotaInstanceLedgerSurvivesDelete 核对实例账本不随账号删除减少：删号
// 级联删掉账号当天的用量行，实例当天的预算仍然按已经发生的用量计算（ADR-0036）。
func TestPostgresQuotaInstanceLedgerSurvivesDelete(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	for _, id := range []string{"u1", "u2"} {
		if err := createAccount(ctx, st, auth.User{ID: id, PasswordHash: "h"}, id+"@b.cn"); err != nil {
			t.Fatalf("user %s: %v", id, err)
		}
	}
	st.SetQuotaLimits(1000, 300, 1)
	const day = "2026-11-18"

	if got, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "", 300); err != nil || got != 300 {
		t.Fatalf("第一次预留应为 300，得到 %d %v", got, err)
	}
	if err := st.DeleteUser(ctx, "u1"); err != nil {
		t.Fatalf("删除账号: %v", err)
	}
	if used, err := st.Used(ctx, "u1", day, llmproxy.KindChat); err != nil || used != 0 {
		t.Fatalf("删号之后账号用量应为 0，得到 %d %v", used, err)
	}
	if used, err := st.InstanceUsed(ctx, day); err != nil || used != 300 {
		t.Fatalf("删号不应减少实例用量，仍应为 300，得到 %d %v", used, err)
	}
	if _, err := st.Reserve(ctx, "u2", day, llmproxy.KindChat, "", 1); !errors.Is(err, llmproxy.ErrQuotaExceeded) {
		t.Fatalf("实例预算已被占满，应返回 ErrQuotaExceeded，得到 %v", err)
	}
}

// TestPostgresQuotaReserveIsAtomic 核对同一天的并发预留不会各自按旧用量通过：
// 10 个并发请求各要 20，总预算 100，正好 5 个成功，其余返回 ErrQuotaExceeded。
func TestPostgresQuotaReserveIsAtomic(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "atomic@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	st.SetQuotaLimits(100, 0, 1)
	const day = "2026-11-18"

	var wg sync.WaitGroup
	var mu sync.Mutex
	var reserved int64
	var exceeded, other int
	for i := 0; i < 10; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			got, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "", 20)
			mu.Lock()
			defer mu.Unlock()
			switch {
			case err == nil:
				reserved += got
			case errors.Is(err, llmproxy.ErrQuotaExceeded):
				exceeded++
			default:
				other++
			}
		}()
	}
	wg.Wait()
	if other != 0 {
		t.Fatalf("并发预留不应出现其他错误，得到 %d 个", other)
	}
	if exceeded != 5 {
		t.Fatalf("总预算 100 时应有 5 个请求被拒，得到 %d 个", exceeded)
	}
	if reserved != 100 {
		t.Fatalf("成功的预留应合计 100，得到 %d", reserved)
	}
	if used, err := st.Used(ctx, "u1", day, llmproxy.KindChat); err != nil || used != 0 {
		t.Fatalf("在途预留不算已结算用量，展示应为 0，得到 %d %v", used, err)
	}
}

// TestPostgresQuotaInstanceCountsFreePortionOnly 核对实例账本只累计免费额度内的
// 部分：结算超出免费额度的用量由积分承担，不再占用实例预算（ADR-0070）。
func TestPostgresQuotaInstanceCountsFreePortionOnly(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "free@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	st.SetQuotaLimits(100, 1000, 1)
	const day = "2026-11-18"

	if got, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "", 100); err != nil || got != 100 {
		t.Fatalf("第一次预留应为 100，得到 %d %v", got, err)
	}
	if err := st.Settle(ctx, "u1", day, llmproxy.KindChat, "", 100, 250, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
		t.Fatalf("settle: %v", err)
	}
	if used, err := st.Used(ctx, "u1", day, llmproxy.KindChat); err != nil || used != 250 {
		t.Fatalf("账号用量应为 250，得到 %d %v", used, err)
	}
	if used, err := st.InstanceUsed(ctx, day); err != nil || used != 100 {
		t.Fatalf("实例账本只应记免费额度内的 100，得到 %d %v", used, err)
	}
}

// TestPostgresQuotaAttributesUsageToKey 核实用量行按模型代理密钥分开记，账号合计
// 仍是各行之和，用访问令牌的调用记空字符串，结算落到同一把密钥那一行（ADR-0063）。
// 密钥的预留按开放门口径只用购买积分，所以这里先打开购买积分的放行（ADR-0156
// 决定 4）。
func TestPostgresQuotaAttributesUsageToKey(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "attr@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	enablePaidQuota(t, st)
	st.SetNowPay(&fakeRecorder{perPoint: 1})
	st.SetQuotaLimits(1000, 0, 1)
	if err := st.SaveBalance(ctx, "u1", 1000, time.Now()); err != nil {
		t.Fatalf("save balance: %v", err)
	}
	const day = "2026-11-18"
	for _, call := range []struct {
		keyID string
		want  int64
	}{
		{keyID: "key-a", want: 100},
		{keyID: "key-b", want: 50},
		{keyID: "", want: 20},
	} {
		if got, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, call.keyID, call.want); err != nil || got != call.want {
			t.Fatalf("密钥 %q 预留应为 %d，得到 %d %v", call.keyID, call.want, got, err)
		}
	}
	rows, err := st.pool.Query(ctx, "SELECT api_key_id, cost_micro_yuan, reserved_micro_yuan FROM llm_usage WHERE user_id = 'u1' ORDER BY api_key_id")
	if err != nil {
		t.Fatalf("query usage: %v", err)
	}
	defer rows.Close()
	byKey := map[string]int64{}
	reservedByKey := map[string]int64{}
	for rows.Next() {
		var keyID string
		var costMicroYuan, reserved int64
		if err := rows.Scan(&keyID, &costMicroYuan, &reserved); err != nil {
			t.Fatalf("scan usage: %v", err)
		}
		byKey[keyID] = costMicroYuan
		reservedByKey[keyID] = reserved
	}
	if err := rows.Err(); err != nil {
		t.Fatalf("rows: %v", err)
	}
	rows.Close()
	if len(byKey) != 3 || reservedByKey["key-a"] != 100 || reservedByKey["key-b"] != 50 || reservedByKey[""] != 20 {
		t.Fatalf("在途预留应按密钥分开记，得到 %+v", reservedByKey)
	}
	if used, err := st.Used(ctx, "u1", day, llmproxy.KindChat); err != nil || used != 0 {
		t.Fatalf("在途预留不算已结算用量，展示应为 0，得到 %d %v", used, err)
	}

	// 结算落到这次预留所用的密钥那一行，在途预留随之清掉。
	if err := st.Settle(ctx, "u1", day, llmproxy.KindChat, "key-a", 100, 130, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
		t.Fatalf("settle: %v", err)
	}
	var costMicroYuan, reserved int64
	if err := st.pool.QueryRow(ctx, "SELECT cost_micro_yuan, reserved_micro_yuan FROM llm_usage WHERE user_id = 'u1' AND api_key_id = 'key-a'").Scan(&costMicroYuan, &reserved); err != nil {
		t.Fatalf("query settled row: %v", err)
	}
	if costMicroYuan != 130 || reserved != 0 {
		t.Fatalf("结算之后 key-a 应为 130 且没有在途预留，得到 cost_micro_yuan=%d reserved=%d", costMicroYuan, reserved)
	}
	if used, err := st.Used(ctx, "u1", day, llmproxy.KindChat); err != nil || used != 130 {
		t.Fatalf("结算之后账号合计应为 130，得到 %d %v", used, err)
	}
}

// TestPostgresOpenGateUsesPurchasedPointsOnly 核对开放门的额度口径（ADR-0156
// 决定 3、4）：开放门不享每日免费额度、整额由购买积分放行；它的用量与结算都不进
// 实例的免费成本预算；核销时免费额度只冲抵应用门用量。
func TestPostgresOpenGateUsesPurchasedPointsOnly(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "open@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	enablePaidQuota(t, st)
	recorder := &fakeRecorder{perPoint: 1}
	st.SetNowPay(recorder)
	// 免费额度 300 微元、实例预算 1000 微元；一个积分折一微元，便于逐微元核对。
	st.SetQuotaLimits(300, 1000, 1)
	const day = "2026-12-01"

	// 没有购买积分副本时开放门一律回 points，不动免费额度与实例账本。
	var quota *llmproxy.QuotaExceededError
	if _, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "key-a", 200); !errors.As(err, &quota) || quota.Reason != llmproxy.QuotaReasonPoints {
		t.Fatalf("没有购买积分时开放门应回 points，得到 %v", err)
	}
	if used, err := st.Used(ctx, "u1", day, ""); err != nil || used != 0 {
		t.Fatalf("被拒的开放门请求不应留下用量，得到 %d %v", used, err)
	}
	if used, err := st.InstanceUsed(ctx, day); err != nil || used != 0 {
		t.Fatalf("被拒的开放门请求不应占实例预算，得到 %d %v", used, err)
	}

	// 写入 1000 个积分的余额副本之后，开放门按购买积分放行，整额不进免费额度。
	if err := st.SaveBalance(ctx, "u1", 1000, time.Now()); err != nil {
		t.Fatalf("save balance: %v", err)
	}
	if got, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "key-a", 200); err != nil || got != 200 {
		t.Fatalf("有购买积分时开放门应放行 200，得到 %d %v", got, err)
	}
	if used, err := st.InstanceUsed(ctx, day); err != nil || used != 0 {
		t.Fatalf("开放门的在途预留不应进实例账本，得到 %d %v", used, err)
	}
	// 应用门仍能用完整的免费额度：开放门的用量不从这一份里扣。
	if got, err := st.Reserve(ctx, "u1", day, llmproxy.KindChat, "", 300); err != nil || got != 300 {
		t.Fatalf("应用门应能预留完整的免费额度 300，得到 %d %v", got, err)
	}
	if used, err := st.InstanceUsed(ctx, day); err != nil || used != 300 {
		t.Fatalf("实例账本只记应用门免费额度内的 300，得到 %d %v", used, err)
	}

	// 结算开放门：实例账本不动；结算应用门：按实际用量多退少补。
	if err := st.Settle(ctx, "u1", day, llmproxy.KindChat, "key-a", 200, 200, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
		t.Fatalf("settle open: %v", err)
	}
	if used, err := st.InstanceUsed(ctx, day); err != nil || used != 300 {
		t.Fatalf("开放门结算后实例账本仍只记应用门的 300，得到 %d %v", used, err)
	}
	if err := st.Settle(ctx, "u1", day, llmproxy.KindChat, "", 300, 100, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
		t.Fatalf("settle app: %v", err)
	}
	if used, err := st.InstanceUsed(ctx, day); err != nil || used != 100 {
		t.Fatalf("应用门退回之后实例账本应为 100，得到 %d %v", used, err)
	}

	// 核销口径：应用门的 100 微元仍在免费额度（300）之内，开放门的 200 微元整额
	// 由购买积分承担。按“总用量减免费额度”的老口径这里会是 0。
	reconciliation, err := st.DailyChargeReconciliation(ctx, day)
	if err != nil {
		t.Fatalf("reconciliation: %v", err)
	}
	if len(reconciliation) != 1 || reconciliation[0].ChargeableMicroYuan != 200 {
		t.Fatalf("应只对开放门的 200 微元申请核销，得到 %+v", reconciliation)
	}
	if len(recorder.charged) == 0 || recorder.charged[len(recorder.charged)-1] != 200 {
		t.Fatalf("核销申请应只含开放门的 200 微元，得到 %+v", recorder.charged)
	}

	// 账号合计仍是两扇门之和，展示口径不变。
	if used, err := st.Used(ctx, "u1", day, ""); err != nil || used != 300 {
		t.Fatalf("账号当天合计应为 100+200=300，得到 %d %v", used, err)
	}
}

// TestPostgresQuotaInstanceReserveIsAtomicAcrossUsers 核对改为按账号锁加实例单行
// 原子条件更新后，10 个不同账号并发各自预留 20、实例上限 100 时，恰好 5 个成功、
// 其余 5 个返回 instance 原因且不留下账号预留。
func TestPostgresQuotaInstanceReserveIsAtomicAcrossUsers(t *testing.T) {
	testAtomicBudget(t, 100, 0, llmproxy.QuotaReasonInstance)
}

func TestPostgresProviderBudgetIsAtomicAcrossUsers(t *testing.T) {
	testAtomicBudget(t, 0, 100, llmproxy.QuotaReasonProvider)
}

func testAtomicBudget(t *testing.T, free, total int64, reason llmproxy.QuotaReason) {
	t.Helper()
	st := newTestStore(t)
	ctx := context.Background()
	const n = 10
	userIDs := make([]string, n)
	for i := 0; i < n; i++ {
		id := fmt.Sprintf("iu-%d", i)
		userIDs[i] = id
		if err := createAccount(ctx, st, auth.User{ID: id, PasswordHash: "h"}, id+"@b.cn"); err != nil {
			t.Fatalf("user %s: %v", id, err)
		}
	}
	st.SetQuotaLimits(100, free, 1)
	st.SetProviderBudget(total)
	const day = "2026-12-21"

	start := make(chan struct{})
	var wg sync.WaitGroup
	var mu sync.Mutex
	var succeeded, instanceExceeded, other int
	for _, id := range userIDs {
		wg.Add(1)
		go func(userID string) {
			defer wg.Done()
			<-start
			_, err := st.Reserve(ctx, userID, day, llmproxy.KindChat, "", 20)
			mu.Lock()
			defer mu.Unlock()
			var qe *llmproxy.QuotaExceededError
			switch {
			case err == nil:
				succeeded++
			case errors.As(err, &qe) && qe.Reason == reason:
				instanceExceeded++
			default:
				other++
				t.Errorf("user %s unexpected err: %v", userID, err)
			}
		}(id)
	}
	close(start)
	wg.Wait()

	if other != 0 || succeeded != 5 || instanceExceeded != 5 {
		t.Fatalf("succeeded=%d instanceExceeded=%d other=%d, want 5/5/0", succeeded, instanceExceeded, other)
	}
	if used, err := st.InstanceUsed(ctx, day); err != nil || used != 100 {
		t.Fatalf("InstanceUsed=%d err=%v, want 100", used, err)
	}
	var totalReserved int64
	if err := st.pool.QueryRow(ctx, `SELECT COALESCE(SUM(reserved_micro_yuan), 0) FROM llm_usage WHERE day = $1::date`, day).Scan(&totalReserved); err != nil {
		t.Fatalf("sum reserved: %v", err)
	}
	if totalReserved != 100 {
		t.Fatalf("totalReserved=%d, want 100 (rejected accounts must roll back)", totalReserved)
	}
}

func TestPostgresProviderBudgetIncludesPaidAndPDF(t *testing.T) {
	st := newTestStore(t)
	ctx := t.Context()
	const day = "2026-12-23"
	const user = "u1"
	if err := createAccount(ctx, st, auth.User{ID: user, PasswordHash: "h"}, "u1@b.cn"); err != nil {
		t.Fatal(err)
	}
	enablePaidQuota(t, st)
	st.SetNowPay(&fakeRecorder{perPoint: 1000})
	st.SetQuotaLimits(40, 40, 1)
	st.SetProviderBudget(100)
	if err := st.SaveBalance(ctx, user, 5, time.Now()); err != nil {
		t.Fatal(err)
	}
	reserve := func(kind llmproxy.Kind, key string, want int64, blocked bool) {
		t.Helper()
		got, err := st.Reserve(ctx, user, day, kind, key, want)
		if blocked {
			var qe *llmproxy.QuotaExceededError
			if got != 0 || !errors.As(err, &qe) || qe.Reason != llmproxy.QuotaReasonProvider {
				t.Fatalf("want provider rejection, got %d %v", got, err)
			}
		} else if got != want || err != nil {
			t.Fatalf("reserve %d: got %d %v", want, got, err)
		}
	}
	reserve(llmproxy.KindPDF, "", 40, false)
	reserve(llmproxy.KindChat, "key", 61, true)
	reserve(llmproxy.KindChat, "key", 60, false)
	reserve(llmproxy.KindEmbedding, "", 1, true)
	if err := st.Settle(ctx, user, day, llmproxy.KindChat, "key", 60, 20, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
		t.Fatal(err)
	}
	reserve(llmproxy.KindEmbedding, "", 40, false)
	reserve(llmproxy.KindChat, "key", 1, true)
	if got, err := st.InstanceUsed(ctx, day); err != nil || got != 40 {
		t.Fatalf("free usage=%d, err=%v", got, err)
	}
	if got, err := st.Reserve(ctx, user, "2026-12-24", llmproxy.KindPDF, "", 40); err != nil || got != 40 {
		t.Fatalf("next day: %d %v", got, err)
	}
}
