package auth

import (
	"context"
	"errors"
	"testing"
	"time"
)

func TestServiceRegisterErrorBranches(t *testing.T) {
	dbErr := errors.New("db failure")
	ctx := t.Context()

	s := NewService(&stubStore{
		userByIdentifier: func(context.Context, string, string) (User, error) { return User{}, dbErr },
	}, time.Hour, 24*time.Hour)
	if err := s.RequestRegisterVerification(ctx, "a@b.cn"); !errors.Is(err, dbErr) {
		t.Fatalf("RequestRegisterVerification db err = %v", err)
	}
	if _, err := s.Register(ctx, "a@b.cn", "password1", "123456", ""); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("Register without valid code = %v", err)
	}

	now := time.Date(2026, 11, 14, 9, 0, 0, 0, time.UTC)
	base := &stubStore{}
	s = NewService(base, time.Hour, 24*time.Hour)
	s.now = func() time.Time { return now }
	s.ConfigureCodes(NewSenders(&fakeMailer{}), []byte("sec"), 10*time.Minute, time.Minute)
	validCode := "123456"
	base.code = func(context.Context, string, string, string) (Code, error) {
		return Code{
			Purpose: PurposeVerifyContact, Kind: KindEmail, Identifier: "a@b.cn",
			CodeHash: s.hashCode(PurposeVerifyContact, KindEmail, "a@b.cn", newID(), validCode), ExpiresAt: now.Add(time.Minute),
		}, nil
	}
	base.incrementCodeAttempts = func(context.Context, string, string, string) (int, error) { return 1, nil }

	consumed := false
	base.consumeCode = func(context.Context, string, string, string, string, time.Time) (bool, error) {
		consumed = true
		return true, nil
	}
	s.SetPasswordBudget(64)
	if err := s.passwords.Acquire(ctx); err != nil {
		t.Fatal(err)
	}
	cctx, cancel := context.WithCancel(ctx)
	cancel()
	if _, err := s.Register(cctx, "a@b.cn", "password1", validCode, ""); !errors.Is(err, context.Canceled) {
		t.Fatalf("Register hashPassword err = %v", err)
	}
	s.passwords.Release()
	s.SetPasswordBudget(0)
	if consumed {
		t.Fatal("consumeCode must not run when hashPassword fails")
	}

	base.consumeCode = func(context.Context, string, string, string, string, time.Time) (bool, error) { return false, dbErr }
	if _, err := s.Register(ctx, "a@b.cn", "password1", validCode, ""); !errors.Is(err, dbErr) {
		t.Fatalf("Register consumeCode db err = %v", err)
	}
	base.consumeCode = func(context.Context, string, string, string, string, time.Time) (bool, error) { return false, nil }
	if _, err := s.Register(ctx, "a@b.cn", "password1", validCode, ""); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("Register consumeCode false err = %v", err)
	}
	base.consumeCode = func(context.Context, string, string, string, string, time.Time) (bool, error) { return true, nil }
	base.createAccount = func(context.Context, User, Identity) error { return dbErr }
	if _, err := s.Register(ctx, "a@b.cn", "password1", validCode, ""); !errors.Is(err, dbErr) {
		t.Fatalf("Register CreateAccount err = %v", err)
	}
}

func TestServiceLoginErrorBranches(t *testing.T) {
	ctx := t.Context()
	dbErr := errors.New("db failure")
	now := time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)

	st := &stubStore{
		userByIdentifier: func(context.Context, string, string) (User, error) { return User{}, dbErr },
	}
	s := NewService(st, time.Hour, 24*time.Hour)
	s.now = func() time.Time { return now }

	if _, err := s.Login(ctx, "a@b.cn", string(make([]byte, maxPasswordBytes+1)), ""); !errors.Is(err, ErrInvalidCredentials) {
		t.Fatalf("overlong password err = %v", err)
	}
	s.SetPasswordBudget(64)
	_ = s.passwords.Acquire(ctx)
	cctx, cancel := context.WithCancel(ctx)
	cancel()
	if _, err := s.Login(cctx, "not-an-email", "password1", ""); !errors.Is(err, ErrInvalidCredentials) {
		t.Fatalf("invalid identifier err = %v", err)
	}
	s.passwords.Release()
	s.SetPasswordBudget(0)

	if _, err := s.Login(ctx, "a@b.cn", "password1", ""); !errors.Is(err, dbErr) {
		t.Fatalf("UserByIdentifier db err = %v", err)
	}
}

func TestServiceLoginWithCodeErrorBranches(t *testing.T) {
	ctx := t.Context()
	dbErr := errors.New("db failure")
	now := time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)
	st := &stubStore{}
	s := NewService(st, time.Hour, 24*time.Hour)
	s.now = func() time.Time { return now }
	s.ConfigureCodes(NewSenders(&fakeMailer{}), []byte("sec"), 10*time.Minute, time.Minute)
	validCode := "654321"

	if _, err := s.LoginWithCode(ctx, "bad", validCode, ""); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("bad identifier err = %v", err)
	}
	st.code = func(context.Context, string, string, string) (Code, error) {
		return Code{
			Purpose: PurposeLogin, Kind: KindEmail, Identifier: "a@b.cn",
			CodeHash: s.hashCode(PurposeLogin, KindEmail, "a@b.cn", newID(), validCode), ExpiresAt: now.Add(time.Minute),
		}, nil
	}
	st.incrementCodeAttempts = func(context.Context, string, string, string) (int, error) { return 1, nil }
	st.userByIdentifier = func(context.Context, string, string) (User, error) { return User{}, dbErr }
	if _, err := s.LoginWithCode(ctx, "a@b.cn", validCode, ""); !errors.Is(err, dbErr) {
		t.Fatalf("UserByIdentifier db err = %v", err)
	}
	st.userByIdentifier = func(context.Context, string, string) (User, error) { return User{ID: "u1", PasswordHash: "h"}, nil }

	for _, tc := range []struct {
		name string
		prep func()
		want error
	}{
		{"consume_err", func() {
			st.consumeCode = func(context.Context, string, string, string, string, time.Time) (bool, error) { return false, dbErr }
		}, dbErr},
		{"consume_false", func() {
			st.consumeCode = func(context.Context, string, string, string, string, time.Time) (bool, error) { return false, nil }
		}, ErrInvalidCode},
		{"identity_not_found", func() {
			st.consumeCode = func(context.Context, string, string, string, string, time.Time) (bool, error) { return true, nil }
			st.identityByIdentifier = func(context.Context, string, string) (Identity, error) { return Identity{}, ErrNotFound }
		}, ErrInvalidCode},
		{"identity_db_err", func() {
			st.identityByIdentifier = func(context.Context, string, string) (Identity, error) { return Identity{}, dbErr }
		}, dbErr},
		{"unverified_identity_requires_recovery", func() {
			st.identityByIdentifier = func(context.Context, string, string) (Identity, error) { return Identity{ID: "i1", UserID: "u1"}, nil }
		}, ErrContactUnverified},
	} {
		t.Run(tc.name, func(t *testing.T) {
			tc.prep()
			if _, err := s.LoginWithCode(ctx, "a@b.cn", validCode, ""); !errors.Is(err, tc.want) {
				t.Fatalf("%s: got %v, want %v", tc.name, err, tc.want)
			}
		})
	}
}

func TestServiceRefreshAndReuseErrorBranches(t *testing.T) {
	ctx := t.Context()
	dbErr := errors.New("db failure")
	now := time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)
	st := &stubStore{}
	s := NewService(st, time.Hour, 24*time.Hour)
	s.now = func() time.Time { return now }

	st.sessionByRefreshHash = func(context.Context, string) (Session, error) { return Session{}, dbErr }
	if _, err := s.refresh(ctx, "tok", "r1", nil); !errors.Is(err, dbErr) {
		t.Fatalf("SessionByRefreshHash db err = %v", err)
	}
	st.sessionByRefreshHash = func(context.Context, string) (Session, error) {
		return Session{ID: "s1", UserID: "u1", RefreshExpires: now}, nil
	}
	if _, err := s.refresh(ctx, "tok", "r1", nil); !errors.Is(err, ErrInvalidToken) {
		t.Fatalf("expired refresh err = %v", err)
	}
	st.sessionByRefreshHash = func(context.Context, string) (Session, error) {
		return Session{ID: "s1", UserID: "u1", RefreshExpires: now.Add(time.Hour)}, nil
	}
	st.rotateSessionRecord = func(context.Context, string, string, string, string, time.Time, time.Time, RefreshUsed) error {
		return ErrInvalidToken
	}
	if _, err := s.refresh(ctx, "tok", "r1", nil); !errors.Is(err, ErrInvalidToken) {
		t.Fatalf("rotate CAS ErrInvalidToken = %v", err)
	}
	st.rotateSessionRecord = func(context.Context, string, string, string, string, time.Time, time.Time, RefreshUsed) error {
		return dbErr
	}
	if _, err := s.refresh(ctx, "tok", "r1", nil); !errors.Is(err, dbErr) {
		t.Fatalf("rotate db err = %v", err)
	}

	st.sessionByRefreshHash = func(context.Context, string) (Session, error) { return Session{}, ErrNotFound }
	st.usedRefresh = func(context.Context, string) (RefreshUsed, error) { return RefreshUsed{}, ErrNotFound }
	if _, err := s.refresh(ctx, "tok", "r1", nil); !errors.Is(err, ErrInvalidToken) {
		t.Fatalf("UsedRefresh ErrNotFound err = %v", err)
	}
	st.usedRefresh = func(context.Context, string) (RefreshUsed, error) { return RefreshUsed{}, dbErr }
	if _, err := s.refresh(ctx, "tok", "r1", nil); !errors.Is(err, dbErr) {
		t.Fatalf("UsedRefresh db err = %v", err)
	}
	st.usedRefresh = func(context.Context, string) (RefreshUsed, error) {
		return RefreshUsed{UserID: "u1", SessionID: "s1", RequestID: "r1", GraceUntil: now.Add(time.Minute)}, nil
	}
	st.revokeAllKeys = func(context.Context, string) (int64, error) { return 0, dbErr }
	if _, err := s.refresh(ctx, "tok", "different", nil); !errors.Is(err, dbErr) {
		t.Fatalf("reuse RevokeAllKeys err = %v", err)
	}
	st.revokeAllKeys = func(context.Context, string) (int64, error) { return 1, nil }
	st.deleteUserSessions = func(context.Context, string) error { return dbErr }
	if _, err := s.refresh(ctx, "tok", "different", nil); !errors.Is(err, dbErr) {
		t.Fatalf("reuse DeleteUserSessions err = %v", err)
	}
	if _, err := s.refresh(ctx, "tok", "r1", func(string) bool { return false }); !errors.Is(err, errRefreshLimited) {
		t.Fatalf("retry limited err = %v", err)
	}
}
