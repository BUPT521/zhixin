package pg

import (
	"context"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
)

// TestUnsettledCharges 核对补查取数：按账号只取 pending 与 processing 且按创建
// 时间排序，limit 小于 1 时返回空；全局补查只取创建早于宽限期且仍有归属的行，
// 时间参数为零值时直接报错。
func TestUnsettledCharges(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "unsettled@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	now := time.Now().UTC()
	seed := func(id, userID string, status string, created time.Time) {
		t.Helper()
		var user any
		if userID != "" {
			user = userID
		}
		if _, err := st.pool.Exec(ctx, `INSERT INTO nowpay_charge
			(id, user_id, day, points, cost_micro_yuan, status, created_at, updated_at)
			VALUES ($1, $2, '2026-12-15', 1, 2000, $3, $4, $4)`,
			id, user, status, created); err != nil {
			t.Fatalf("seed %s: %v", id, err)
		}
	}
	seed("old-pending", "u1", "pending", now.Add(-2*time.Hour))
	seed("old-processing", "u1", "processing", now.Add(-90*time.Minute))
	seed("new-pending", "u1", "pending", now)
	seed("old-succeeded", "u1", "succeeded", now.Add(-2*time.Hour))
	seed("old-failed", "u1", "failed", now.Add(-2*time.Hour))
	seed("old-abandoned", "u1", "abandoned", now.Add(-2*time.Hour))
	seed("orphan", "", "pending", now.Add(-3*time.Hour))

	charges, err := st.Unsettled(ctx, "u1", 10)
	if err != nil || len(charges) != 3 {
		t.Fatalf("账号补查应取三行未终结流水：%+v %v", charges, err)
	}
	if charges[0].ID != "old-pending" || charges[1].ID != "old-processing" || charges[2].ID != "new-pending" {
		t.Fatalf("应按创建时间排序：%+v", charges)
	}
	if charges[0].UserID != "u1" || charges[0].Day != "2026-12-15" || charges[0].Points != 1 || charges[0].CostMicroYuan != 2000 {
		t.Fatalf("流水字段应原样读出：%+v", charges[0])
	}
	if charges, err = st.Unsettled(ctx, "u1", 0); err != nil || charges != nil {
		t.Fatalf("limit 小于 1 时应返回空：%+v %v", charges, err)
	}

	// 全局补查：创建早于宽限期、仍有归属、未终结的行；删号留下的无归属行留给清理。
	before := now.Add(-time.Hour)
	globals, err := st.UnsettledGlobal(ctx, before, 10)
	if err != nil || len(globals) != 2 {
		t.Fatalf("全局补查应取两行：%+v %v", globals, err)
	}
	for _, charge := range globals {
		if charge.ID == "orphan" || charge.ID == "new-pending" {
			t.Fatalf("不该取无归属或未到宽限期的流水：%+v", globals)
		}
	}
	if globals, err = st.UnsettledGlobal(ctx, before, 0); err != nil || globals != nil {
		t.Fatalf("全局补查 limit 小于 1 时也应返回空：%+v %v", globals, err)
	}
	if _, err := st.UnsettledGlobal(ctx, time.Time{}, 10); err == nil {
		t.Fatal("宽限期为零值时应报错")
	}
}

// TestChargeRetentionCleanup 核对核销流水的保留期清理：终态且更新早于截止时间
// 的流水删除，pending 与 processing 不删；没有归属的未终结流水按创建时间清掉；
// 购买入口按有效期清掉；limit 小于 1 时一批都不删。
func TestChargeRetentionCleanup(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "cleanup@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	now := time.Now().UTC()
	seed := func(id, userID, status string, created, updated time.Time) {
		t.Helper()
		var user any
		if userID != "" {
			user = userID
		}
		if _, err := st.pool.Exec(ctx, `INSERT INTO nowpay_charge
			(id, user_id, day, points, cost_micro_yuan, status, created_at, updated_at)
			VALUES ($1, $2, '2026-12-15', 1, 2000, $3, $4, $5)`,
			id, user, status, created, updated); err != nil {
			t.Fatalf("seed %s: %v", id, err)
		}
	}
	seed("terminal-old", "u1", "succeeded", now.Add(-48*time.Hour), now.Add(-48*time.Hour))
	seed("terminal-old-abandoned", "u1", "abandoned", now.Add(-48*time.Hour), now.Add(-48*time.Hour))
	seed("terminal-fresh", "u1", "failed", now.Add(-time.Minute), now.Add(-time.Minute))
	seed("still-pending", "u1", "pending", now.Add(-48*time.Hour), now.Add(-48*time.Hour))
	seed("orphan-pending", "", "pending", now.Add(-72*time.Hour), now.Add(-72*time.Hour))
	seed("orphan-fresh", "", "pending", now, now)

	cutoff := now.Add(-time.Hour)
	if n, err := st.DeleteTerminalCharges(ctx, cutoff, 0); err != nil || n != 0 {
		t.Fatalf("limit 小于 1 时不应删除：n=%d err=%v", n, err)
	}
	n, err := st.DeleteTerminalCharges(ctx, cutoff, 10)
	if err != nil || n != 2 {
		t.Fatalf("应删除两行旧的终态流水：n=%d err=%v", n, err)
	}
	count := func(id string) int {
		t.Helper()
		var got int
		if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM nowpay_charge WHERE id = $1`, id).Scan(&got); err != nil {
			t.Fatalf("count %s: %v", id, err)
		}
		return got
	}
	if count("terminal-fresh") != 1 || count("still-pending") != 1 || count("orphan-pending") != 1 {
		t.Fatal("保留期内终态、pending 与无归属流水都不该被终态清理删掉")
	}

	if n, err := st.DeleteOrphanCharges(ctx, cutoff, 0); err != nil || n != 0 {
		t.Fatalf("无归属清理 limit 小于 1 时不应删除：n=%d err=%v", n, err)
	}
	if n, err = st.DeleteOrphanCharges(ctx, cutoff, 10); err != nil || n != 1 {
		t.Fatalf("应删除一条过期的无归属流水：n=%d err=%v", n, err)
	}
	if count("orphan-pending") != 0 || count("orphan-fresh") != 1 {
		t.Fatal("只应删除超过截止时间的无归属流水")
	}

	for _, purchase := range []struct {
		id      string
		expires time.Time
	}{
		{"expired", now.Add(-time.Hour)},
		{"live", now.Add(time.Hour)},
	} {
		if _, err := st.pool.Exec(ctx,
			`INSERT INTO nowpay_purchase (out_request_no, client_request_no, user_id, expires_at) VALUES ($1, $1, 'u1', $2)`,
			purchase.id, purchase.expires); err != nil {
			t.Fatalf("seed purchase %s: %v", purchase.id, err)
		}
	}
	if n, err := st.DeleteExpiredPurchases(ctx, now, 0); err != nil || n != 0 {
		t.Fatalf("购买入口清理 limit 小于 1 时不应删除：n=%d err=%v", n, err)
	}
	if n, err = st.DeleteExpiredPurchases(ctx, now, 10); err != nil || n != 1 {
		t.Fatalf("应删除一个过期购买入口：n=%d err=%v", n, err)
	}
	var purchases int
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM nowpay_purchase`).Scan(&purchases); err != nil || purchases != 1 {
		t.Fatalf("有效期内的购买入口应保留：%d %v", purchases, err)
	}
	if _, err := st.DeleteExpiredPurchases(ctx, time.Time{}, 10); err == nil {
		t.Fatal("截止时间为零值时应报错")
	}
	if _, err := st.DeleteTerminalCharges(ctx, time.Time{}, 10); err == nil {
		t.Fatal("终态清理的截止时间为零值时应报错")
	}
	if _, err := st.DeleteOrphanCharges(ctx, time.Time{}, 10); err == nil {
		t.Fatal("无归属清理的截止时间为零值时应报错")
	}
}
