package pg

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
)

// TestPostgresRotateSessionAndRecordIsAtomic 核对 PostgreSQL 的原子轮换：轮换与
// 重放记录在同一个事务里提交；记录写不进去时轮换一并回滚，旧刷新摘要仍然可用。
func TestPostgresRotateSessionAndRecordIsAtomic(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	now := time.Now().UTC().Truncate(time.Microsecond)

	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "atomic@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	sess := auth.Session{
		ID: "s1", UserID: "u1", AccessHash: "ah1", RefreshHash: "rh1",
		AccessExpires: now.Add(time.Hour), RefreshExpires: now.Add(24 * time.Hour),
	}
	if err := st.CreateSession(ctx, sess, 20, ""); err != nil {
		t.Fatalf("session: %v", err)
	}

	used := auth.RefreshUsed{
		TokenHash: "rh1", SessionID: "s1", UserID: "u1", RequestID: "req-1",
		RotatedAt: now, GraceUntil: now.Add(time.Minute),
		ReplacedRefreshHash: "rh2",
	}
	if err := st.RotateSessionAndRecord(ctx, "s1", "rh1", "ah2", "rh2",
		now.Add(2*time.Hour), now.Add(48*time.Hour), used); err != nil {
		t.Fatalf("原子轮换: %v", err)
	}
	if _, err := st.SessionByRefreshHash(ctx, "rh2"); err != nil {
		t.Fatalf("轮换后的刷新摘要应能查到: %v", err)
	}
	got, err := st.UsedRefresh(ctx, "rh1")
	if err != nil || got.RequestID != "req-1" || got.ReplacedRefreshHash != "rh2" {
		t.Fatalf("重放记录应与轮换一起写入：%+v %v", got, err)
	}

	// 宽限期内的重试：客户端提交的 rh1 与当前会话 rh2 不同，存储把两条记录
	// 一起写进同一个事务，都指向这次发出的 rh5。
	retry := auth.RefreshUsed{
		TokenHash: "rh1", SessionID: "s1", UserID: "u1", RequestID: "req-1",
		RotatedAt: now, GraceUntil: now.Add(time.Minute),
		ReplacedRefreshHash: "rh5",
	}
	if err := st.RotateSessionAndRecord(ctx, "s1", "rh2", "ah5", "rh5",
		now.Add(3*time.Hour), now.Add(72*time.Hour), retry); err != nil {
		t.Fatalf("重试轮换: %v", err)
	}
	for _, hash := range []string{"rh1", "rh2"} {
		record, err := st.UsedRefresh(ctx, hash)
		if err != nil || record.ReplacedRefreshHash != "rh5" {
			t.Fatalf("%s 的记录应指向新令牌：%+v %v", hash, record, err)
		}
	}

	// 记录写不进去（会话外键指向不存在的会话）时整个事务回滚：会话仍是 rh5，
	// 新令牌 rh6 不存在，也不留下这条记录。
	bad := auth.RefreshUsed{
		TokenHash: "rh5", SessionID: "missing-session", UserID: "u1", RequestID: "req-2",
		RotatedAt: now, GraceUntil: now.Add(time.Minute),
		ReplacedRefreshHash: "rh6",
	}
	if err := st.RotateSessionAndRecord(ctx, "s1", "rh5", "ah6", "rh6",
		now.Add(4*time.Hour), now.Add(96*time.Hour), bad); err == nil {
		t.Fatal("记录写入失败时轮换应一并失败")
	}
	if _, err := st.SessionByRefreshHash(ctx, "rh5"); err != nil {
		t.Fatalf("记录写入失败之后会话应保持原样: %v", err)
	}
	if _, err := st.SessionByRefreshHash(ctx, "rh6"); !errors.Is(err, auth.ErrNotFound) {
		t.Fatalf("回滚之后新刷新摘要不应存在，得到 %v", err)
	}
	if _, err := st.UsedRefresh(ctx, "rh5"); !errors.Is(err, auth.ErrNotFound) {
		t.Fatalf("回滚之后不应留下重放记录，得到 %v", err)
	}

	// CAS 失败返回 ErrInvalidToken，且不写记录。
	stale := auth.RefreshUsed{
		TokenHash: "rh-old", SessionID: "s1", UserID: "u1", RequestID: "req-3",
		RotatedAt: now, GraceUntil: now.Add(time.Minute),
		ReplacedRefreshHash: "rh7",
	}
	if err := st.RotateSessionAndRecord(ctx, "s1", "rh-old", "ah7", "rh7",
		now.Add(5*time.Hour), now.Add(120*time.Hour), stale); !errors.Is(err, auth.ErrInvalidToken) {
		t.Fatalf("旧摘要轮换应返回 ErrInvalidToken，得到 %v", err)
	}
	if _, err := st.UsedRefresh(ctx, "rh-old"); !errors.Is(err, auth.ErrNotFound) {
		t.Fatalf("CAS 失败时不应写重放记录，得到 %v", err)
	}
}
