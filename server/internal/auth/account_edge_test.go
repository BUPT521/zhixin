package auth

import (
	"context"
	"errors"
	"sync/atomic"
	"testing"
	"time"
)

// sessionRefused 让写会话这一步按“账号行已经不在了”失败，模拟登录核对凭据与
// 写会话之间账号被删掉（另一台设备删号或管理后台注销）的时序。refuse 打开之前
// 照常写会话，用例可以先用 signUp 建好账号。
type sessionRefused struct {
	*MemoryStore
	refuse atomic.Bool
}

func (s *sessionRefused) CreateSession(ctx context.Context, sess Session, maxPerUser int, expectedPasswordHash string) error {
	if s.refuse.Load() {
		return ErrNotFound
	}
	return s.MemoryStore.CreateSession(ctx, sess, maxPerUser, expectedPasswordHash)
}

// TestLoginWhenAccountDeletedBeforeSession 核对账号在核对密码之后、写会话之前被
// 删掉时按凭据错误结束。PostgreSQL 的 CreateSession 在这里回 ErrNotFound，原样
// 上抛会让登录接口回 500，客户端看到的是服务端故障而不是“邮箱或密码不正确”。
func TestLoginWhenAccountDeletedBeforeSession(t *testing.T) {
	ctx := context.Background()
	st := &sessionRefused{MemoryStore: NewMemoryStore()}
	s := NewService(st, time.Hour, 24*time.Hour)
	if _, err := s.signUp(ctx, "student@example.com", "password1", ""); err != nil {
		t.Fatal(err)
	}
	st.refuse.Store(true)
	if _, err := s.Login(ctx, "student@example.com", "password1", "device"); !errors.Is(err, ErrInvalidCredentials) {
		t.Fatalf("账号在建会话之前被删掉应按凭据错误结束，得到 %v", err)
	}
}

// TestLoginWithCodeWhenAccountDeletedBeforeSession 同一条时序在验证码登录上按
// 验证码无效结束，与内存实现“查不到账号”的答案一致。
func TestLoginWithCodeWhenAccountDeletedBeforeSession(t *testing.T) {
	ctx := context.Background()
	st := &sessionRefused{MemoryStore: NewMemoryStore()}
	s := NewService(st, time.Hour, 24*time.Hour)
	m := &fakeMailer{}
	s.ConfigureCodes(NewSenders(m), []byte("test-secret"), 10*time.Minute, time.Minute)
	if _, err := s.signUp(ctx, "student@example.com", "password1", ""); err != nil {
		t.Fatal(err)
	}
	if err := s.RequestLoginVerification(ctx, "student@example.com"); err != nil {
		t.Fatal(err)
	}
	st.refuse.Store(true)
	if _, err := s.LoginWithCode(ctx, "student@example.com", m.lastCode(t), "device"); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("账号在建会话之前被删掉应按验证码无效结束，得到 %v", err)
	}
}

// TestAccountAfterAccountDeleted 核对鉴权之后账号行消失时按令牌失效结束：客户端
// 据此清掉本地令牌重新登录，而不是显示服务端故障。
func TestAccountAfterAccountDeleted(t *testing.T) {
	ctx := context.Background()
	s, _ := newTestService()
	tok, err := s.signUp(ctx, "student@example.com", "password1", "")
	if err != nil {
		t.Fatal(err)
	}
	p, err := s.Authenticate(ctx, tok.AccessToken)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.store.DeleteUser(ctx, tok.UserID); err != nil {
		t.Fatal(err)
	}
	if _, _, err := s.Account(ctx, p); !errors.Is(err, ErrInvalidToken) {
		t.Fatalf("账号不存在时账号读取应按令牌失效结束，得到 %v", err)
	}
}

// TestMemoryIdentitiesForMissingAccount 守住两种存储的同一个答案：账号不存在时
// 登录方式列表为空。PostgreSQL 实现一直是空切片，内存实现原先回 ErrNotFound，
// 同一段调用在两个存储上给出不同结果。
func TestMemoryIdentitiesForMissingAccount(t *testing.T) {
	identities, err := NewMemoryStore().Identities(context.Background(), "nobody")
	if err != nil {
		t.Fatalf("账号不存在时应返回空列表，得到 %v", err)
	}
	if len(identities) != 0 {
		t.Fatalf("账号不存在时列表应为空，得到 %+v", identities)
	}
}

// TestDeleteAccountByIDEndsSessionsAndKeysBeforeCleanup 核对管理后台注销先结束
// 会话与模型代理密钥，再做按前缀的云端清理：清理可能持续数秒，这期间不应该再以
// 这个账号的身份读写云端数据。
func TestDeleteAccountByIDEndsSessionsAndKeysBeforeCleanup(t *testing.T) {
	ctx := context.Background()
	s, _ := newTestService()
	tok, err := s.signUp(ctx, "student@example.com", "password1", "")
	if err != nil {
		t.Fatal(err)
	}
	_, secret, err := s.CreateAPIKey(ctx, Principal{UserID: tok.UserID}, "脚本")
	if err != nil {
		t.Fatal(err)
	}
	cleaned := false
	s.SetAccountDataDeleter(func(ctx context.Context, userID string) error {
		cleaned = true
		if _, err := s.Authenticate(ctx, tok.AccessToken); !errors.Is(err, ErrInvalidToken) {
			t.Fatalf("清理期间会话应已失效，得到 %v", err)
		}
		if _, err := s.AuthenticateAPIKey(ctx, secret); err == nil {
			t.Fatal("清理期间模型代理密钥应已撤销")
		}
		return nil
	})
	if err := s.DeleteAccountByID(ctx, tok.UserID); err != nil {
		t.Fatal(err)
	}
	if !cleaned {
		t.Fatal("应当调用按账号的云端清理")
	}
	if _, err := s.store.UserByID(ctx, tok.UserID); !errors.Is(err, ErrNotFound) {
		t.Fatalf("账号行应当已经删除，得到 %v", err)
	}
}

// resendBetweenReadAndCount 在读完验证码、记这一次输错之前把这一枚换成新发的一枚，
// 模拟“确认登录方式”与“重新发码”并发。真实时序里两个请求各走一遍读写，
// 中间状态与这里的替换相同。
type resendBetweenReadAndCount struct {
	*MemoryStore
	replacement Code
}

func (s *resendBetweenReadAndCount) IncrementCodeAttempts(ctx context.Context, purpose, kind, identifier string) (int, error) {
	if err := s.MemoryStore.PutCode(ctx, s.replacement); err != nil {
		return 0, err
	}
	return s.MemoryStore.IncrementCodeAttempts(ctx, purpose, kind, identifier)
}

// TestConfirmIdentityVerificationUsesConditionalConsume 核对确认登录方式先条件
// 消费再确认：读完验证码之后被重新发码覆盖时，旧的验证码不能再确认成功，也不能
// 删掉用户刚收到的新那一枚。
func TestConfirmIdentityVerificationUsesConditionalConsume(t *testing.T) {
	ctx := context.Background()
	st := NewMemoryStore()
	s := NewService(st, time.Hour, 24*time.Hour)
	m := &fakeMailer{}
	s.ConfigureCodes(NewSenders(m), []byte("test-secret"), 10*time.Minute, time.Minute)
	tok, err := s.signUpUnverified(ctx, "old@example.com", "password1", "")
	if err != nil {
		t.Fatal(err)
	}
	p := Principal{UserID: tok.UserID}
	if err := s.RequestIdentityVerification(ctx, p, identityID(t, s, p)); err != nil {
		t.Fatal(err)
	}
	oldCode := m.lastCode(t)

	wrapped := &resendBetweenReadAndCount{MemoryStore: st}
	now := s.now()
	wrapped.replacement = Code{
		Purpose: PurposeVerifyContact, Kind: KindEmail, Identifier: "old@example.com",
		UserID: tok.UserID, CodeHash: s.hashCode(PurposeVerifyContact, KindEmail, "old@example.com", "222222"),
		ExpiresAt: now.Add(10 * time.Minute), CreatedAt: now,
	}
	s.store = wrapped

	if err := s.ConfirmIdentityVerification(ctx, p, identityID(t, s, p), oldCode); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("被重新发码覆盖之后旧验证码应按无效结束，得到 %v", err)
	}
	fresh, err := st.Code(ctx, PurposeVerifyContact, KindEmail, "old@example.com")
	if err != nil {
		t.Fatalf("刚发出的新验证码不应被删掉，得到 %v", err)
	}
	if fresh.CodeHash != wrapped.replacement.CodeHash {
		t.Fatal("库里应当仍是重新发出的那一枚")
	}
}
