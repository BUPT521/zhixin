package auth

import (
	"context"
	"errors"
	"sync"
	"testing"
	"time"
)

// TestLoginWithCodeFlow 走一遍验证码登录：发码、错码、正确码登录、验证码作废与
// 重新发码之后再次登录。
func TestLoginWithCodeFlow(t *testing.T) {
	ctx := context.Background()
	s, c, m := newCodeService(t)
	if _, err := s.signUp(ctx, "student@example.com", "password1", "old-device"); err != nil {
		t.Fatal(err)
	}

	if err := s.RequestLoginVerification(ctx, "nobody@example.com"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("未注册的邮箱发登录验证码：%v", err)
	}
	if len(m.sent) != 0 {
		t.Fatalf("未注册的邮箱不应收到邮件：%+v", m.sent)
	}
	// 邮箱格式不对时不发信，也不查账号。
	if err := s.RequestLoginVerification(ctx, "not-an-email"); !errors.Is(err, ErrInvalidInput) {
		t.Fatalf("格式不对的登录方式：%v", err)
	}

	if err := s.RequestLoginVerification(ctx, "student@example.com"); err != nil {
		t.Fatal(err)
	}
	if len(m.sent) != 1 || m.sent[0].To != "student@example.com" {
		t.Fatalf("sent %+v", m.sent)
	}
	// 冷却期内重发被拒绝，第一枚验证码仍然可用。
	if err := s.RequestLoginVerification(ctx, "student@example.com"); !errors.Is(err, ErrCodeTooSoon) {
		t.Fatalf("第二次发码：%v", err)
	}
	code := m.lastCode(t)

	if _, err := s.LoginWithCode(ctx, "student@example.com", "000000", "device"); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("错误验证码：%v", err)
	}
	if _, err := s.LoginWithCode(ctx, "nobody@example.com", code, "device"); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("账号不存在时应按验证码错误结束：%v", err)
	}
	tok, err := s.LoginWithCode(ctx, "student@example.com", code, "device")
	if err != nil {
		t.Fatal(err)
	}
	p, err := s.Authenticate(ctx, tok.AccessToken)
	if err != nil || !p.ContactVerified {
		t.Fatalf("验证码登录之后的会话：%v %+v", err, p)
	}
	// 验证码用过即作废，同一枚不能给另一台设备再登录一次。
	if _, err := s.LoginWithCode(ctx, "student@example.com", code, "second-device"); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("同一枚验证码再次登录：%v", err)
	}

	// 冷却结束之后重新发码，用新的验证码可以再登录一台设备。
	c.t = c.t.Add(2 * time.Minute)
	if err := s.RequestLoginVerification(ctx, "student@example.com"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.LoginWithCode(ctx, "student@example.com", m.lastCode(t), "third-device"); err != nil {
		t.Fatal(err)
	}
}

func TestUnverifiedIdentityRequiresRecovery(t *testing.T) {
	ctx := t.Context()
	s, _, m := newCodeService(t)
	const email = "old@example.com"
	old, err := s.signUpUnverified(ctx, email, "password1", "")
	if err != nil {
		t.Fatal(err)
	}
	if err := s.RequestLoginVerification(ctx, email); err != nil {
		t.Fatal(err)
	}
	if _, err := s.LoginWithCode(ctx, email, m.lastCode(t), "device"); !errors.Is(err, ErrContactUnverified) {
		t.Fatalf("unverified login: %v", err)
	}
	p, err := s.Authenticate(ctx, old.AccessToken)
	if err != nil || p.ContactVerified {
		t.Fatalf("unexpected promotion: %v", err)
	}
	_, secret, err := s.CreateAPIKey(ctx, p, "unverified")
	if err != nil {
		t.Fatal(err)
	}
	if err := s.RequestPasswordReset(ctx, email); err != nil {
		t.Fatal(err)
	}
	if err := s.ResetPassword(ctx, email, m.lastCode(t), "new-password1"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Authenticate(ctx, old.AccessToken); !errors.Is(err, ErrInvalidToken) {
		t.Fatalf("unverified session: %v", err)
	}
	if _, err := s.AuthenticateAPIKey(ctx, secret); !errors.Is(err, ErrInvalidToken) {
		t.Fatalf("unverified key: %v", err)
	}
	if _, err := s.Login(ctx, email, "password1", ""); !errors.Is(err, ErrInvalidCredentials) {
		t.Fatalf("unverified password: %v", err)
	}
}

// TestLoginWithCodeAttemptLimit 核对输错次数用完之后的验证码被删掉，正确的那一枚
// 也不再能登录；重新发码可以恢复。
func TestLoginWithCodeAttemptLimit(t *testing.T) {
	ctx := context.Background()
	s, c, m := newCodeService(t)
	if _, err := s.signUp(ctx, "student@example.com", "password1", ""); err != nil {
		t.Fatal(err)
	}
	if err := s.RequestLoginVerification(ctx, "student@example.com"); err != nil {
		t.Fatal(err)
	}
	code := m.lastCode(t)
	for i := 0; i <= maxCodeAttempts; i++ {
		if _, err := s.LoginWithCode(ctx, "student@example.com", "000000", "device"); !errors.Is(err, ErrInvalidCode) {
			t.Fatalf("第 %d 次输错：%v", i+1, err)
		}
	}
	if _, err := s.LoginWithCode(ctx, "student@example.com", code, "device"); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("次数用完之后正确验证码也不应登录：%v", err)
	}
	c.t = c.t.Add(2 * time.Minute)
	if err := s.RequestLoginVerification(ctx, "student@example.com"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.LoginWithCode(ctx, "student@example.com", m.lastCode(t), "device"); err != nil {
		t.Fatal(err)
	}
}

// TestLoginCodeAndOtherCodesCoexist 核对三种用途的验证码各占一行：注册或找回密码
// 发出的验证码不能被拿来登录，登录验证码也不会顶掉另外两种。
func TestLoginCodeAndOtherCodesCoexist(t *testing.T) {
	ctx := context.Background()
	s, _, m := newCodeService(t)
	if _, err := s.signUp(ctx, "student@example.com", "password1", ""); err != nil {
		t.Fatal(err)
	}
	if err := s.RequestLoginVerification(ctx, "student@example.com"); err != nil {
		t.Fatal(err)
	}
	loginCode := m.lastCode(t)

	// 再发一枚找回密码的验证码：它覆盖的是 reset_password 那一行，不影响登录。
	if err := s.RequestPasswordReset(ctx, "student@example.com"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.LoginWithCode(ctx, "student@example.com", m.lastCode(t), "device"); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("重设密码的验证码不应能登录：%v", err)
	}
	if _, err := s.LoginWithCode(ctx, "student@example.com", loginCode, "device"); err != nil {
		t.Fatalf("登录验证码应仍然可用：%v", err)
	}
}

// TestLoginWithCodeExpired 核对过期的登录验证码不能换会话，那一行已经被校验
// 删掉；冷却结束之后重新发码可以恢复登录。
func TestLoginWithCodeExpired(t *testing.T) {
	ctx := context.Background()
	s, c, m := newCodeService(t)
	if _, err := s.signUp(ctx, "student@example.com", "password1", ""); err != nil {
		t.Fatal(err)
	}
	if err := s.RequestLoginVerification(ctx, "student@example.com"); err != nil {
		t.Fatal(err)
	}
	code := m.lastCode(t)

	// 超过十分钟的有效期：登录按验证码无效结束，库里那一行随校验删掉。
	c.t = c.t.Add(11 * time.Minute)
	if _, err := s.LoginWithCode(ctx, "student@example.com", code, "device"); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("过期验证码登录：%v", err)
	}
	if _, err := s.store.Code(ctx, PurposeLogin, KindEmail, "student@example.com"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("过期验证码应被删掉：%v", err)
	}

	// 冷却已经结束，重新发码之后用新的那一枚可以登录。
	if err := s.RequestLoginVerification(ctx, "student@example.com"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.LoginWithCode(ctx, "student@example.com", m.lastCode(t), "device"); err != nil {
		t.Fatalf("重新发码后应能登录：%v", err)
	}
}

// consumeBetweenReadAndCount 模拟另一个请求在“读到验证码”与“记一次输错”之间把
// 这一枚消费掉：Code 照常返回，下一次 IncrementCodeAttempts 先删掉那一枚再计数，
// 于是计数那一步拿到 ErrNotFound。真实的并发提交会在两步之间出现同样的中间状态。
type consumeBetweenReadAndCount struct{ Store }

func (s consumeBetweenReadAndCount) IncrementCodeAttempts(ctx context.Context, purpose, kind, identifier, expectedHash string) (int, error) {
	if err := s.Store.DeleteCode(ctx, purpose, kind, identifier, expectedHash); err != nil {
		return 0, err
	}
	return s.Store.IncrementCodeAttempts(ctx, purpose, kind, identifier, expectedHash)
}

// TestLoginWithCodeConsumedBetweenReadAndCount 守住读验证码与记输错之间被并发
// 消费的窗口：这一枚已经不在库里时，这一次登录按无效验证码结束，不能把存储层的
// ErrNotFound 冒成服务端故障。
func TestLoginWithCodeConsumedBetweenReadAndCount(t *testing.T) {
	ctx := context.Background()
	c := &clock{t: time.Date(2026, 11, 14, 9, 0, 0, 0, time.UTC)}
	s := NewService(consumeBetweenReadAndCount{OpenTestStore(t)}, time.Hour, 30*24*time.Hour)
	s.now = c.now
	m := &fakeMailer{}
	s.ConfigureCodes(NewSenders(m), []byte("test-secret"), 10*time.Minute, time.Minute)
	if _, err := s.signUp(ctx, "student@example.com", "password1", ""); err != nil {
		t.Fatal(err)
	}
	if err := s.RequestLoginVerification(ctx, "student@example.com"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.LoginWithCode(ctx, "student@example.com", m.lastCode(t), "device"); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("被并发消费的验证码应按无效结束，得到 %v", err)
	}
}

// TestLoginWithCodeConcurrentSingleUse 核对同一枚登录验证码被两个请求并发提交时
// 只有一个能换到会话：条件消费让后到的请求按无效验证码结束。
func TestLoginWithCodeConcurrentSingleUse(t *testing.T) {
	ctx := context.Background()
	s, _, m := newCodeService(t)
	if _, err := s.signUp(ctx, "student@example.com", "password1", ""); err != nil {
		t.Fatal(err)
	}
	if err := s.RequestLoginVerification(ctx, "student@example.com"); err != nil {
		t.Fatal(err)
	}
	code := m.lastCode(t)

	const attempts = 2
	var wg sync.WaitGroup
	results := make(chan error, attempts)
	for i := 0; i < attempts; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, err := s.LoginWithCode(ctx, "student@example.com", code, "device")
			results <- err
		}()
	}
	wg.Wait()
	close(results)

	succeeded := 0
	for err := range results {
		switch {
		case err == nil:
			succeeded++
		case !errors.Is(err, ErrInvalidCode):
			t.Fatalf("失败的请求应按无效验证码结束，得到 %v", err)
		}
	}
	if succeeded != 1 {
		t.Fatalf("同一枚验证码应只有一个请求成功，实际 %d", succeeded)
	}
}
