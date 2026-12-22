package pg

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
)

// TestCreateSessionPasswordGuard 核对登录建会话时的密码摘要核对：调用方核对过的
// 摘要与库里不一致时拒绝建会话，密码在这期间被重设过的那次登录不会留下会话；
// 需要升级摘要时在同一个事务里换掉账号的密码摘要。
func TestCreateSessionPasswordGuard(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	now := time.Now().UTC().Truncate(time.Microsecond)
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "hash-old"}, "guard@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	sessions := func() int {
		t.Helper()
		var n int
		if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM session WHERE user_id = 'u1'`).Scan(&n); err != nil {
			t.Fatalf("count sessions: %v", err)
		}
		return n
	}
	session := func(id string) auth.Session {
		return auth.Session{
			ID: id, UserID: "u1", DeviceName: "手机",
			AccessHash: id + "-access", RefreshHash: id + "-refresh",
			AccessExpires: now.Add(time.Hour), RefreshExpires: now.Add(24 * time.Hour),
		}
	}

	// 调用方核对过的摘要与库里不同：拒绝且不建会话。
	if err := st.CreateSession(ctx, session("s1"), 20, "hash-something-else"); !errors.Is(err, auth.ErrInvalidCredentials) {
		t.Fatalf("摘要不一致应返回 ErrInvalidCredentials：%v", err)
	}
	if sessions() != 0 {
		t.Fatalf("被拒绝的登录不应留下会话：%d", sessions())
	}
	// 要升级摘要但没有核对过的摘要：拒绝，账号密码与已有会话都不动。
	upgrade := session("s2")
	upgrade.PasswordUpgrade = "hash-new"
	if err := st.CreateSession(ctx, upgrade, 20, ""); !errors.Is(err, auth.ErrInvalidCredentials) {
		t.Fatalf("没有核对摘要时不应升级密码：%v", err)
	}
	if got, err := st.UserByID(ctx, "u1"); err != nil || got.PasswordHash != "hash-old" {
		t.Fatalf("失败的登录不应改密码：%+v %v", got, err)
	}
	if sessions() != 0 {
		t.Fatalf("被拒绝的登录不应留下会话：%d", sessions())
	}

	// 摘要对得上并带升级：建会话并换掉密码摘要。
	upgrade = session("s3")
	upgrade.PasswordUpgrade = "hash-new"
	if err := st.CreateSession(ctx, upgrade, 20, "hash-old"); err != nil {
		t.Fatalf("摘要一致时应建会话：%v", err)
	}
	if got, err := st.UserByID(ctx, "u1"); err != nil || got.PasswordHash != "hash-new" {
		t.Fatalf("密码摘要应升级：%+v %v", got, err)
	}
	got, err := st.SessionByAccessHash(ctx, "s3-access")
	if err != nil || got.ID != "s3" || got.UserID != "u1" || got.DeviceName != "手机" {
		t.Fatalf("会话应可读回：%+v %v", got, err)
	}

	// 上限小于 1 按 1 处理：之前那条会话被挤掉，只留最新的。
	if err := st.CreateSession(ctx, session("s4"), 0, ""); err != nil {
		t.Fatalf("上限为 0 时应按 1 处理：%v", err)
	}
	if sessions() != 1 {
		t.Fatalf("上限为 1 时应只留一条会话：%d", sessions())
	}
	if _, err := st.SessionByAccessHash(ctx, "s3-access"); !errors.Is(err, auth.ErrNotFound) {
		t.Fatalf("旧会话应被挤掉：%v", err)
	}

	// 账号不存在：返回 ErrNotFound；有效期为零值：直接报错。
	if err := st.CreateSession(ctx, auth.Session{
		ID: "s5", UserID: "ghost", AccessHash: "a5", RefreshHash: "r5",
		AccessExpires: now.Add(time.Hour), RefreshExpires: now.Add(time.Hour),
	}, 20, ""); !errors.Is(err, auth.ErrNotFound) {
		t.Fatalf("账号不存在应返回 ErrNotFound：%v", err)
	}
	if err := st.CreateSession(ctx, auth.Session{
		ID: "s6", UserID: "u1", AccessHash: "a6", RefreshHash: "r6",
		RefreshExpires: now.Add(time.Hour),
	}, 20, ""); err == nil {
		t.Fatal("访问令牌有效期为零值时应报错")
	}
}
