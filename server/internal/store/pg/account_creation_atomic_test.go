package pg

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
)

// TestCreateAccountRollsBackOnTakenIdentifier 核对注册的原子性：登录方式撞上
// (kind, identifier) 唯一约束时返回 ErrIdentifierTaken，同一次事务里已经写入的
// 账号行一起回滚；账号编号撞车时按普通错误返回。
func TestCreateAccountRollsBackOnTakenIdentifier(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	first := auth.User{ID: "u1", PasswordHash: "h1"}
	if err := createAccount(ctx, st, first, "taken@b.cn"); err != nil {
		t.Fatalf("第一个账号：%v", err)
	}

	// 同一个邮箱再注册一个账号：拒绝，且新账号行不落地。
	second := auth.User{ID: "u2", PasswordHash: "h2"}
	err := createAccount(ctx, st, second, "taken@b.cn")
	if !errors.Is(err, auth.ErrIdentifierTaken) {
		t.Fatalf("登录方式已被占用应返回 ErrIdentifierTaken：%v", err)
	}
	if _, err := st.UserByID(ctx, "u2"); !errors.Is(err, auth.ErrNotFound) {
		t.Fatalf("失败注册的账号行应回滚：%v", err)
	}
	if got, err := st.UserByIdentifier(ctx, auth.KindEmail, "taken@b.cn"); err != nil || got.ID != "u1" {
		t.Fatalf("原账号的登录方式不应受影响：%+v %v", got, err)
	}

	// 编号撞车：普通错误，不是 ErrIdentifierTaken。
	err = st.CreateAccount(ctx, auth.User{ID: "u1", PasswordHash: "h3"}, auth.Identity{
		ID: "u1-other", UserID: "u1", Kind: auth.KindEmail, Identifier: "other@b.cn",
	})
	if err == nil || errors.Is(err, auth.ErrIdentifierTaken) {
		t.Fatalf("账号编号撞车应返回普通错误：%v", err)
	}
	if identities, err := st.Identities(ctx, "u1"); err != nil || len(identities) != 1 {
		t.Fatalf("撞车的注册不应追加登录方式：%+v %v", identities, err)
	}
}

// TestCreateAccountRecordsVerifiedAt 核对注册时已验证的登录方式：确认时间一并
// 写入，账号从创建起就满足“至少一种登录方式已验证”，未确认的账号则在
// PruneUnverified 的清理范围内。
func TestCreateAccountRecordsVerifiedAt(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	verifiedAt := time.Now().UTC().Truncate(time.Microsecond)
	if err := st.CreateAccount(ctx, auth.User{ID: "verified", PasswordHash: "h"}, auth.Identity{
		ID: "verified-email", UserID: "verified", Kind: auth.KindEmail,
		Identifier: "verified@b.cn", VerifiedAt: verifiedAt,
	}); err != nil {
		t.Fatalf("create verified: %v", err)
	}
	if err := st.CreateAccount(ctx, auth.User{ID: "pending", PasswordHash: "h"}, auth.Identity{
		ID: "pending-email", UserID: "pending", Kind: auth.KindEmail,
		Identifier: "pending@b.cn",
	}); err != nil {
		t.Fatalf("create pending: %v", err)
	}
	identity, err := st.IdentityByIdentifier(ctx, auth.KindEmail, "verified@b.cn")
	if err != nil || !identity.VerifiedAt.Equal(verifiedAt) {
		t.Fatalf("已验证的登录方式应带确认时间：%+v %v", identity, err)
	}
	pending, err := st.IdentityByIdentifier(ctx, auth.KindEmail, "pending@b.cn")
	if err != nil || !pending.VerifiedAt.IsZero() {
		t.Fatalf("未确认的登录方式没有确认时间：%+v %v", pending, err)
	}

	// 清理未确认账号：只删创建早于截止时间的那个。
	if _, err := st.pool.Exec(ctx, `UPDATE app_user SET created_at = now() - interval '40 days' WHERE id IN ('verified', 'pending')`); err != nil {
		t.Fatalf("backdate accounts: %v", err)
	}
	removed, err := st.PruneUnverified(ctx, time.Now().UTC().Add(-30*24*time.Hour))
	if err != nil || removed != 1 {
		t.Fatalf("只应清理一个未确认账号：removed=%d err=%v", removed, err)
	}
	if _, err := st.UserByID(ctx, "pending"); !errors.Is(err, auth.ErrNotFound) {
		t.Fatalf("未确认的账号应被清理：%v", err)
	}
	if _, err := st.UserByID(ctx, "verified"); err != nil {
		t.Fatalf("已验证的账号应保留：%v", err)
	}
}
