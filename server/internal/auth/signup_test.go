package auth

import (
	"context"
	"testing"
)

// signUp 直接写入一个已验证的账号并签出令牌，形状与注册需要验证码之前的 Register
// 一致，供不关心注册验证码流程的用例使用。注册接口本身的行为（先发码、验证通过才
// 建账号）由注册的用例覆盖，其余用例只关心登录之后的会话、密钥与刷新。
func (s *Service) signUp(ctx context.Context, rawIdentifier, password, device string) (Tokens, error) {
	return s.createTestAccount(ctx, rawIdentifier, password, device, true)
}

// signUpUnverified 写入一个还没有确认邮箱的账号并签出令牌，供确认登录方式与找回
// 密码的用例使用：新注册的账号创建时就已经确认过邮箱，这里覆盖的是旧账号的状态。
func (s *Service) signUpUnverified(ctx context.Context, rawIdentifier, password, device string) (Tokens, error) {
	return s.createTestAccount(ctx, rawIdentifier, password, device, false)
}

func (s *Service) createTestAccount(ctx context.Context, rawIdentifier, password, device string, verified bool) (Tokens, error) {
	kind, identifier, err := signInIdentifier(rawIdentifier)
	if err != nil {
		return Tokens{}, err
	}
	if err := checkPassword(password); err != nil {
		return Tokens{}, err
	}
	hash, err := HashPassword(password)
	if err != nil {
		return Tokens{}, err
	}
	now := s.now()
	u := User{ID: newID(), PasswordHash: hash, CreatedAt: now}
	ident := Identity{
		ID: newID(), UserID: u.ID, Kind: kind, Identifier: identifier, CreatedAt: now,
	}
	if verified {
		ident.VerifiedAt = now
	}
	if err := s.store.CreateAccount(ctx, u, ident); err != nil {
		return Tokens{}, err
	}
	return s.issue(ctx, u.ID, device, hash)
}

// signUpVerified 是 signUp 的用例版：失败直接结束用例。
func signUpVerified(t *testing.T, s *Service, email, password string) Tokens {
	t.Helper()
	tok, err := s.signUp(context.Background(), email, password, "")
	if err != nil {
		t.Fatalf("sign up %s: %v", email, err)
	}
	return tok
}

// registerWithCode 走一遍真实的注册流程：先向邮箱发注册验证码，再用邮件里的
// 验证码注册；返回注册之后签出的令牌。
func registerWithCode(t *testing.T, s *Service, m *fakeMailer, email, password, device string) Tokens {
	t.Helper()
	ctx := context.Background()
	if err := s.RequestRegisterVerification(ctx, email); err != nil {
		t.Fatalf("request register code for %s: %v", email, err)
	}
	tok, err := s.Register(ctx, email, password, m.lastCode(t), device)
	if err != nil {
		t.Fatalf("register %s: %v", email, err)
	}
	return tok
}
