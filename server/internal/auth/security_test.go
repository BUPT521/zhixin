package auth

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"testing/synctest"
	"time"

	"github.com/BUPT521/zhixin/server/internal/httpx"
)

func TestPasswordResetInvalidatesLoginCodeAndPendingGrants(t *testing.T) {
	ctx := t.Context()
	s, _, mail := newCodeService(t)
	const email = "reset@example.test"
	tok, err := s.signUp(ctx, email, "password1", "")
	if err != nil {
		t.Fatal(err)
	}
	p, err := s.Authenticate(ctx, tok.AccessToken)
	if err != nil {
		t.Fatal(err)
	}
	hash, err := s.currentPasswordHash(ctx, p, "password1")
	if err != nil {
		t.Fatal(err)
	}
	if err := s.RequestLoginVerification(ctx, email); err != nil {
		t.Fatal(err)
	}
	code := mail.lastCode(t)
	if err := s.RequestPasswordReset(ctx, email); err != nil {
		t.Fatal(err)
	}
	if err := s.ResetPassword(ctx, email, mail.lastCode(t), "password2"); err != nil {
		t.Fatal(err)
	}
	if _, err := s.LoginWithCode(ctx, email, code, ""); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("old login code: %v", err)
	}
	if _, err := s.issue(ctx, p.UserID, "device", hash); !errors.Is(err, ErrInvalidCredentials) {
		t.Fatalf("pending login: %v", err)
	}
	if _, _, err := s.createAPIKey(ctx, p, "late", hash); !errors.Is(err, ErrInvalidCredentials) {
		t.Fatalf("pending grant: %v", err)
	}
	if err := s.issueAccountCode(ctx, p.UserID, PurposeLogin, KindEmail, email, hash); !errors.Is(err, ErrInvalidCode) {
		t.Fatalf("pending code: %v", err)
	}
	if err := s.RequestLoginVerification(ctx, email); err != nil {
		t.Fatal(err)
	}
	if _, err := s.LoginWithCode(ctx, email, mail.lastCode(t), ""); err != nil {
		t.Fatal(err)
	}
}

func TestKeyGrantChecksSessionAndPassword(t *testing.T) {
	s := NewService(OpenTestStore(t), time.Hour, 24*time.Hour)
	ctx := t.Context()
	tok, err := s.signUp(ctx, "keys@example.test", "password1", "")
	if err != nil {
		t.Fatal(err)
	}
	p, err := s.Authenticate(ctx, tok.AccessToken)
	if err != nil {
		t.Fatal(err)
	}
	hash, err := s.currentPasswordHash(ctx, p, "password1")
	if err != nil {
		t.Fatal(err)
	}
	if _, _, err := s.createAPIKey(ctx, p, "old", "different"); !errors.Is(err, ErrInvalidCredentials) {
		t.Fatalf("wrong password version: %v", err)
	}
	if _, _, err := s.createAPIKey(ctx, p, "valid", hash); err != nil {
		t.Fatal(err)
	}
	if n, err := s.store.RevokeCredentials(ctx, p.UserID); err != nil || n != 1 {
		t.Fatalf("revoke count %d: %v", n, err)
	}
	if _, _, err := s.createAPIKey(ctx, p, "late", hash); !errors.Is(err, ErrInvalidCredentials) {
		t.Fatalf("ended session: %v", err)
	}
}

func TestCodeVersionProtectsReplacementAndCooldown(t *testing.T) {
	st := OpenTestStore(t)
	ctx := t.Context()
	now := time.Now().UTC().Truncate(time.Microsecond)
	c := Code{Kind: KindEmail, Identifier: "test@example.test", Purpose: PurposeVerifyContact, CreatedAt: now, ExpiresAt: now.Add(5 * time.Minute), Cooldown: time.Minute}
	results := make(chan error, 2)
	for _, version := range []string{"one", "two"} {
		v := c
		v.CodeHash = version
		go func() { results <- st.PutCode(ctx, v) }()
	}
	first, second := <-results, <-results
	if first != nil {
		first, second = second, first
	}
	if first != nil || !errors.Is(second, ErrCodeTooSoon) {
		t.Fatalf("simultaneous issue: %v, %v", first, second)
	}
	old, err := st.Code(ctx, c.Purpose, c.Kind, c.Identifier)
	if err != nil {
		t.Fatal(err)
	}
	c.CreatedAt = now.Add(time.Minute)
	c.CodeHash = "new"
	if err := st.PutCode(ctx, c); err != nil {
		t.Fatal(err)
	}
	if _, err := st.IncrementCodeAttempts(ctx, c.Purpose, c.Kind, c.Identifier, old.CodeHash); !errors.Is(err, ErrNotFound) {
		t.Fatalf("stale count: %v", err)
	}
	if err := st.DeleteCode(ctx, c.Purpose, c.Kind, c.Identifier, old.CodeHash); err != nil {
		t.Fatal(err)
	}
	if count, err := st.IncrementCodeAttempts(ctx, c.Purpose, c.Kind, c.Identifier, c.CodeHash); err != nil || count != 1 {
		t.Fatalf("replacement attempts %d: %v", count, err)
	}
}

func TestIdentityLimitUsesAccount(t *testing.T) {
	h := &Handler{codeLimits: httpx.New(1, 1, time.Minute), svc: NewService(&stubStore{}, time.Hour, time.Hour)}
	for _, id := range []string{strings.Repeat("a", 4096), "not-an-id", strings.Repeat("b", 32), strings.Repeat("c", 32)} {
		r := httptest.NewRequest("POST", "/", nil)
		r = r.WithContext(WithPrincipal(r.Context(), Principal{UserID: "u"}))
		w := httptest.NewRecorder()
		h.RequestIdentityVerification(w, r, id)
		if len(id) != 32 && h.codeLimits.Len() != 0 {
			t.Fatal("invalid id added a rate limit key")
		}
		if id[0] == 'c' && w.Code != http.StatusTooManyRequests {
			t.Fatalf("different identity, same account: %d", w.Code)
		}
	}
	if h.codeLimits.Len() != 1 {
		t.Fatalf("unexpected buckets: %d", h.codeLimits.Len())
	}
}

func TestPasswordQueueLimitCancellationAndTimeout(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		b := NewPasswordBudget(64)
		if err := b.Acquire(t.Context()); err != nil {
			t.Fatal(err)
		}
		ctx, cancel := context.WithCancel(t.Context())
		results := make(chan error, 2)
		go func() { results <- b.Acquire(ctx) }()
		go func() { results <- b.Acquire(t.Context()) }()
		synctest.Wait()
		start := time.Now()
		if err := b.Acquire(t.Context()); !errors.Is(err, errPasswordBusy) || !time.Now().Equal(start) {
			t.Fatalf("full queue: %v", err)
		}
		cancel()
		if err := <-results; !errors.Is(err, context.Canceled) {
			t.Fatalf("cancel: %v", err)
		}
		if err := <-results; !errors.Is(err, errPasswordBusy) || time.Since(start) != passwordQueueTimeout {
			t.Fatalf("deadline: %v", err)
		}
		b.Release()
		if len(b.waiters) != 0 || len(b.slots) != 0 {
			t.Fatalf("leaked waiters %d or slots %d", len(b.waiters), len(b.slots))
		}
	})
}
