package pg

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
)

// TestAuthCodeConsume 核对验证码的条件删除：只有用途、登录方式、摘要都对上且
// 未过期才删到并返回 true；摘要对不上、已经过期或已经被用掉都返回 false 且不
// 动那一行；没有 user_id 的验证码读回空串。
func TestAuthCodeConsume(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	now := time.Now().UTC().Truncate(time.Microsecond)

	if err := st.PutCode(ctx, auth.Code{
		Purpose: auth.PurposeResetPassword, Kind: auth.KindEmail, Identifier: "anon@b.cn",
		CodeHash: "hash-anon", ExpiresAt: now.Add(10 * time.Minute), CreatedAt: now,
	}); err != nil {
		t.Fatalf("put anonymous code: %v", err)
	}
	code, err := st.Code(ctx, auth.PurposeResetPassword, auth.KindEmail, "anon@b.cn")
	if err != nil || code.UserID != "" || code.CodeHash != "hash-anon" {
		t.Fatalf("没有 user_id 的验证码应读回空串：%+v %v", code, err)
	}
	if !code.ExpiresAt.Equal(now.Add(10*time.Minute)) || !code.CreatedAt.Equal(now) {
		t.Fatalf("有效期与创建时间应原样读回：%+v", code)
	}

	// 摘要对不上：删不到，行还在。
	if used, err := st.ConsumeCode(ctx, auth.PurposeResetPassword, auth.KindEmail, "anon@b.cn", "wrong", now); err != nil || used {
		t.Fatalf("摘要不匹配不应删到：used=%v err=%v", used, err)
	}
	if _, err := st.Code(ctx, auth.PurposeResetPassword, auth.KindEmail, "anon@b.cn"); err != nil {
		t.Fatalf("删不到时验证码应保留：%v", err)
	}
	// 过期：条件里带有效期，同样删不到。
	if err := st.PutCode(ctx, auth.Code{
		Purpose: auth.PurposeLogin, Kind: auth.KindEmail, Identifier: "late@b.cn",
		CodeHash: "hash-late", ExpiresAt: now.Add(-time.Minute), CreatedAt: now.Add(-time.Hour),
	}); err != nil {
		t.Fatalf("put expired code: %v", err)
	}
	if used, err := st.ConsumeCode(ctx, auth.PurposeLogin, auth.KindEmail, "late@b.cn", "hash-late", now); err != nil || used {
		t.Fatalf("过期验证码不应删到：used=%v err=%v", used, err)
	}
	// 对上之后删到，第二次是 false。
	used, err := st.ConsumeCode(ctx, auth.PurposeResetPassword, auth.KindEmail, "anon@b.cn", "hash-anon", now)
	if err != nil || !used {
		t.Fatalf("条件全对上时应删到：used=%v err=%v", used, err)
	}
	if _, err := st.Code(ctx, auth.PurposeResetPassword, auth.KindEmail, "anon@b.cn"); !errors.Is(err, auth.ErrNotFound) {
		t.Fatalf("用掉之后应查不到：%v", err)
	}
	if used, err = st.ConsumeCode(ctx, auth.PurposeResetPassword, auth.KindEmail, "anon@b.cn", "hash-anon", now); err != nil || used {
		t.Fatalf("重复消费应为 false：used=%v err=%v", used, err)
	}
}

// TestAuthCodeAttemptsAndDelete 核对失败计数的读写：不存在的验证码返回
// auth.ErrNotFound，存在时从 1 开始累加；删除不存在的验证码不报错。
func TestAuthCodeAttemptsAndDelete(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	now := time.Now().UTC().Truncate(time.Microsecond)

	if _, err := st.IncrementCodeAttempts(ctx, auth.PurposeVerifyContact, auth.KindEmail, "absent@b.cn", "absent"); !errors.Is(err, auth.ErrNotFound) {
		t.Fatalf("不存在的验证码应返回 ErrNotFound，得到 %v", err)
	}
	if err := st.PutCode(ctx, auth.Code{
		Purpose: auth.PurposeVerifyContact, Kind: auth.KindEmail, Identifier: "retry@b.cn",
		CodeHash: "hash-retry", ExpiresAt: now.Add(10 * time.Minute), CreatedAt: now,
	}); err != nil {
		t.Fatalf("put code: %v", err)
	}
	for want := 1; want <= 3; want++ {
		attempts, err := st.IncrementCodeAttempts(ctx, auth.PurposeVerifyContact, auth.KindEmail, "retry@b.cn", "hash-retry")
		if err != nil || attempts != want {
			t.Fatalf("第 %d 次失败计数应为 %d：%d %v", want, want, attempts, err)
		}
	}
	if err := st.DeleteCode(ctx, auth.PurposeVerifyContact, auth.KindEmail, "retry@b.cn", "hash-retry"); err != nil {
		t.Fatalf("delete code: %v", err)
	}
	if _, err := st.Code(ctx, auth.PurposeVerifyContact, auth.KindEmail, "retry@b.cn"); !errors.Is(err, auth.ErrNotFound) {
		t.Fatalf("删除之后应查不到：%v", err)
	}
	if err := st.DeleteCode(ctx, auth.PurposeVerifyContact, auth.KindEmail, "retry@b.cn", "hash-retry"); err != nil {
		t.Fatalf("重复删除不应报错：%v", err)
	}
}
