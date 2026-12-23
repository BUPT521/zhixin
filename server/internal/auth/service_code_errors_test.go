package auth

import (
	"bytes"
	"context"
	"errors"
	"log/slog"
	"strings"
	"testing"
	"time"

	"golang.org/x/time/rate"

	"github.com/BUPT521/zhixin/server/internal/httpx"
)

func TestServiceAccountIdentityAndResetErrorBranches(t *testing.T) {
	ctx := t.Context()
	dbErr := errors.New("db failure")
	now := time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)
	st := &stubStore{}
	s := NewService(st, time.Hour, 24*time.Hour)
	s.now = func() time.Time { return now }

	st.userByID = func(context.Context, string) (User, error) { return User{}, dbErr }
	if _, _, err := s.Account(ctx, Principal{UserID: "u1"}); !errors.Is(err, dbErr) {
		t.Fatalf("Account UserByID db err = %v", err)
	}
	st.userByID = func(context.Context, string) (User, error) { return User{ID: "u1"}, nil }
	st.identities = func(context.Context, string) ([]Identity, error) { return nil, ErrNotFound }
	if _, _, err := s.Account(ctx, Principal{UserID: "u1"}); !errors.Is(err, ErrInvalidToken) {
		t.Fatalf("Account Identities ErrNotFound err = %v", err)
	}
	st.identities = func(context.Context, string) ([]Identity, error) { return nil, dbErr }
	if _, _, err := s.Account(ctx, Principal{UserID: "u1"}); !errors.Is(err, dbErr) {
		t.Fatalf("Account Identities db err = %v", err)
	}

	st.identity = func(context.Context, string, string) (Identity, error) { return Identity{}, dbErr }
	if err := s.ConfirmIdentityVerification(ctx, Principal{UserID: "u1"}, "i1", "123456"); !errors.Is(err, dbErr) {
		t.Fatalf("ConfirmIdentityVerification Identity err = %v", err)
	}
	s.ConfigureCodes(NewSenders(&fakeMailer{}), []byte("sec"), 10*time.Minute, time.Minute)
	st.identity = func(context.Context, string, string) (Identity, error) {
		return Identity{ID: "i1", Kind: KindEmail, Identifier: "a@b.cn"}, nil
	}
	st.code = func(context.Context, string, string, string) (Code, error) {
		return Code{
			Purpose: PurposeVerifyContact, Kind: KindEmail, Identifier: "a@b.cn",
			CodeHash: s.hashCode(PurposeVerifyContact, KindEmail, "a@b.cn", "123456"), ExpiresAt: now.Add(time.Minute),
		}, nil
	}
	st.incrementCodeAttempts = func(context.Context, string, string, string) (int, error) { return 1, nil }
	st.consumeCode = func(context.Context, string, string, string, string, time.Time) (bool, error) { return false, dbErr }
	if err := s.ConfirmIdentityVerification(ctx, Principal{UserID: "u1"}, "i1", "123456"); !errors.Is(err, dbErr) {
		t.Fatalf("ConfirmIdentityVerification consumeCode err = %v", err)
	}

	noMail := NewService(st, time.Hour, 24*time.Hour)
	if err := noMail.RequestPasswordReset(ctx, "bad"); !errors.Is(err, ErrInvalidInput) {
		t.Fatalf("RequestPasswordReset bad err = %v", err)
	}
	if err := noMail.RequestPasswordReset(ctx, "a@b.cn"); !errors.Is(err, ErrMailUnavailable) {
		t.Fatalf("RequestPasswordReset unconfigured err = %v", err)
	}
	st.userByIdentifier = func(context.Context, string, string) (User, error) { return User{}, dbErr }
	if err := s.RequestPasswordReset(ctx, "a@b.cn"); !errors.Is(err, dbErr) {
		t.Fatalf("RequestPasswordReset db err = %v", err)
	}
	if err := s.ResetPassword(ctx, "bad", "123456", "password1"); !errors.Is(err, ErrInvalidInput) {
		t.Fatalf("ResetPassword bad err = %v", err)
	}
	if err := s.ResetPassword(ctx, "a@b.cn", "123456", "short"); !errors.Is(err, ErrInvalidInput) {
		t.Fatalf("ResetPassword short err = %v", err)
	}
	st.identityByIdentifier = func(context.Context, string, string) (Identity, error) { return Identity{}, ErrNotFound }
	if err := s.ResetPassword(ctx, "a@b.cn", "123456", "password1"); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("ResetPassword missing identity err = %v", err)
	}
	st.identityByIdentifier = func(context.Context, string, string) (Identity, error) { return Identity{}, dbErr }
	if err := s.ResetPassword(ctx, "a@b.cn", "123456", "password1"); !errors.Is(err, dbErr) {
		t.Fatalf("ResetPassword identity db err = %v", err)
	}
	st.identityByIdentifier = func(context.Context, string, string) (Identity, error) {
		return Identity{ID: "i1", UserID: "u1", Kind: KindEmail, Identifier: "a@b.cn"}, nil
	}
	st.code = func(context.Context, string, string, string) (Code, error) {
		return Code{
			Purpose: PurposeResetPassword, Kind: KindEmail, Identifier: "a@b.cn",
			CodeHash: s.hashCode(PurposeResetPassword, KindEmail, "a@b.cn", "123456"), ExpiresAt: now.Add(time.Minute),
		}, nil
	}
	s.SetPasswordBudget(64)
	_ = s.passwords.Acquire(ctx)
	cctx, cancel := context.WithCancel(ctx)
	cancel()
	if err := s.ResetPassword(cctx, "a@b.cn", "123456", "password1"); !errors.Is(err, context.Canceled) {
		t.Fatalf("ResetPassword hashPassword canceled err = %v", err)
	}
	s.passwords.Release()
	s.SetPasswordBudget(0)
	st.resetPassword = func(context.Context, PasswordReset) error { return ErrInvalidCode }
	if err := s.ResetPassword(ctx, "a@b.cn", "123456", "password1"); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("ResetPassword store ErrInvalidCode err = %v", err)
	}
}

func TestServiceIssueCheckCodeAndDeleteBranches(t *testing.T) {
	ctx := t.Context()
	dbErr := errors.New("db failure")
	now := time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)
	st := &stubStore{}
	s := NewService(st, time.Hour, 24*time.Hour)
	s.now = func() time.Time { return now }

	s.ConfigureCodes(&stubCodeSender{canSend: false}, []byte("sec"), 10*time.Minute, time.Minute)
	if err := s.issueCode(ctx, "u1", PurposeLogin, KindEmail, "a@b.cn"); !errors.Is(err, ErrMailUnavailable) {
		t.Fatalf("email CanSend=false err = %v", err)
	}

	s.ConfigureCodes(NewSenders(&fakeMailer{}), []byte("sec"), 10*time.Minute, time.Minute)
	st.code = func(context.Context, string, string, string) (Code, error) { return Code{}, dbErr }
	if err := s.issueCode(ctx, "u1", PurposeLogin, KindEmail, "a@b.cn"); !errors.Is(err, dbErr) {
		t.Fatalf("issueCode store.Code db err = %v", err)
	}

	st.code = func(context.Context, string, string, string) (Code, error) { return Code{}, ErrNotFound }
	s.ConfigureCodes(NewSenders(&pausingMailer{pause: 5 * time.Second}), []byte("sec"), 10*time.Minute, time.Minute)
	var pause mailPauseError
	if err := s.issueCode(ctx, "u1", PurposeLogin, KindEmail, "a@b.cn"); !errors.As(err, &pause) || pause.retryAfter != 5 {
		t.Fatalf("issueCode mailPause err = %v", err)
	}

	s.SetSendLimiter(httpx.New(rate.Limit(0), 1, 0))
	s.ConfigureCodes(NewSenders(&fakeMailer{}), []byte("sec"), 10*time.Minute, time.Minute)
	st.putCode = func(context.Context, Code) error { return dbErr }
	if err := s.issueCode(ctx, "u1", PurposeLogin, KindEmail, "a@b.cn"); !errors.Is(err, dbErr) {
		t.Fatalf("issueCode PutCode err = %v", err)
	}

	st.putCode = func(context.Context, Code) error { return nil }
	for _, tc := range []struct {
		name  string
		err   error
		check func(error) bool
	}{
		{"unsupported", ErrSenderUnsupported, func(e error) bool { return errors.Is(e, ErrSenderUnsupported) }},
		{"pause_error", mailPauseError{retryAfter: 9}, func(e error) bool { var p mailPauseError; return errors.As(e, &p) && p.retryAfter == 9 }},
		{"err_mail_paused", ErrMailPaused, func(e error) bool { var p mailPauseError; return errors.As(e, &p) && p.retryAfter >= 1 }},
	} {
		t.Run(tc.name, func(t *testing.T) {
			deleted := false
			st.deleteCode = func(context.Context, string, string, string) error { deleted = true; return nil }
			s.ConfigureCodes(&stubCodeSender{canSend: true, err: tc.err}, []byte("sec"), 10*time.Minute, time.Minute)
			if err := s.issueCode(ctx, "u1", PurposeLogin, KindEmail, "a@b.cn"); !tc.check(err) || !deleted {
				t.Fatalf("%s: err=%v deleted=%v", tc.name, err, deleted)
			}
		})
	}

	st.code = func(context.Context, string, string, string) (Code, error) {
		return Code{ExpiresAt: now.Add(time.Minute)}, nil
	}
	inc := 0
	st.incrementCodeAttempts = func(context.Context, string, string, string) (int, error) { inc++; return inc, nil }
	if _, err := s.checkCode(ctx, PurposeLogin, KindEmail, "a@b.cn", "12"); !errors.Is(err, ErrInvalidCode) || inc != 1 {
		t.Fatalf("short code err=%v inc=%d", err, inc)
	}
	st.code = func(context.Context, string, string, string) (Code, error) { return Code{}, dbErr }
	if _, err := s.checkCode(ctx, PurposeLogin, KindEmail, "a@b.cn", "123456"); !errors.Is(err, dbErr) {
		t.Fatalf("checkCode store.Code db err = %v", err)
	}
	st.code = func(context.Context, string, string, string) (Code, error) {
		return Code{ExpiresAt: now.Add(time.Minute)}, nil
	}
	st.incrementCodeAttempts = func(context.Context, string, string, string) (int, error) { return 0, dbErr }
	if _, err := s.checkCode(ctx, PurposeLogin, KindEmail, "a@b.cn", "123456"); !errors.Is(err, dbErr) {
		t.Fatalf("checkCode IncrementCodeAttempts db err = %v", err)
	}

	p := Principal{UserID: "u1"}
	if err := s.VerifyCurrentPassword(ctx, p, string(make([]byte, maxPasswordBytes+1))); !errors.Is(err, ErrInvalidCredentials) {
		t.Fatalf("VerifyCurrentPassword too long err = %v", err)
	}
	st.userByID = func(context.Context, string) (User, error) { return User{}, ErrNotFound }
	if err := s.VerifyCurrentPassword(ctx, p, "password1"); !errors.Is(err, ErrInvalidCredentials) {
		t.Fatalf("VerifyCurrentPassword ErrNotFound err = %v", err)
	}
	st.userByID = func(context.Context, string) (User, error) { return User{}, dbErr }
	if err := s.VerifyCurrentPassword(ctx, p, "password1"); !errors.Is(err, dbErr) {
		t.Fatalf("VerifyCurrentPassword db err = %v", err)
	}
	if err := s.DeleteAccountByID(ctx, "u1"); !errors.Is(err, dbErr) {
		t.Fatalf("DeleteAccountByID UserByID err = %v", err)
	}
	st.userByID = func(context.Context, string) (User, error) { return User{ID: "u1"}, nil }
	st.deleteUserSessions = func(context.Context, string) error { return dbErr }
	if err := s.DeleteAccountByID(ctx, "u1"); !errors.Is(err, dbErr) {
		t.Fatalf("DeleteAccountByID DeleteUserSessions err = %v", err)
	}
	st.deleteUserSessions = func(context.Context, string) error { return nil }
	st.revokeAllKeys = func(context.Context, string) (int64, error) { return 0, dbErr }
	if err := s.DeleteAccountByID(ctx, "u1"); !errors.Is(err, dbErr) {
		t.Fatalf("DeleteAccountByID RevokeAllKeys err = %v", err)
	}
}

func TestServicePasswordBudgetCanceledAndPruneLoop(t *testing.T) {
	s := NewService(&stubStore{}, time.Hour, 24*time.Hour)
	s.SetPasswordBudget(64)
	if err := s.passwords.Acquire(t.Context()); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(s.passwords.Release)
	cctx, ccancel := context.WithCancel(t.Context())
	ccancel()
	if _, err := s.hashPassword(cctx, "password1"); !errors.Is(err, context.Canceled) {
		t.Fatalf("hashPassword err = %v", err)
	}
	if _, err := s.verifyPassword(cctx, dummyHash, "password1"); !errors.Is(err, context.Canceled) {
		t.Fatalf("verifyPassword err = %v", err)
	}

	var secBuf, logBuf bytes.Buffer
	ctx, cancel := context.WithCancel(t.Context())
	t.Cleanup(cancel)
	done := make(chan struct{})
	st := &stubStore{
		pruneExpired:     func(context.Context, time.Time, time.Time) error { return errors.New("expired boom") },
		pruneUnverified:  func(context.Context, time.Time) (int64, error) { return 3, nil },
		pruneRevokedKeys: func(context.Context, time.Time) (int64, error) { close(done); return 2, nil },
	}
	s.SetSecurityLog(slog.New(slog.NewTextHandler(&secBuf, nil)))
	exited := make(chan struct{})
	go func() {
		defer close(exited)
		s.PruneLoop(ctx, st, slog.New(slog.NewTextHandler(&logBuf, nil)))
	}()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("PruneLoop timeout")
	}
	cancel()
	select {
	case <-exited:
	case <-time.After(3 * time.Second):
		t.Fatal("PruneLoop did not exit")
	}
	if !strings.Contains(secBuf.String(), "pruned unverified auth users") || !strings.Contains(logBuf.String(), "expired boom") {
		t.Fatalf("unexpected logs: sec=%q app=%q", secBuf.String(), logBuf.String())
	}
}
