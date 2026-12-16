package llmproxy

import (
	"context"
	"errors"
	"testing"
)

// TestPostgresQuotaReserveSettle 核对额度的预留、结算与覆盖额度：预留要么拿满、
// 要么返回带原因的错误，不再截断；额度判定看已结算与在途预留之和，展示只看已
// 结算量（ADR-0071）。
func TestPostgresQuotaReserveSettle(t *testing.T) {
	ctx := context.Background()
	q := OpenTestStore(t, "u1", "u2", "u3")
	// 实例预算为 0 表示不限制，先只验账号额度。
	q.SetQuotaLimits(100, 0, 1)
	const day = "2026-11-18"

	if got, err := q.Reserve(ctx, "u1", day, KindChat, "", 40); err != nil || got != 40 {
		t.Fatalf("第一次预留应为 40，得到 %d %v", got, err)
	}
	// 只剩 60：请求 100 拿不到整份，返回账号额度原因，也不写入预留。
	var quota *QuotaExceededError
	if _, err := q.Reserve(ctx, "u1", day, KindChat, "", 100); !errors.As(err, &quota) || quota.Reason != QuotaReasonAccount {
		t.Fatalf("剩余 60 时请求 100 应返回 account，得到 %v", err)
	}
	if used, _ := q.Used(ctx, "u1", day, KindChat); used != 0 {
		t.Fatalf("在途预留不算已结算用量，展示应为 0，得到 %d", used)
	}
	// 拿满剩余 60，账号额度占满。
	if got, err := q.Reserve(ctx, "u1", day, KindChat, "", 60); err != nil || got != 60 {
		t.Fatalf("剩余 60 时请求 60 应拿满，得到 %d %v", got, err)
	}
	if _, err := q.Reserve(ctx, "u1", day, KindChat, "", 1); !errors.Is(err, ErrQuotaExceeded) {
		t.Fatalf("额度用完应返回 ErrQuotaExceeded，得到 %v", err)
	}

	// 结算把预留转成已结算：对外的用量这时才增加，多退少补。
	if err := q.Settle(ctx, "u1", day, KindChat, "", 40, 30, Usage{}, attemptOf(false)); err != nil {
		t.Fatalf("settle 退回: %v", err)
	}
	if used, _ := q.Used(ctx, "u1", day, KindChat); used != 30 {
		t.Fatalf("结算之后已结算用量应为 30，得到 %d", used)
	}
	if err := q.Settle(ctx, "u1", day, KindChat, "", 60, 70, Usage{}, attemptOf(false)); err != nil {
		t.Fatalf("settle 补记: %v", err)
	}
	if used, _ := q.Used(ctx, "u1", day, KindChat); used != 100 {
		t.Fatalf("实际超过预留后已结算用量应为 100，得到 %d", used)
	}

	// 覆盖额度优先于配置的默认值。
	q.setDailyLimit(t, "u2", 500)
	if got, err := q.Reserve(ctx, "u2", day, KindChat, "", 300); err != nil || got != 300 {
		t.Fatalf("覆盖额度应允许预留 300，得到 %d %v", got, err)
	}
	if used, _ := q.InstanceUsed(ctx, day); used != 400 {
		t.Fatalf("实例用量应为两个账号合计 400，得到 %d", used)
	}

	// 自然日互不影响。
	if got, err := q.Reserve(ctx, "u1", "2026-11-19", KindChat, "", 80); err != nil || got != 80 {
		t.Fatalf("另一个自然日应独立计额度，得到 %d %v", got, err)
	}

	// 没有预留行时结算异常参数不会写出负用量。
	if err := q.Settle(ctx, "u3", day, KindChat, "", 5, 0, Usage{}, attemptOf(false)); err != nil {
		t.Fatalf("settle: %v", err)
	}
	if used, _ := q.Used(ctx, "u3", day, KindChat); used != 0 {
		t.Fatalf("用量不应为负，得到 %d", used)
	}
}

// TestPostgresQuotaInstanceLedgerSurvivesDelete 核对实例账本与账号用量分开：删号
// 清掉账号当天的用量，实例当天的预算不因此重新腾出来（ADR-0036）。
func TestPostgresQuotaInstanceLedgerSurvivesDelete(t *testing.T) {
	ctx := context.Background()
	q := OpenTestStore(t, "u1", "u2")
	q.SetQuotaLimits(1000, 300, 1)
	const day = "2026-11-18"

	if got, err := q.Reserve(ctx, "u1", day, KindChat, "", 300); err != nil || got != 300 {
		t.Fatalf("第一次预留应为 300，得到 %d %v", got, err)
	}
	if err := q.DeleteUser(ctx, "u1"); err != nil {
		t.Fatalf("删除账号: %v", err)
	}
	if used, _ := q.Used(ctx, "u1", day, KindChat); used != 0 {
		t.Fatalf("删号之后账号用量应为 0，得到 %d", used)
	}
	if used, _ := q.InstanceUsed(ctx, day); used != 300 {
		t.Fatalf("删号不应减少实例用量，仍应为 300，得到 %d", used)
	}
	if _, err := q.Reserve(ctx, "u2", day, KindChat, "", 1); !errors.Is(err, ErrQuotaExceeded) {
		t.Fatalf("实例预算已被占满，应返回 ErrQuotaExceeded，得到 %v", err)
	}
}

// TestPostgresQuotaInstanceBudget 核对实例预算：所有账号的合计达到上限之后，
// 任何账号都预留不到，结算退回的部分重新变成可用预算。
func TestPostgresQuotaInstanceBudget(t *testing.T) {
	ctx := context.Background()
	q := OpenTestStore(t, "u1", "u2")
	q.SetQuotaLimits(1000, 250, 1)
	const day = "2026-11-18"

	if got, err := q.Reserve(ctx, "u1", day, KindChat, "", 200); err != nil || got != 200 {
		t.Fatalf("第一次预留应为 200，得到 %d %v", got, err)
	}
	// 实例只剩 50：放不下整份 100，返回实例预算原因，也不写入预留。
	var quota *QuotaExceededError
	if _, err := q.Reserve(ctx, "u2", day, KindEmbedding, "", 100); !errors.As(err, &quota) || quota.Reason != QuotaReasonInstance {
		t.Fatalf("实例只剩 50 时应返回 instance，得到 %v", err)
	}
	if used, _ := q.InstanceUsed(ctx, day); used != 200 {
		t.Fatalf("只有成功的那笔进实例账本，应为 200，得到 %d", used)
	}
	// 再占满剩下的 50，实例预算用完之后谁都预留不到。
	if got, err := q.Reserve(ctx, "u1", day, KindChat, "", 50); err != nil || got != 50 {
		t.Fatalf("实例还剩 50 时应能预留 50，得到 %d %v", got, err)
	}
	if _, err := q.Reserve(ctx, "u1", day, KindChat, "", 1); !errors.Is(err, ErrQuotaExceeded) {
		t.Fatalf("实例预算用完应返回 ErrQuotaExceeded，得到 %v", err)
	}
	if used, _ := q.InstanceUsed(ctx, day); used != 250 {
		t.Fatalf("实例用量应为 250，得到 %d", used)
	}

	// 结算退回 30，实例预算重新有 30 可用。
	if err := q.Settle(ctx, "u1", day, KindChat, "", 200, 170, Usage{}, attemptOf(false)); err != nil {
		t.Fatalf("settle: %v", err)
	}
	if err := q.Settle(ctx, "u1", day, KindChat, "", 50, 50, Usage{}, attemptOf(false)); err != nil {
		t.Fatalf("settle: %v", err)
	}
	if used, _ := q.InstanceUsed(ctx, day); used != 220 {
		t.Fatalf("退回之后实例用量应为 220，得到 %d", used)
	}
	if got, err := q.Reserve(ctx, "u2", day, KindEmbedding, "", 30); err != nil || got != 30 {
		t.Fatalf("退回之后应能再预留 30，得到 %d %v", got, err)
	}
}

// TestPostgresQuotaAttributesUsageToKey 核对用量按模型代理密钥分开记、额度仍按账号
// 合计：两把密钥各占一行，用访问令牌的调用记在空编号那一行（ADR-0063）。
func TestPostgresQuotaAttributesUsageToKey(t *testing.T) {
	ctx := context.Background()
	q := OpenTestStore(t, "u1", "u2")
	q.SetQuotaLimits(1000, 0, 1)
	const day = "2026-11-18"
	for _, call := range []struct {
		keyID string
		want  int64
	}{
		{keyID: "key-a", want: 100},
		{keyID: "key-b", want: 50},
		{keyID: "", want: 20},
	} {
		if got, err := q.Reserve(ctx, "u1", day, KindChat, call.keyID, call.want); err != nil || got != call.want {
			t.Fatalf("密钥 %q 预留应为 %d，得到 %d %v", call.keyID, call.want, got, err)
		}
	}
	rows, err := q.KeyUsage(ctx, day, day, "u1")
	if err != nil {
		t.Fatal(err)
	}
	reservedByKey := map[string]int64{}
	for _, row := range rows {
		reservedByKey[row.KeyID] = row.ReservedMicroYuan
	}
	if reservedByKey["key-a"] != 100 || reservedByKey["key-b"] != 50 || reservedByKey[""] != 20 {
		t.Fatalf("在途预留应按密钥分开记，得到 %+v", reservedByKey)
	}
	// 结算之后转成已结算用量，同样按密钥各占一行。
	for _, call := range []struct {
		keyID string
		want  int64
	}{{"key-a", 100}, {"key-b", 50}, {"", 20}} {
		if err := q.Settle(ctx, "u1", day, KindChat, call.keyID, call.want, call.want, Usage{}, attemptOf(false)); err != nil {
			t.Fatalf("settle %q: %v", call.keyID, err)
		}
	}
	rows, err = q.KeyUsage(ctx, day, day, "u1")
	if err != nil {
		t.Fatal(err)
	}
	byKey := map[string]int64{}
	for _, row := range rows {
		byKey[row.KeyID] = row.CostMicroYuan
	}
	if byKey["key-a"] != 100 || byKey["key-b"] != 50 || byKey[""] != 20 {
		t.Fatalf("已结算用量应按密钥分开记，得到 %+v", byKey)
	}
	if used, _ := q.Used(ctx, "u1", day, KindChat); used != 170 {
		t.Fatalf("账号合计应为 170，得到 %d", used)
	}
}
