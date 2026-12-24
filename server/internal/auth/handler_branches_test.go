package auth

import (
	"bytes"
	"context"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"golang.org/x/time/rate"

	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/testutil"
)

type branchTestAPI struct {
	testAPI
}

func (a branchTestAPI) PostV1AuthLoginVerification(w http.ResponseWriter, r *http.Request) {
	a.h.RequestLoginVerification(w, r)
}
func (a branchTestAPI) PostV1AuthLoginCode(w http.ResponseWriter, r *http.Request) {
	a.h.LoginWithCode(w, r)
}

func setupBranchHandler(t *testing.T, st *stubStore) (*Handler, *Service, *testutil.Client) {
	t.Helper()
	svc := NewService(st, time.Hour, 24*time.Hour)
	svc.ConfigureCodes(NewSenders(&fakeMailer{}), []byte("sec"), 10*time.Minute, time.Minute)
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	h := syncCodeHandler(svc, log, nil)
	return h, svc, testutil.NewClient(t, testutil.NewServer(branchTestAPI{testAPI: testAPI{h: h}}, Middleware(svc, log)))
}

func drainedLimiter(keys ...string) *httpx.Limiter {
	l := httpx.New(rate.Limit(0), 1, 0)
	for _, k := range keys {
		l.Take(k)
	}
	return l
}

func TestHandlerLoginCodeAndRefreshRoutes(t *testing.T) {
	now := time.Date(2026, 12, 1, 9, 0, 0, 0, time.UTC)
	dbErr := errors.New("db down")
	st := &stubStore{
		userByIdentifier: func(context.Context, string, string) (User, error) { return User{ID: "u1", PasswordHash: "h"}, nil },
		identityByIdentifier: func(context.Context, string, string) (Identity, error) {
			return Identity{ID: "i1", UserID: "u1", VerifiedAt: now}, nil
		},
		incrementCodeAttempts: func(context.Context, string, string, string) (int, error) { return 1, nil },
		consumeCode:           func(context.Context, string, string, string, string, time.Time) (bool, error) { return true, nil },
	}
	_, svc, c := setupBranchHandler(t, st)
	svc.now = func() time.Time { return now }
	mail := &fakeMailer{}
	svc.ConfigureCodes(NewSenders(mail), []byte("sec"), 10*time.Minute, time.Minute)

	var p testutil.Problem
	if code := c.JSON(http.MethodPost, "/v1/auth/login/verification", "", map[string]any{"bad": 1}, &p); code != http.StatusBadRequest {
		t.Fatalf("bad JSON = %d", code)
	}
	if code := c.JSON(http.MethodPost, "/v1/auth/login/verification", "", map[string]string{"identifier": "bad"}, &p); code != http.StatusBadRequest || p.Code != string(httpx.CodeInvalidRequest) {
		t.Fatalf("invalid identifier = %d %+v", code, p)
	}
	st.userByIdentifier = func(context.Context, string, string) (User, error) { return User{}, ErrNotFound }
	if code := c.JSON(http.MethodPost, "/v1/auth/login/verification", "", map[string]string{"identifier": "x@b.cn"}, &p); code != http.StatusNoContent {
		t.Fatalf("unknown email = %d", code)
	}
	st.userByIdentifier = func(context.Context, string, string) (User, error) { return User{ID: "u1", PasswordHash: "h"}, nil }
	if code := c.JSON(http.MethodPost, "/v1/auth/login/verification", "", map[string]string{"identifier": "a@b.cn"}, nil); code != http.StatusNoContent {
		t.Fatalf("request login code = %d", code)
	}
	loginCode := mail.lastCode(t)
	st.code = func(context.Context, string, string, string) (Code, error) { return Code{CreatedAt: now}, nil }
	if code := c.JSON(http.MethodPost, "/v1/auth/login/verification", "", map[string]string{"identifier": "a@b.cn"}, &p); code != http.StatusNoContent {
		t.Fatalf("cooldown = %d", code)
	}

	if code := c.JSON(http.MethodPost, "/v1/auth/login/code", "", map[string]any{"bad": 1}, &p); code != http.StatusBadRequest {
		t.Fatalf("login code bad JSON = %d", code)
	}
	st.code = func(context.Context, string, string, string) (Code, error) { return Code{}, ErrNotFound }
	if code := c.JSON(http.MethodPost, "/v1/auth/login/code", "", map[string]string{"identifier": "a@b.cn", "code": "000000"}, &p); code != http.StatusBadRequest || p.Code != string(httpx.CodeInvalidCode) {
		t.Fatalf("invalid login code = %d %+v", code, p)
	}
	st.code = func(context.Context, string, string, string) (Code, error) { return Code{}, dbErr }
	if code := c.JSON(http.MethodPost, "/v1/auth/login/code", "", map[string]string{"identifier": "a@b.cn", "code": "000000"}, &p); code != http.StatusInternalServerError {
		t.Fatalf("login code db err = %d", code)
	}
	st.code = func(context.Context, string, string, string) (Code, error) {
		return Code{Purpose: PurposeLogin, Kind: KindEmail, Identifier: "a@b.cn", CodeHash: svc.hashCode(PurposeLogin, KindEmail, "a@b.cn", newID(), loginCode), ExpiresAt: now.Add(time.Minute)}, nil
	}
	var tok map[string]any
	if code := c.JSON(http.MethodPost, "/v1/auth/login/code", "", map[string]string{"identifier": "a@b.cn", "code": loginCode, "device_name": "phone"}, &tok); code != http.StatusOK || tok["user_id"] != "u1" {
		t.Fatalf("login code success = %d %+v", code, tok)
	}

	if code := c.JSON(http.MethodPost, "/v1/auth/refresh", "", map[string]any{"bad": 1}, &p); code != http.StatusBadRequest {
		t.Fatalf("refresh bad JSON = %d", code)
	}
	if code := c.JSON(http.MethodPost, "/v1/auth/refresh", "", map[string]string{"refresh_token": "r", "request_id": strings.Repeat("x", 65)}, &p); code != http.StatusBadRequest {
		t.Fatalf("refresh long request_id = %d", code)
	}
	if code := c.JSON(http.MethodPost, "/v1/auth/refresh", "", map[string]string{"refresh_token": "r"}, &p); code != http.StatusUnauthorized {
		t.Fatalf("refresh unknown = %d", code)
	}
	st.sessionByRefreshHash = func(context.Context, string) (Session, error) { return Session{}, dbErr }
	if code := c.JSON(http.MethodPost, "/v1/auth/refresh", "", map[string]string{"refresh_token": "r"}, &p); code != http.StatusInternalServerError {
		t.Fatalf("refresh db err = %d", code)
	}
	st.sessionByRefreshHash = func(context.Context, string) (Session, error) {
		return Session{ID: "s1", UserID: "u1", RefreshExpires: now.Add(time.Hour)}, nil
	}
	if code := c.JSON(http.MethodPost, "/v1/auth/refresh", "", map[string]string{"refresh_token": "r", "request_id": "req-1"}, &tok); code != http.StatusOK || tok["user_id"] != "u1" {
		t.Fatalf("refresh success = %d %+v", code, tok)
	}
}

func TestRefreshRequestIDCharacterLimit(t *testing.T) {
	// OpenAPI 的 maxLength 按字符计数；重试标识必须原样交给轮换记录。
	id := strings.Repeat("刷新", 32)
	now := time.Date(2026, 12, 1, 9, 0, 0, 0, time.UTC)
	st := &stubStore{
		sessionByRefreshHash: func(context.Context, string) (Session, error) {
			return Session{ID: "s1", UserID: "u1", RefreshExpires: now.Add(time.Hour)}, nil
		},
		rotateSessionRecord: func(_ context.Context, _, _, _, _ string, _, _ time.Time, used RefreshUsed) error {
			if used.RequestID != id {
				return ErrInvalidToken
			}
			return nil
		},
	}
	_, svc, c := setupBranchHandler(t, st)
	svc.now = func() time.Time { return now }
	refresh := func(requestID string) int {
		return c.JSON(http.MethodPost, "/v1/auth/refresh", "", map[string]string{"refresh_token": "r", "request_id": requestID}, nil)
	}
	if status := refresh(id); status != http.StatusOK {
		t.Fatalf("64 字符应可刷新，得到 HTTP %d", status)
	}
	if status := refresh(id + "次"); status != http.StatusBadRequest {
		t.Fatalf("65 字符应拒绝，得到 HTTP %d", status)
	}
}

func TestHandlerRateLimitBranches(t *testing.T) {
	st := &stubStore{}
	h, _, c := setupBranchHandler(t, st)
	h.byAddr = drainedLimiter("127.0.0.1")
	h.refreshLimits = drainedLimiter("address:127.0.0.1")
	h.codeLimits = drainedLimiter("forgot-address:127.0.0.1", "reset-address:127.0.0.1")
	h.clientHost = func(*http.Request) string { return "127.0.0.1" }
	st.sessionByAccessHash = func(context.Context, string) (Session, error) {
		return Session{ID: "s1", UserID: "u1", AccessExpires: time.Now().Add(time.Hour)}, nil
	}

	for _, tc := range []struct {
		path, tok string
		body      any
	}{
		{"/v1/auth/register", "", map[string]string{"identifier": "a@b.cn"}},
		{"/v1/auth/register/verification", "", map[string]string{"identifier": "a@b.cn"}},
		{"/v1/auth/login", "", map[string]string{"identifier": "a@b.cn"}},
		{"/v1/auth/login/verification", "", map[string]string{"identifier": "a@b.cn"}},
		{"/v1/auth/login/code", "", map[string]string{"identifier": "a@b.cn"}},
		{"/v1/auth/refresh", "", map[string]string{"refresh_token": "r"}},
		{"/v1/auth/password/forgot", "", map[string]string{"identifier": "a@b.cn"}},
		{"/v1/auth/password/reset", "", map[string]string{"identifier": "a@b.cn"}},
	} {
		if code := c.JSON(http.MethodPost, tc.path, tc.tok, tc.body, nil); code != http.StatusTooManyRequests {
			t.Fatalf("%s = %d, want 429", tc.path, code)
		}
	}

	h.byAddr = httpx.Disabled()
	h.SetRegisterGlobalLimiter(drainedLimiter(registerGlobalKey))
	if code := c.JSON(http.MethodPost, "/v1/auth/register", "", map[string]string{"identifier": "a@b.cn"}, nil); code != http.StatusTooManyRequests {
		t.Fatalf("register global = %d, want 429", code)
	}
	h.codeLimits = drainedLimiter("forgot-identifier:a@b.cn")
	req := httptest.NewRequest(http.MethodPost, "/v1/auth/password/forgot", bytes.NewBufferString(`{"identifier":"a@b.cn"}`))
	rec := httptest.NewRecorder()
	h.ForgotPassword(rec, req)
	if rec.Code != http.StatusTooManyRequests {
		t.Fatalf("forgot-identifier = %d, want 429", rec.Code)
	}
}

func TestHandlerErrorBranchesAndConfirmPassword(t *testing.T) {
	now := time.Date(2026, 12, 1, 9, 0, 0, 0, time.UTC)
	dbErr := errors.New("db down")
	passwordHash, err := HashPassword("password1")
	if err != nil {
		t.Fatal(err)
	}
	st := &stubStore{}
	h, svc, c := setupBranchHandler(t, st)
	svc.now = func() time.Time { return now }

	svc.SetRegisterEmailDomains([]string{"bupt.cn"})
	if code := c.JSON(http.MethodPost, "/v1/auth/register", "", map[string]string{"identifier": "a@x.cn", "password": "password1", "code": "000000"}, nil); code != http.StatusBadRequest {
		t.Fatalf("register domain = %d", code)
	}
	if code := c.JSON(http.MethodPost, "/v1/auth/register/verification", "", map[string]string{"identifier": "a@x.cn"}, nil); code != http.StatusBadRequest {
		t.Fatalf("register verify domain = %d", code)
	}
	svc.SetRegisterEmailDomains(nil)

	check := func(method, path, tok string, body any, want int) {
		t.Helper()
		if code := c.JSON(method, path, tok, body, nil); code != want {
			t.Fatalf("%s %s = %d, want %d", method, path, code, want)
		}
	}

	check(http.MethodPost, "/v1/auth/register", "", map[string]any{"bad": 1}, 400)
	check(http.MethodPost, "/v1/auth/register", "", map[string]string{"identifier": "bad", "password": "password1", "code": "000000"}, 400)
	check(http.MethodPost, "/v1/auth/register/verification", "", map[string]any{"bad": 1}, 400)
	st.code = func(context.Context, string, string, string) (Code, error) { return Code{}, dbErr }
	check(http.MethodPost, "/v1/auth/register", "", map[string]string{"identifier": "a@b.cn", "password": "password1", "code": "000000"}, 500)
	st.userByIdentifier = func(context.Context, string, string) (User, error) { return User{}, ErrNotFound }
	st.code = func(context.Context, string, string, string) (Code, error) { return Code{CreatedAt: now}, nil }
	check(http.MethodPost, "/v1/auth/register/verification", "", map[string]string{"identifier": "a@b.cn"}, 204)

	h.SetLoginFailLimiter(httpx.New(rate.Limit(0), 1, 0))
	st.userByIdentifier = func(context.Context, string, string) (User, error) { return User{}, dbErr }
	check(http.MethodPost, "/v1/auth/login", "", map[string]string{"identifier": "a@b.cn", "password": "password1"}, 500)

	h.clientHost = func(*http.Request) string { return "127.0.0.1" }
	h.refreshLimits = drainedLimiter("account:u1")
	st.sessionByRefreshHash = func(context.Context, string) (Session, error) {
		return Session{ID: "s1", UserID: "u1", RefreshExpires: now.Add(time.Hour)}, nil
	}
	check(http.MethodPost, "/v1/auth/refresh", "", map[string]string{"refresh_token": "r"}, 429)

	check(http.MethodPost, "/v1/auth/password/forgot", "", map[string]any{"bad": 1}, 400)
	check(http.MethodPost, "/v1/auth/password/forgot", "", map[string]string{"identifier": "bad"}, 400)
	check(http.MethodPost, "/v1/auth/password/forgot", "", map[string]string{"identifier": "a@b.cn"}, 204)
	svc.ConfigureCodes(nil, nil, 0, 0)
	check(http.MethodPost, "/v1/auth/password/forgot", "", map[string]string{"identifier": "a@b.cn"}, 503)
	check(http.MethodPost, "/v1/auth/password/reset", "", map[string]any{"bad": 1}, 400)
	check(http.MethodPost, "/v1/auth/password/reset", "", map[string]string{"identifier": "bad", "code": "000000", "new_password": "password2"}, 400)
	check(http.MethodPost, "/v1/auth/password/reset", "", map[string]string{"identifier": "a@b.cn", "code": "000000", "new_password": "password2"}, 400)
	st.code = func(context.Context, string, string, string) (Code, error) { return Code{}, dbErr }
	check(http.MethodPost, "/v1/auth/password/reset", "", map[string]string{"identifier": "a@b.cn", "code": "000000", "new_password": "password2"}, 500)

	st.sessionByAccessHash = func(context.Context, string) (Session, error) {
		return Session{ID: "s1", UserID: "u1", AccessExpires: now.Add(time.Hour)}, nil
	}
	st.deleteSession = func(context.Context, string) error { return dbErr }
	check(http.MethodPost, "/v1/auth/logout", "tok", nil, 500)
	st.userByID = func(context.Context, string) (User, error) { return User{}, ErrNotFound }
	check(http.MethodGet, "/v1/me", "tok", nil, 401)
	st.userByID = func(context.Context, string) (User, error) { return User{}, dbErr }
	check(http.MethodGet, "/v1/me", "tok", nil, 500)
	st.keysByUser = func(context.Context, string) ([]APIKey, error) { return nil, dbErr }
	check(http.MethodGet, "/v1/me/api-keys", "tok", nil, 500)
	check(http.MethodPost, "/v1/me/api-keys", "tok", map[string]any{"bad": 1}, 400)
	check(http.MethodPost, "/v1/me/api-keys", "tok", map[string]string{"name": "k", "password": "password1"}, 500)
	st.userByID = func(context.Context, string) (User, error) { return User{ID: "u1", PasswordHash: passwordHash}, nil }
	check(http.MethodPost, "/v1/me/api-keys", "tok", map[string]string{"name": strings.Repeat("字", 65), "password": "password1"}, 400)
	st.createKey = func(context.Context, APIKey, string, int) error { return ErrKeyLimit }
	check(http.MethodPost, "/v1/me/api-keys", "tok", map[string]string{"name": "k", "password": "password1"}, 409)
	st.createKey = func(context.Context, APIKey, string, int) error { return dbErr }
	check(http.MethodPost, "/v1/me/api-keys", "tok", map[string]string{"name": "k", "password": "password1"}, 500)
	st.revokeKey = func(context.Context, string, string) error { return dbErr }
	check(http.MethodDelete, "/v1/me/api-keys/k1", "tok", nil, 500)
	st.revokeAllKeys = func(context.Context, string) (int64, error) { return 0, dbErr }
	check(http.MethodDelete, "/v1/me/api-keys", "tok", nil, 500)

	req := httptest.NewRequest(http.MethodPost, "/", bytes.NewBufferString(`{"password":"password1"}`))
	req = req.WithContext(WithPrincipal(req.Context(), Principal{UserID: "u1"}))
	if !h.ConfirmPassword(httptest.NewRecorder(), req) {
		t.Fatal("ConfirmPassword returned false for matching password")
	}
}

func TestVerificationAcceptedBeforeLookup(t *testing.T) {
	lookups := 0
	st := &stubStore{userByIdentifier: func(context.Context, string, string) (User, error) {
		lookups++
		return User{}, ErrNotFound
	}}
	h, _, _ := setupBranchHandler(t, st)
	var pending []func()
	h.launch = func(task func()) { pending = append(pending, task) }
	for _, handle := range []http.HandlerFunc{h.RequestLoginVerification, h.RequestRegisterVerification, h.ForgotPassword} {
		rec := httptest.NewRecorder()
		handle(rec, httptest.NewRequest(http.MethodPost, "/", strings.NewReader(`{"identifier":"a@example.com"}`)))
		if rec.Code != http.StatusNoContent || rec.Body.Len() != 0 || rec.Header().Get("Retry-After") != "" || lookups != 0 {
			t.Fatalf("response before lookup: %d %v lookups=%d", rec.Code, rec.Header(), lookups)
		}
	}
	for _, task := range pending {
		task()
	}
	if lookups != 3 || len(h.codeSlots) != 0 {
		t.Fatalf("lookups=%d slots=%d", lookups, len(h.codeSlots))
	}
}

func TestHandlerWaitBlocksUntilVerificationTasksFinish(t *testing.T) {
	started := make(chan struct{})
	release := make(chan struct{})
	st := &stubStore{userByIdentifier: func(context.Context, string, string) (User, error) {
		close(started)
		<-release
		return User{}, ErrNotFound
	}}
	h, _, _ := setupBranchHandler(t, st)
	h.launch = func(task func()) { go task() }
	rec := httptest.NewRecorder()
	h.RequestLoginVerification(rec, httptest.NewRequest(http.MethodPost, "/", strings.NewReader(`{"identifier":"a@example.com"}`)))
	if rec.Code != http.StatusNoContent {
		t.Fatalf("status = %d, want 204", rec.Code)
	}
	<-started

	waited := make(chan struct{})
	go func() {
		h.Wait()
		close(waited)
	}()
	select {
	case <-waited:
		t.Fatal("Wait returned while verification task was still running")
	case <-time.After(30 * time.Millisecond):
	}
	close(release)
	select {
	case <-waited:
	case <-time.After(2 * time.Second):
		t.Fatal("Wait did not return after verification task completed")
	}
}
