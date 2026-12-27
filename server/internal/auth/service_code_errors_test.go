package auth

import (
	"bytes"
	"context"
	"errors"
	"log/slog"
	"strings"
	"testing"
	"testing/synctest"
	"time"

	"golang.org/x/time/rate"

	"github.com/BUPT521/zhixin/server/internal/httpx"
)

func TestServiceAccountAndResetErrorBranches(t *testing.T) {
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

	s.ConfigureCodes(NewSenders(&fakeMailer{}), []byte("sec"), 10*time.Minute, time.Minute)
	st.incrementCodeAttempts = func(context.Context, string, string, string) (int, error) { return 1, nil }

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
	st.code = func(context.Context, string, string, string) (Code, error) {
		return Code{
			Purpose: PurposeResetPassword, Kind: KindEmail, Identifier: "a@b.cn",
			CodeHash: s.hashCode(PurposeResetPassword, KindEmail, "a@b.cn", newID(), "123456"), ExpiresAt: now.Add(time.Minute),
		}, nil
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

func TestCheckCodeRequiresIssuanceID(t *testing.T) {
	st := &stubStore{}
	s := NewService(st, time.Hour, 24*time.Hour)
	st.incrementCodeAttempts = func(context.Context, string, string, string) (int, error) { return 1, nil }
	hash := s.hashCode(PurposeLogin, KindEmail, "a@b.cn", newID(), "123456")
	_, digest, _ := strings.Cut(hash, ".")
	for _, malformed := range []string{digest, "." + digest, s.hashCode(PurposeLogin, KindEmail, "a@b.cn", "bad", "123456")} {
		st.code = func(context.Context, string, string, string) (Code, error) {
			return Code{CodeHash: malformed, ExpiresAt: s.now().Add(time.Minute)}, nil
		}
		if _, err := s.checkCode(t.Context(), PurposeLogin, KindEmail, "a@b.cn", "123456"); !errors.Is(err, ErrInvalidCode) {
			t.Fatalf("missing or invalid issuance ID: %v", err)
		}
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

func TestServicePasswordBudgetCanceled(t *testing.T) {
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
}

// 清理任务在启动时执行，之后每天执行一次。用虚拟时间区分调度延迟和任务未执行。
func TestServicePruneLoop(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var logBuf bytes.Buffer
		ctx, cancel := context.WithTimeout(t.Context(), 25*time.Hour)
		defer cancel()
		start := time.Now()
		var runs []time.Duration
		st := &stubStore{
			pruneExpired: func(context.Context, time.Time, time.Time) error { return errors.New("expired boom") },
			pruneRevokedKeys: func(context.Context, time.Time) (int64, error) {
				runs = append(runs, time.Since(start))
				if ctx.Err() != nil {
					t.Fatal("上下文结束后仍在清理")
				}
				return 2, nil
			},
		}
		s := NewService(st, time.Hour, 24*time.Hour)
		s.PruneLoop(ctx, st, slog.New(slog.NewTextHandler(&logBuf, nil)))
		if ctx.Err() == nil || len(runs) != 2 || runs[0] != 0 || runs[1] != 24*time.Hour {
			t.Fatalf("清理时刻 %v，退出时上下文错误 %v", runs, ctx.Err())
		}
		if !strings.Contains(logBuf.String(), "pruned revoked api keys") || !strings.Contains(logBuf.String(), "expired boom") {
			t.Fatalf("unexpected logs: %q", logBuf.String())
		}
	})
}
