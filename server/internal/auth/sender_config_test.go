package auth

import (
	"bytes"
	"context"
	"errors"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"
	"time"
)

// stubStore 供不依赖 PostgreSQL 的单元测试按需覆盖存储行为。
type stubStore struct {
	createAccount         func(context.Context, User, Identity) error
	userByID              func(context.Context, string) (User, error)
	userByIdentifier      func(context.Context, string, string) (User, error)
	identities            func(context.Context, string) ([]Identity, error)
	identity              func(context.Context, string, string) (Identity, error)
	identityByIdentifier  func(context.Context, string, string) (Identity, error)
	setIdentityVerified   func(context.Context, string, string, time.Time) error
	deleteUser            func(context.Context, string) error
	sessionByAccessHash   func(context.Context, string) (Session, error)
	sessionByRefreshHash  func(context.Context, string) (Session, error)
	rotateSessionRecord   func(context.Context, string, string, string, string, time.Time, time.Time, RefreshUsed) error
	usedRefresh           func(context.Context, string) (RefreshUsed, error)
	deleteSession         func(context.Context, string) error
	deleteUserSessions    func(context.Context, string) error
	createKey             func(context.Context, APIKey, string, int) error
	keysByUser            func(context.Context, string) ([]APIKey, error)
	keyByHash             func(context.Context, string) (APIKey, error)
	revokeKey             func(context.Context, string, string) error
	revokeAllKeys         func(context.Context, string) (int64, error)
	pruneRevokedKeys      func(context.Context, time.Time) (int64, error)
	pruneExpired          func(context.Context, time.Time, time.Time) error
	pruneUnverified       func(context.Context, time.Time) (int64, error)
	resetPassword         func(context.Context, PasswordReset) error
	putCode               func(context.Context, Code) error
	code                  func(context.Context, string, string, string) (Code, error)
	incrementCodeAttempts func(context.Context, string, string, string) (int, error)
	deleteCode            func(context.Context, string, string, string) error
	consumeCode           func(context.Context, string, string, string, string, time.Time) (bool, error)
}

func (s *stubStore) CreateAccount(ctx context.Context, u User, i Identity) error {
	if s.createAccount != nil {
		return s.createAccount(ctx, u, i)
	}
	return nil
}
func (s *stubStore) UserByID(ctx context.Context, id string) (User, error) {
	if s.userByID != nil {
		return s.userByID(ctx, id)
	}
	return User{}, ErrNotFound
}
func (s *stubStore) UserByIdentifier(ctx context.Context, k, id string) (User, error) {
	if s.userByIdentifier != nil {
		return s.userByIdentifier(ctx, k, id)
	}
	return User{}, ErrNotFound
}
func (s *stubStore) ListAccounts(context.Context, string, int, int) ([]AccountRecord, int, error) {
	return nil, 0, nil
}
func (s *stubStore) Identities(ctx context.Context, uid string) ([]Identity, error) {
	if s.identities != nil {
		return s.identities(ctx, uid)
	}
	return nil, nil
}
func (s *stubStore) Identity(ctx context.Context, uid, iid string) (Identity, error) {
	if s.identity != nil {
		return s.identity(ctx, uid, iid)
	}
	return Identity{}, ErrNotFound
}
func (s *stubStore) IdentityByIdentifier(ctx context.Context, k, id string) (Identity, error) {
	if s.identityByIdentifier != nil {
		return s.identityByIdentifier(ctx, k, id)
	}
	return Identity{}, ErrNotFound
}
func (s *stubStore) SetIdentityVerified(ctx context.Context, uid, iid string, at time.Time) error {
	if s.setIdentityVerified != nil {
		return s.setIdentityVerified(ctx, uid, iid, at)
	}
	return nil
}
func (s *stubStore) DeleteUser(ctx context.Context, id string) error {
	if s.deleteUser != nil {
		return s.deleteUser(ctx, id)
	}
	return nil
}
func (s *stubStore) CreateSession(context.Context, Session, int, string) error { return nil }
func (s *stubStore) SessionByAccessHash(ctx context.Context, h string) (Session, error) {
	if s.sessionByAccessHash != nil {
		return s.sessionByAccessHash(ctx, h)
	}
	return Session{}, ErrNotFound
}
func (s *stubStore) SessionByRefreshHash(ctx context.Context, h string) (Session, error) {
	if s.sessionByRefreshHash != nil {
		return s.sessionByRefreshHash(ctx, h)
	}
	return Session{}, ErrNotFound
}
func (s *stubStore) RotateSessionAndRecord(ctx context.Context, id, oldR, newA, newR string, ae, re time.Time, u RefreshUsed) error {
	if s.rotateSessionRecord != nil {
		return s.rotateSessionRecord(ctx, id, oldR, newA, newR, ae, re, u)
	}
	return nil
}
func (s *stubStore) UsedRefresh(ctx context.Context, h string) (RefreshUsed, error) {
	if s.usedRefresh != nil {
		return s.usedRefresh(ctx, h)
	}
	return RefreshUsed{}, ErrNotFound
}
func (s *stubStore) DeleteSession(ctx context.Context, id string) error {
	if s.deleteSession != nil {
		return s.deleteSession(ctx, id)
	}
	return nil
}
func (s *stubStore) RevokeCredentials(ctx context.Context, uid string) (int64, error) {
	n, err := s.RevokeAllKeys(ctx, uid)
	if err != nil {
		return 0, err
	}
	return n, s.DeleteUserSessions(ctx, uid)
}
func (s *stubStore) DeleteUserSessions(ctx context.Context, uid string) error {
	if s.deleteUserSessions != nil {
		return s.deleteUserSessions(ctx, uid)
	}
	return nil
}
func (s *stubStore) CreateKey(ctx context.Context, k APIKey, h string, m int) error {
	if s.createKey != nil {
		return s.createKey(ctx, k, h, m)
	}
	return nil
}
func (s *stubStore) KeysByUser(ctx context.Context, uid string) ([]APIKey, error) {
	if s.keysByUser != nil {
		return s.keysByUser(ctx, uid)
	}
	return nil, nil
}
func (s *stubStore) KeyByHash(ctx context.Context, h string) (APIKey, error) {
	if s.keyByHash != nil {
		return s.keyByHash(ctx, h)
	}
	return APIKey{}, ErrNotFound
}
func (s *stubStore) RevokeKey(ctx context.Context, uid, id string) error {
	if s.revokeKey != nil {
		return s.revokeKey(ctx, uid, id)
	}
	return nil
}
func (s *stubStore) RevokeAllKeys(ctx context.Context, uid string) (int64, error) {
	if s.revokeAllKeys != nil {
		return s.revokeAllKeys(ctx, uid)
	}
	return 0, nil
}
func (s *stubStore) TouchKey(context.Context, string) error { return nil }
func (s *stubStore) PruneRevokedKeys(ctx context.Context, before time.Time) (int64, error) {
	if s.pruneRevokedKeys != nil {
		return s.pruneRevokedKeys(ctx, before)
	}
	return 0, nil
}
func (s *stubStore) PruneExpired(ctx context.Context, now, usedBefore time.Time) error {
	if s.pruneExpired != nil {
		return s.pruneExpired(ctx, now, usedBefore)
	}
	return nil
}
func (s *stubStore) PruneUnverified(ctx context.Context, before time.Time) (int64, error) {
	if s.pruneUnverified != nil {
		return s.pruneUnverified(ctx, before)
	}
	return 0, nil
}
func (s *stubStore) ResetPassword(ctx context.Context, r PasswordReset) error {
	if s.resetPassword != nil {
		return s.resetPassword(ctx, r)
	}
	return nil
}
func (s *stubStore) PutCode(ctx context.Context, c Code) error {
	if s.putCode != nil {
		return s.putCode(ctx, c)
	}
	return nil
}
func (s *stubStore) Code(ctx context.Context, p, k, id string) (Code, error) {
	if s.code != nil {
		return s.code(ctx, p, k, id)
	}
	return Code{}, ErrNotFound
}
func (s *stubStore) IncrementCodeAttempts(ctx context.Context, p, k, id, expectedHash string) (int, error) {
	if s.incrementCodeAttempts != nil {
		return s.incrementCodeAttempts(ctx, p, k, id)
	}
	return 0, nil
}
func (s *stubStore) DeleteCode(ctx context.Context, p, k, id, expectedHash string) error {
	if s.deleteCode != nil {
		return s.deleteCode(ctx, p, k, id)
	}
	return nil
}
func (s *stubStore) ConsumeCode(ctx context.Context, p, k, id, h string, now time.Time) (bool, error) {
	if s.consumeCode != nil {
		return s.consumeCode(ctx, p, k, id, h, now)
	}
	return false, nil
}

type pausingMailer struct {
	pause time.Duration
	err   error
}

func (m *pausingMailer) Send(context.Context, string, MailMessage) error { return m.err }
func (m *pausingMailer) PausedFor() time.Duration                        { return m.pause }

type stubCodeSender struct {
	canSend bool
	err     error
}

func (s *stubCodeSender) CanSend(string) bool { return s.canSend }
func (s *stubCodeSender) SendCode(context.Context, string, string, string, string, time.Duration) error {
	return s.err
}

func TestMailAndRateErrorStrings(t *testing.T) {
	if got := (mailPauseError{retryAfter: 45}).Error(); !strings.Contains(got, "45s") {
		t.Fatalf("mailPauseError.Error() = %q", got)
	}
	if !errors.Is(mailPauseError{retryAfter: 1}, ErrMailPaused) {
		t.Fatal("mailPauseError should match ErrMailPaused")
	}
	if got := (sendRateError{retryAfter: 10}).Error(); got != "auth: recipient code budget exhausted" {
		t.Fatalf("sendRateError.Error() = %q", got)
	}
	if got := (instanceSendRateError{retryAfter: 10}).Error(); got != "auth: instance mail budget exhausted" {
		t.Fatalf("instanceSendRateError.Error() = %q", got)
	}
}

func TestSendersPausedForAndSendCodeErrors(t *testing.T) {
	var nilSenders *Senders
	if got := nilSenders.PausedFor(); got != 0 {
		t.Fatalf("nil Senders.PausedFor() = %v, want 0", got)
	}
	if got := NewSenders(nil).PausedFor(); got != 0 {
		t.Fatalf("nil mailer PausedFor() = %v, want 0", got)
	}
	if got := NewSenders(&fakeMailer{}).PausedFor(); got != 0 {
		t.Fatalf("non-pauser PausedFor() = %v, want 0", got)
	}
	if got := NewSenders(&pausingMailer{pause: 12 * time.Second}).PausedFor(); got != 12*time.Second {
		t.Fatalf("pauser PausedFor() = %v, want 12s", got)
	}
	ctx := t.Context()
	if err := NewSenders(nil).SendCode(ctx, KindEmail, "a@b.cn", PurposeLogin, "123456", time.Minute); !errors.Is(err, ErrMailUnavailable) {
		t.Fatalf("nil mail SendCode err = %v", err)
	}
	if err := NewSenders(&fakeMailer{}).SendCode(ctx, KindPhone, "13800138000", PurposeLogin, "123456", time.Minute); !errors.Is(err, ErrSenderUnsupported) {
		t.Fatalf("phone SendCode err = %v", err)
	}
	boom := errors.New("smtp down")
	if err := NewSenders(&fakeMailer{err: boom}).SendCode(ctx, KindEmail, "a@b.cn", PurposeLogin, "123456", time.Minute); !errors.Is(err, boom) {
		t.Fatalf("SendCode mail err = %v", err)
	}
}

func TestServiceMailPauseAndConfigHelpers(t *testing.T) {
	s := NewService(&stubStore{}, time.Hour, 24*time.Hour)
	s.ConfigureCodes(&stubCodeSender{canSend: true}, []byte("sec"), time.Minute, time.Minute)
	if s.mailPause() != 0 {
		t.Fatal("non-*Senders mailPause must be 0")
	}
	for _, tc := range []struct {
		pause time.Duration
		want  int64
	}{
		{0, 0}, {10 * time.Millisecond, 1}, {3 * time.Second, 3}, {1500 * time.Millisecond, 2},
	} {
		s.ConfigureCodes(NewSenders(&pausingMailer{pause: tc.pause}), []byte("sec"), time.Minute, time.Minute)
		if got := s.mailPause(); got != tc.want {
			t.Fatalf("mailPause(%v) = %d, want %d", tc.pause, got, tc.want)
		}
	}

	s.SetGlobalSendLimiter(nil)
	s.SetPasswordBudget(64)
	s.SetPasswordBudget(0)
	if s.globalSendLimits == nil || s.passwords != nil {
		t.Fatal("unexpected setter state")
	}
	deadline := time.Date(2027, 1, 1, 0, 0, 0, 0, time.UTC)
	s.SetLegacyPasswordDeadline(deadline)
	if !s.legacyPasswordDeadline.Equal(deadline) {
		t.Fatal("deadline mismatch")
	}
	s.SetRegisterEmailDomains([]string{"bupt.cn", "example.edu"})
	got := s.RegisterEmailDomains()
	got[0] = "mutated.com"
	if !reflect.DeepEqual(s.RegisterEmailDomains(), []string{"bupt.cn", "example.edu"}) {
		t.Fatal("RegisterEmailDomains must return copy")
	}
	if s.emailDomainAllowed("no-at-sign") {
		t.Fatal("identifier without @ must be rejected")
	}
	if _, _, err := parseIdentifier("   "); !errors.Is(err, ErrInvalidInput) {
		t.Fatalf("empty identifier err = %v", err)
	}
	s.store = &stubStore{deleteSession: func(context.Context, string) error { return ErrNotFound }}
	if err := s.Logout(t.Context(), Principal{SessionID: "missing"}); err != nil {
		t.Fatalf("Logout on ErrNotFound = %v", err)
	}
	s.keyTouch = nil
	if !s.keyTouchDue("k1") || s.keyTouchDue("k1") {
		t.Fatal("keyTouchDue interval check failed")
	}
	for i := 0; i < keyTouchCacheMax; i++ {
		s.keyTouch[string(rune(i))] = s.now()
	}
	if !s.keyTouchDue("k-new") || len(s.keyTouch) != 1 {
		t.Fatal("keyTouch cache reset failed")
	}
	dbErr := errors.New("db offline")
	s.store = &stubStore{keyByHash: func(context.Context, string) (APIKey, error) { return APIKey{}, dbErr }}
	key, _ := newAPIKey()
	if _, err := s.AuthenticateAPIKey(t.Context(), key); !errors.Is(err, dbErr) {
		t.Fatalf("AuthenticateAPIKey db err = %v", err)
	}
	if _, err := parsePasswordHash(strings.Repeat("a", 129)); !errors.Is(err, errBadHash) {
		t.Fatalf("overlong password hash err = %v", err)
	}
}

func TestHandlerHelpersAndWriteCodeProblem(t *testing.T) {
	func() {
		defer func() {
			if r := recover(); r == nil {
				t.Fatal("MustPrincipal without principal should panic")
			}
		}()
		_ = MustPrincipal(t.Context())
	}()

	svc := NewService(&stubStore{}, time.Hour, 24*time.Hour)
	svc.codeCooldown = 100 * time.Millisecond
	log := slog.New(slog.NewTextHandler(&bytes.Buffer{}, nil))
	h := NewHandler(svc, log, testMaxJSON, nil, nil, nil, nil)
	h.SetLoginFailLimiter(nil)
	h.SetRegisterGlobalLimiter(nil)
	if h.cooldownSeconds() != 1 {
		t.Fatalf("cooldownSeconds() = %d, want 1", h.cooldownSeconds())
	}
	svc.codeCooldown = 45 * time.Second
	if h.cooldownSeconds() != 45 || len(identifierKey("  "+strings.Repeat("A", 300)+"  ")) != 254 {
		t.Fatal("helper bounds check failed")
	}
	val := "d1"
	if optional(nil) != "" || optional(&val) != "d1" {
		t.Fatal("optional mismatch")
	}
	for _, tc := range []struct {
		name     string
		err      error
		wantUsed bool
		wantCode int
		wantRA   string
	}{
		{"nil", nil, false, http.StatusOK, ""},
		{"cooldown", ErrCodeTooSoon, true, http.StatusTooManyRequests, "45"},
		{"send_rate", sendRateError{retryAfter: 12}, true, http.StatusTooManyRequests, "12"},
		{"instance_rate", instanceSendRateError{retryAfter: 30}, true, http.StatusTooManyRequests, "30"},
		{"mail_pause", mailPauseError{retryAfter: 60}, true, http.StatusTooManyRequests, "60"},
		{"unsupported", ErrSenderUnsupported, true, http.StatusNotImplemented, ""},
		{"unavailable", ErrMailUnavailable, true, http.StatusServiceUnavailable, ""},
		{"internal", errors.New("boom"), true, http.StatusInternalServerError, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			rec := httptest.NewRecorder()
			if got := h.writeCodeProblem(rec, httptest.NewRequest(http.MethodPost, "/", nil), tc.err); got != tc.wantUsed || rec.Code != tc.wantCode {
				t.Fatalf("writeCodeProblem(%v) = (%v,%d), want (%v,%d)", tc.err, got, rec.Code, tc.wantUsed, tc.wantCode)
			}
			if tc.wantRA != "" && rec.Header().Get("Retry-After") != tc.wantRA {
				t.Fatalf("Retry-After = %q, want %q", rec.Header().Get("Retry-After"), tc.wantRA)
			}
		})
	}
}
