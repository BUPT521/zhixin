package nowpay

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

type errPurchaseStore struct {
	fakePurchases
	latestErr error
	byKeyErr  error
	failErr   error
}

func (e *errPurchaseStore) LatestPurchaseLink(context.Context, string, time.Time) (Purchase, bool, error) {
	if e.latestErr != nil {
		return Purchase{}, false, e.latestErr
	}
	return e.fakePurchases.LatestPurchaseLink(context.Background(), "", time.Time{})
}

func (e *errPurchaseStore) PurchaseByClientRequestNo(ctx context.Context, userID, key string) (Purchase, bool, error) {
	if e.byKeyErr != nil {
		return Purchase{}, false, e.byKeyErr
	}
	return e.fakePurchases.PurchaseByClientRequestNo(ctx, userID, key)
}

func (e *errPurchaseStore) FailPurchaseLink(ctx context.Context, outRequestNo string) error {
	if e.failErr != nil {
		return e.failErr
	}
	return e.fakePurchases.FailPurchaseLink(ctx, outRequestNo)
}

type errBalanceStore struct{ err error }

func (e errBalanceStore) SaveBalance(context.Context, string, int64, time.Time) error { return e.err }

func TestClientValidationAndMalformedResponses(t *testing.T) {
	t.Run("Charge wraps gateway failure", func(t *testing.T) {
		caller := &fakeCaller{err: errors.New("dial timeout")}
		_, err := newTestClient(t, caller).Charge(t.Context())
		if err == nil || !strings.Contains(err.Error(), methodCharge) || !strings.Contains(err.Error(), "dial timeout") {
			t.Fatalf("Charge() err = %v", err)
		}
	})

	t.Run("Balance rejects overlong buyer and invalid as_of_time", func(t *testing.T) {
		caller := &fakeCaller{replies: map[string]string{
			methodQuota: `{"code":"10000","quota_unit":"POINT","total":10,"used":2,"remaining":8,"as_of_time":"not-a-time"}`,
		}}
		client := newTestClient(t, caller)
		if _, err := client.Balance(t.Context(), strings.Repeat("u", 129)); err == nil || !strings.Contains(err.Error(), "受益人") {
			t.Fatalf("overlong buyer err = %v", err)
		}
		before := time.Now()
		bal, err := client.Balance(t.Context(), "user_1")
		after := time.Now()
		if err != nil {
			t.Fatal(err)
		}
		if bal.AsOf.Before(before) || bal.AsOf.After(after) {
			t.Fatalf("invalid as_of_time should fall back to query start, got %v", bal.AsOf)
		}
	})

	t.Run("Purchase validates inputs and response fields", func(t *testing.T) {
		client := newTestClient(t, &fakeCaller{})
		if _, err := client.Purchase(t.Context(), PurchaseRequest{OutRequestNo: "np_1", Buyer: ""}); err == nil {
			t.Fatal("empty buyer must fail")
		}
		if _, err := client.Purchase(t.Context(), PurchaseRequest{OutRequestNo: "", Buyer: "user_1"}); err == nil {
			t.Fatal("empty out_request_no must fail")
		}
		for _, tc := range []struct {
			name  string
			reply string
			err   error
			want  string
		}{
			{"gateway error", "", errors.New("upstream down"), "upstream down"},
			{"missing purchase_url", `{"code":"10000","expire_time":"2099-01-01 00:00:00"}`, nil, "缺少购买链接"},
			{"invalid expire_time", `{"code":"10000","purchase_url":"https://pay.test/x","expire_time":"bad"}`, nil, "缺少有效期"},
		} {
			t.Run(tc.name, func(t *testing.T) {
				caller := &fakeCaller{err: tc.err, replies: map[string]string{methodPurchase: tc.reply}}
				_, err := newTestClient(t, caller).Purchase(t.Context(), PurchaseRequest{OutRequestNo: "np_1", Buyer: "user_1"})
				if err == nil || !strings.Contains(err.Error(), tc.want) {
					t.Fatalf("Purchase() err = %v, want %q", err, tc.want)
				}
			})
		}
	})

	t.Run("Verify and Refresh validate buyer and request no", func(t *testing.T) {
		client := newTestClient(t, &fakeCaller{})
		if _, err := client.Verify(t.Context(), VerifyRequest{OutRequestNo: "nc_1", Buyer: " ", Amount: 1, Reason: "x"}); err == nil {
			t.Fatal("Verify must reject blank buyer")
		}
		if _, err := client.Refresh(t.Context(), VerifyRequest{OutRequestNo: "nc_1", Buyer: " "}); err == nil {
			t.Fatal("Refresh must reject blank buyer")
		}
		if _, err := client.Refresh(t.Context(), VerifyRequest{OutRequestNo: "", Buyer: "user_1"}); err == nil {
			t.Fatal("Refresh must reject empty out_request_no")
		}
	})

	t.Run("do reports invalid status JSON and invalid business JSON", func(t *testing.T) {
		badStatus := &fakeCaller{replies: map[string]string{methodCharge: `{not-json`}}
		if _, err := newTestClient(t, badStatus).Charge(t.Context()); err == nil || !strings.Contains(err.Error(), "解析") {
			t.Fatalf("bad status JSON err = %v", err)
		}
		badBiz := &fakeCaller{replies: map[string]string{methodQuota: `{"code":"10000","total":"wrong-type"}`}}
		if _, err := newTestClient(t, badBiz).Balance(t.Context(), "user_1"); err == nil || !strings.Contains(err.Error(), "业务字段") {
			t.Fatalf("bad business JSON err = %v", err)
		}
	})
}

func TestHandlerDisabledErrorsAndRateLimits(t *testing.T) {
	t.Run("disabled handler handles all three endpoints", func(t *testing.T) {
		h := NewDisabledHandler(nil, 8)
		h.limit, h.global = httpx.Disabled(), httpx.Disabled()

		rec := httptest.NewRecorder()
		h.Overview(rec, request(http.MethodGet, "/v1/me/model-quota-purchases", ""))
		if rec.Code != http.StatusOK {
			t.Fatalf("Overview code = %d, want 200", rec.Code)
		}
		rec = httptest.NewRecorder()
		h.Balance(rec, request(http.MethodGet, "/v1/me/model-quota-purchases/quota", ""))
		if rec.Code != http.StatusOK {
			t.Fatalf("Balance code = %d, want 200", rec.Code)
		}
		rec = httptest.NewRecorder()
		h.Purchase(rec, request(http.MethodPost, "/v1/me/model-quota-purchases", `{}`))
		if rec.Code != http.StatusServiceUnavailable {
			t.Fatalf("Purchase code = %d, want 503", rec.Code)
		}
	})

	t.Run("Overview handles capability error non-point balance and purchase link", func(t *testing.T) {
		capFail := newTestHandler(newTestClient(t, &fakeCaller{err: errors.New("charge failed")}), &fakePurchases{})
		rec := httptest.NewRecorder()
		capFail.Overview(rec, request(http.MethodGet, "/v1/me/model-quota-purchases", ""))
		if rec.Code != http.StatusServiceUnavailable {
			t.Fatalf("Overview cap error code = %d, want 503", rec.Code)
		}

		caller := &fakeCaller{replies: map[string]string{
			methodCharge: purchaseCapability,
			methodQuota:  `{"code":"10000","quota_unit":"COUNT","total":10,"used":2,"remaining":8}`,
		}}
		store := &errPurchaseStore{
			fakePurchases: fakePurchases{
				has: true,
				latest: Purchase{
					OutRequestNo: "np_latest", SKU: "S1", URL: "https://pay.test/x",
					State: PurchaseReady, ExpiresAt: time.Now().Add(time.Hour),
				},
			},
		}
		h := NewHandler(newTestClient(t, caller), store, errBalanceStore{err: errors.New("db down")}, "", slog.New(slog.NewTextHandler(io.Discard, nil)), 8)
		h.limit, h.global = httpx.Disabled(), httpx.Disabled()
		rec = httptest.NewRecorder()
		h.Overview(rec, request(http.MethodGet, "/v1/me/model-quota-purchases", ""))
		if rec.Code != http.StatusOK {
			t.Fatalf("Overview code = %d, want 200", rec.Code)
		}
		view := decode[api.QuotaPurchaseOverview](t, rec)
		if view.BalanceUnavailable == nil || !*view.BalanceUnavailable {
			t.Fatalf("non-point balance should set BalanceUnavailable, got %+v", view)
		}
		if view.LatestPurchase == nil || view.LatestPurchase.OutRequestNo != "np_latest" || view.LatestPurchase.SkuId == nil || *view.LatestPurchase.SkuId != "S1" {
			t.Fatalf("LatestPurchase = %+v", view.LatestPurchase)
		}

		// LatestPurchaseLink error is logged and does not break the overview.
		store.latestErr = errors.New("read failed")
		caller.replies[methodQuota] = `{"code":"10000","quota_unit":"POINT","total":10,"used":2,"remaining":8}`
		rec = httptest.NewRecorder()
		h.Overview(rec, request(http.MethodGet, "/v1/me/model-quota-purchases", ""))
		if rec.Code != http.StatusOK {
			t.Fatalf("Overview with latestErr code = %d, want 200", rec.Code)
		}
		view = decode[api.QuotaPurchaseOverview](t, rec)
		if view.BalancePoints != 8 || view.LatestPurchase != nil {
			t.Fatalf("unexpected overview = %+v", view)
		}
	})

	t.Run("Balance handles gateway error and nil balances store", func(t *testing.T) {
		h := NewHandler(newTestClient(t, &fakeCaller{err: errors.New("boom")}), nil, nil, "", slog.New(slog.NewTextHandler(io.Discard, nil)), 8)
		h.limit, h.global = httpx.Disabled(), httpx.Disabled()
		rec := httptest.NewRecorder()
		h.Balance(rec, request(http.MethodGet, "/v1/me/model-quota-purchases/quota", ""))
		if rec.Code != http.StatusServiceUnavailable {
			t.Fatalf("Balance gateway error code = %d, want 503", rec.Code)
		}
		h.saveBalance(t.Context(), "user_1", 10, time.Now())
	})

	t.Run("Purchase validates JSON length charge failure and store errors", func(t *testing.T) {
		h := newTestHandler(newTestClient(t, &fakeCaller{err: errors.New("charge down")}), &fakePurchases{})

		rec := httptest.NewRecorder()
		h.Purchase(rec, request(http.MethodPost, "/v1/me/model-quota-purchases", `{bad`))
		if rec.Code != http.StatusBadRequest {
			t.Fatalf("bad JSON code = %d, want 400", rec.Code)
		}

		rec = httptest.NewRecorder()
		h.Purchase(rec, request(http.MethodPost, "/v1/me/model-quota-purchases", `{"client_request_no":"`+strings.Repeat("a", 65)+`"}`))
		if rec.Code != http.StatusBadRequest {
			t.Fatalf("overlong client_request_no code = %d, want 400", rec.Code)
		}

		rec = httptest.NewRecorder()
		h.Purchase(rec, request(http.MethodPost, "/v1/me/model-quota-purchases", `{"client_request_no":"req-1"}`))
		if rec.Code != http.StatusServiceUnavailable {
			t.Fatalf("charge error code = %d, want 503", rec.Code)
		}

		caller := &fakeCaller{replies: map[string]string{methodCharge: purchaseCapability}, failPurchase: 1}
		store := &errPurchaseStore{byKeyErr: errors.New("select failed")}
		h = NewHandler(newTestClient(t, caller), store, nil, "", slog.New(slog.NewTextHandler(io.Discard, nil)), 8)
		h.limit, h.global = httpx.Disabled(), httpx.Disabled()
		rec = httptest.NewRecorder()
		h.Purchase(rec, request(http.MethodPost, "/v1/me/model-quota-purchases", `{"sku_id":"S1","client_request_no":"req-1"}`))
		if rec.Code != http.StatusServiceUnavailable {
			t.Fatalf("PurchaseByClientRequestNo error code = %d, want 503", rec.Code)
		}

		store.byKeyErr = nil
		store.failErr = errors.New("mark failed")
		rec = httptest.NewRecorder()
		h.Purchase(rec, request(http.MethodPost, "/v1/me/model-quota-purchases", `{"sku_id":"S1","client_request_no":"req-1"}`))
		if rec.Code != http.StatusServiceUnavailable {
			t.Fatalf("FailPurchaseLink error code = %d, want 503", rec.Code)
		}
	})

	t.Run("rate limiters reject Overview Balance and Purchase with 429", func(t *testing.T) {
		caller := &fakeCaller{replies: map[string]string{
			methodCharge: purchaseCapability,
			methodQuota:  `{"code":"10000","quota_unit":"POINT","total":10,"used":0,"remaining":10}`,
		}}
		h := NewHandler(newTestClient(t, caller), &fakePurchases{}, &fakeBalances{}, "", slog.New(slog.NewTextHandler(io.Discard, nil)), 8)
		h.limit = httpx.New(0.001, 1, time.Minute, 8)
		h.global = httpx.Disabled()

		// Consume the single token.
		rec := httptest.NewRecorder()
		h.Balance(rec, request(http.MethodGet, "/v1/me/model-quota-purchases/quota", ""))
		if rec.Code != http.StatusOK {
			t.Fatalf("first Balance code = %d, want 200", rec.Code)
		}
		for _, tc := range []struct {
			name string
			call func(http.ResponseWriter, *http.Request)
			req  *http.Request
		}{
			{"Overview", h.Overview, request(http.MethodGet, "/v1/me/model-quota-purchases", "")},
			{"Balance", h.Balance, request(http.MethodGet, "/v1/me/model-quota-purchases/quota", "")},
			{"Purchase", h.Purchase, request(http.MethodPost, "/v1/me/model-quota-purchases", `{}`)},
		} {
			rec = httptest.NewRecorder()
			tc.call(rec, tc.req)
			if rec.Code != http.StatusTooManyRequests || rec.Header().Get("Retry-After") == "" {
				t.Fatalf("%s rate limit: code=%d Retry-After=%q", tc.name, rec.Code, rec.Header().Get("Retry-After"))
			}
		}

		// Ensure principal context works cleanly on global limiter too.
		h.limit = httpx.Disabled()
		h.global = httpx.NewGlobal(httpx.Limit{PerSecond: 0.001, Burst: 1})
		_ = h.global.TakeOne()
		rec = httptest.NewRecorder()
		h.Overview(rec, request(http.MethodGet, "/v1/me/model-quota-purchases", "").WithContext(auth.WithPrincipal(t.Context(), auth.Principal{UserID: "user_2", ContactVerified: true})))
		if rec.Code != http.StatusTooManyRequests {
			t.Fatalf("global rate limit code = %d, want 429", rec.Code)
		}
	})
}
