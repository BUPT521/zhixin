package auth

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"
)

type clock struct{ t time.Time }

func (c *clock) now() time.Time { return c.t }

func newTestService(t *testing.T) (*Service, *clock) {
	c := &clock{t: time.Date(2026, 11, 14, 9, 0, 0, 0, time.UTC)}
	s := NewService(OpenTestStore(t), time.Hour, 30*24*time.Hour)
	s.now = c.now
	return s, c
}

func TestPasswordRoundTrip(t *testing.T) {
	h, err := HashPassword("correct horse")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(h, "$argon2id$v=19$") {
		t.Fatalf("hash format %q", h)
	}
	if ok, _ := VerifyPassword(h, "correct horse"); !ok {
		t.Fatal("right password rejected")
	}
	if ok, _ := VerifyPassword(h, "wrong horse"); ok {
		t.Fatal("wrong password accepted")
	}
	if _, err := VerifyPassword("$bcrypt$x", "x"); err == nil {
		t.Fatal("malformed hash accepted")
	}
}

func TestRegisterLoginAuthenticate(t *testing.T) {
	ctx := context.Background()
	s, _, m := newCodeService(t)

	reg := registerWithCode(t, s, m, " Student@Example.com ", "password1", "PLK110")
	// 邮箱已经登记过时，重复注册在验证码校验之前就被拒绝，答复与发码那一步一致。
	if _, err := s.Register(ctx, "student@example.com", "password2", "000000", ""); !errors.Is(err, ErrIdentifierTaken) {
		t.Fatalf("duplicate identifier: %v", err)
	}
	p, err := s.Authenticate(ctx, reg.AccessToken)
	if err != nil || p.UserID != reg.UserID || !p.ContactVerified {
		t.Fatalf("authenticate: %v %+v", err, p)
	}
	if _, err := s.Login(ctx, "student@example.com", "nope-nope", ""); !errors.Is(err, ErrInvalidCredentials) {
		t.Fatalf("wrong password: %v", err)
	}
	if _, err := s.Login(ctx, "nobody@example.com", "password1", ""); !errors.Is(err, ErrInvalidCredentials) {
		t.Fatalf("unknown identifier: %v", err)
	}
	if _, err := s.Login(ctx, "STUDENT@example.com", "password1", ""); err != nil {
		t.Fatalf("login: %v", err)
	}
}

// TestRegisterRequiresEmailCode 守住注册的第一步：没有发码、验证码不对都不写账号，
// 验证通过之后账号与已确认的邮箱登录方式一起写入，验证码用过即作废。
func TestRegisterRequiresEmailCode(t *testing.T) {
	ctx := context.Background()
	s, _, m := newCodeService(t)

	if _, err := s.Register(ctx, "student@example.com", "password1", "000000", ""); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("没有发码就注册应返回 ErrInvalidCode，得到 %v", err)
	}
	if _, err := s.store.UserByIdentifier(ctx, KindEmail, "student@example.com"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("验证码不对时不应写入账号：%v", err)
	}
	if err := s.RequestRegisterVerification(ctx, "student@example.com"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Register(ctx, "student@example.com", "password1", "000000", ""); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("验证码不对时应返回 ErrInvalidCode，得到 %v", err)
	}
	if _, err := s.store.UserByIdentifier(ctx, KindEmail, "student@example.com"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("验证码不对时不应写入账号：%v", err)
	}
	tok, err := s.Register(ctx, "student@example.com", "password1", m.lastCode(t), "")
	if err != nil {
		t.Fatalf("验证码正确时应注册成功：%v", err)
	}
	p, err := s.Authenticate(ctx, tok.AccessToken)
	if err != nil || !p.ContactVerified {
		t.Fatalf("注册出来的账号应已有确认过的登录方式：%v %+v", err, p)
	}
	// 验证码用过即作废，账号也只落地一份。
	if _, err := s.Register(ctx, "other@example.com", "password1", m.lastCode(t), ""); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("别人用过的验证码不能再注册：%v", err)
	}
	if err := s.RequestRegisterVerification(ctx, "student@example.com"); !errors.Is(err, ErrIdentifierTaken) {
		t.Fatalf("已经注册的邮箱不应再发码：%v", err)
	}
}

// TestRequestRegisterVerificationValidates 核对发码那一步就挡下格式不对与后缀不在
// 清单里的邮箱，不发信也不写验证码。
func TestRequestRegisterVerificationValidates(t *testing.T) {
	ctx := context.Background()
	s, _, m := newCodeService(t)
	s.SetRegisterEmailDomains([]string{"bupt.cn"})

	if err := s.RequestRegisterVerification(ctx, "not-an-email"); !errors.Is(err, ErrInvalidInput) {
		t.Fatalf("格式不对应返回 ErrInvalidInput，得到 %v", err)
	}
	if err := s.RequestRegisterVerification(ctx, "outsider@example.com"); !errors.Is(err, ErrEmailDomainNotAllowed) {
		t.Fatalf("后缀不在清单里应返回 ErrEmailDomainNotAllowed，得到 %v", err)
	}
	if len(m.sent) != 0 {
		t.Fatalf("被挡下的发码不应发信：%+v", m.sent)
	}
}

func TestRegisterValidates(t *testing.T) {
	s, _ := newTestService(t)
	for _, tc := range []struct{ identifier, pw string }{
		{"not-an-email", "password1"},
		{"Name <a@b.c>", "password1"},
		{"a@b.c", "short"},
		// 手机号与微信的识别已经留好，但登录入口还没有接，注册一律拒绝。
		{"+8613800138000", "password1"},
	} {
		if _, err := s.Register(context.Background(), tc.identifier, tc.pw, "000000", ""); !errors.Is(err, ErrInvalidInput) {
			t.Errorf("%q/%q: got %v", tc.identifier, tc.pw, err)
		}
	}
}

func TestRegisterRestrictsEmailDomains(t *testing.T) {
	ctx := context.Background()
	s, _, m := newCodeService(t)
	s.SetRegisterEmailDomains([]string{"bupt.cn"})

	for _, identifier := range []string{
		"outsider@example.com",
		"student@bupt.cn.example.com",
	} {
		if _, err := s.Register(ctx, identifier, "password1", "000000", ""); !errors.Is(err, ErrEmailDomainNotAllowed) {
			t.Fatalf("%q: got %v, want ErrEmailDomainNotAllowed", identifier, err)
		}
		// 被挡下的注册不写账号行，换一个合法后缀仍然可以注册。
		if _, err := s.store.UserByIdentifier(ctx, KindEmail, identifier); !errors.Is(err, ErrNotFound) {
			t.Fatalf("%q 被拒绝后不应写入账号：%v", identifier, err)
		}
	}
	registerWithCode(t, s, m, " Student@BUPT.cn ", "password1", "")

	// 限制只作用于注册：在收紧之前登记的其他邮箱仍然可以登录。
	old, _ := newTestService(t)
	if _, err := old.signUp(ctx, "old@example.com", "password1", ""); err != nil {
		t.Fatal(err)
	}
	old.SetRegisterEmailDomains([]string{"bupt.cn"})
	if _, err := old.Login(ctx, "old@example.com", "password1", ""); err != nil {
		t.Fatalf("已有账号登录不应受后缀限制：%v", err)
	}
}

func TestAccessTokenExpires(t *testing.T) {
	ctx := context.Background()
	s, c := newTestService(t)
	tok, _ := s.signUp(ctx, "a@b.cn", "password1", "")
	c.t = c.t.Add(time.Hour)
	if _, err := s.Authenticate(ctx, tok.AccessToken); !errors.Is(err, ErrInvalidToken) {
		t.Fatalf("expired access token accepted: %v", err)
	}
}

func TestRefreshRotates(t *testing.T) {
	ctx := context.Background()
	s, c := newTestService(t)
	first, _ := s.signUp(ctx, "a@b.cn", "password1", "")
	c.t = c.t.Add(2 * time.Hour)

	second, err := s.refresh(ctx, first.RefreshToken, "req-1", nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.Authenticate(ctx, second.AccessToken); err != nil {
		t.Fatal(err)
	}
	// 同一 request_id 在宽限期内再出现按重试处理，两次拿到的令牌都可继续用。
	retry, err := s.refresh(ctx, first.RefreshToken, "req-1", nil)
	if err != nil {
		t.Fatalf("同一客户端的重试应当成功: %v", err)
	}
	if _, err := s.Authenticate(ctx, retry.AccessToken); err != nil {
		t.Fatalf("重试返回的访问令牌应当可用: %v", err)
	}
	if _, err := s.refresh(ctx, retry.RefreshToken, "req-2", nil); err != nil {
		t.Fatalf("重试返回的刷新令牌应当可用: %v", err)
	}

	c.t = c.t.Add(31 * 24 * time.Hour)
	if _, err := s.refresh(ctx, first.RefreshToken, "req-3", nil); !errors.Is(err, ErrInvalidToken) {
		t.Fatal("expired refresh token accepted")
	}
}

func TestDeleteAccountRunsCleanupFirst(t *testing.T) {
	ctx := context.Background()
	s, _ := newTestService(t)
	tok, _ := s.signUp(ctx, "a@b.cn", "password1", "")
	p, _ := s.Authenticate(ctx, tok.AccessToken)

	// 密码不对直接回凭据错误，账号与清理都不动。
	if err := s.DeleteAccount(ctx, p, "wrong-password"); !errors.Is(err, ErrInvalidCredentials) {
		t.Fatalf("错密码应返回凭据错误，得到 %v", err)
	}
	if _, err := s.Authenticate(ctx, tok.AccessToken); err != nil {
		t.Fatal("密码错误的删号请求不应影响账号")
	}

	boom := errors.New("backup store down")
	s.SetAccountDataDeleter(func(context.Context, string) error { return boom })
	if err := s.DeleteAccount(ctx, p, "password1"); !errors.Is(err, boom) {
		t.Fatalf("got %v", err)
	}
	if _, err := s.Authenticate(ctx, tok.AccessToken); err != nil {
		t.Fatal("account must survive a failed cleanup so deletion can be retried")
	}

	s.deleteAccountData = nil
	var cleaned string
	s.SetAccountDataDeleter(func(_ context.Context, id string) error { cleaned = id; return nil })
	if err := s.DeleteAccount(ctx, p, "password1"); err != nil {
		t.Fatal(err)
	}
	if cleaned != p.UserID {
		t.Fatal("cleanup not called")
	}
	if _, err := s.Authenticate(ctx, tok.AccessToken); !errors.Is(err, ErrInvalidToken) {
		t.Fatal("session survived account deletion")
	}
}
