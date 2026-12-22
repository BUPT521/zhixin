package httpx

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestRequestIDAcceptsValidAndReplacesInvalid(t *testing.T) {
	cases := []struct {
		name      string
		incoming  string
		wantExact string
	}{
		{"合法编号原样透传", "req_1234-ABCD", "req_1234-ABCD"},
		{"空值重新生成", "", ""},
		{"太短重新生成", "short", ""},
		{"含非法字符重新生成", "bad id with spaces", ""},
		{"超长重新生成", strings.Repeat("a", 65), ""},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			var ctxID string
			h := RequestID(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				ctxID = RequestIDFrom(r.Context())
				w.WriteHeader(http.StatusNoContent)
			}))
			req := httptest.NewRequest(http.MethodGet, "/", nil)
			if tc.incoming != "" {
				req.Header.Set("X-Request-Id", tc.incoming)
			}
			rec := httptest.NewRecorder()
			h.ServeHTTP(rec, req)

			headerID := rec.Header().Get("X-Request-Id")
			if headerID == "" || headerID != ctxID {
				t.Fatalf("header=%q ctx=%q, want non-empty match", headerID, ctxID)
			}
			if tc.wantExact != "" && headerID != tc.wantExact {
				t.Fatalf("got %q, want %q", headerID, tc.wantExact)
			}
			if tc.wantExact == "" && headerID == tc.incoming {
				t.Fatalf("invalid id %q should have been replaced", tc.incoming)
			}
			if !validRequestID.MatchString(headerID) {
				t.Fatalf("generated id %q failed validation", headerID)
			}
		})
	}
	if got := RequestIDFrom(context.Background()); got != "" {
		t.Fatalf("empty context id = %q, want empty", got)
	}
}

func TestProblemWritersAndBindingErrorHandler(t *testing.T) {
	t.Run("WriteProblemExtra 带扩展字段与请求编号", func(t *testing.T) {
		var rec *httptest.ResponseRecorder
		h := RequestID(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			WriteProblemExtra(w, r, http.StatusConflict, CodeConflict, "head mismatch", map[string]any{"head": 7})
		}))
		rec = httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodPost, "/v2/sync/push", nil)
		req.Header.Set("X-Request-Id", "req-conflict-1")
		h.ServeHTTP(rec, req)

		if rec.Code != http.StatusConflict {
			t.Fatalf("status=%d, want 409", rec.Code)
		}
		if ct := rec.Header().Get("Content-Type"); ct != "application/problem+json" {
			t.Fatalf("content-type=%q", ct)
		}
		p := decodeProblem(t, rec)
		if p.Code != CodeConflict || p.Type != "urn:zhixin:problem:conflict" || p.Status != 409 {
			t.Fatalf("unexpected problem: %+v", p)
		}
		if p.RequestId == nil || *p.RequestId != "req-conflict-1" {
			t.Fatalf("request_id=%v, want req-conflict-1", p.RequestId)
		}
		if p.Detail == nil || *p.Detail != "head mismatch" {
			t.Fatalf("detail=%v", p.Detail)
		}
		if p.Extra == nil || (*p.Extra)["head"] != float64(7) {
			t.Fatalf("extra=%v", p.Extra)
		}
	})

	t.Run("WriteInternal 记录错误但响应不泄漏内部信息", func(t *testing.T) {
		var buf bytes.Buffer
		log := slog.New(slog.NewJSONHandler(&buf, nil))
		rec := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodGet, "/v1/me", nil)
		req.Pattern = "GET /v1/me"
		req.Header.Set("X-Request-Id", "req-internal-1")
		RequestID(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			WriteInternal(w, r, log, errors.New("sql password leaked"))
		})).ServeHTTP(rec, req)

		if rec.Code != http.StatusInternalServerError {
			t.Fatalf("status=%d, want 500", rec.Code)
		}
		if strings.Contains(rec.Body.String(), "sql password leaked") {
			t.Fatalf("response leaked internal error: %s", rec.Body.String())
		}
		p := decodeProblem(t, rec)
		if p.Code != CodeInternal || p.Detail != nil {
			t.Fatalf("unexpected problem: %+v", p)
		}
		if !strings.Contains(buf.String(), "sql password leaked") || !strings.Contains(buf.String(), `"route":"GET /v1/me"`) {
			t.Fatalf("log missing expected fields: %s", buf.String())
		}
	})

	t.Run("BindingErrorHandler 返回 400 problem+json", func(t *testing.T) {
		rec := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodGet, "/v1/items", nil)
		BindingErrorHandler(rec, req, errors.New("missing limit"))
		if rec.Code != http.StatusBadRequest {
			t.Fatalf("status=%d, want 400", rec.Code)
		}
		p := decodeProblem(t, rec)
		if p.Code != CodeInvalidRequest || p.Detail == nil || *p.Detail != "missing limit" {
			t.Fatalf("unexpected problem: %+v", p)
		}
	})

	t.Run("TooMany 将小于 1 的等待秒数钳位为 1", func(t *testing.T) {
		rec := httptest.NewRecorder()
		TooMany(rec, httptest.NewRequest(http.MethodPost, "/", nil), 0)
		if rec.Code != http.StatusTooManyRequests || rec.Header().Get("Retry-After") != "1" {
			t.Fatalf("status=%d Retry-After=%q", rec.Code, rec.Header().Get("Retry-After"))
		}
		var p map[string]any
		if err := json.Unmarshal(rec.Body.Bytes(), &p); err != nil {
			t.Fatalf("decode: %v", err)
		}
		if p["code"] != string(CodeRateLimited) {
			t.Fatalf("code=%v", p["code"])
		}
	})
}

func TestHeadersAndRecorderEdgePaths(t *testing.T) {
	t.Run("Cacheable 负秒数钳位且无包装时直接写头", func(t *testing.T) {
		rec := httptest.NewRecorder()
		Cacheable(rec, -5)
		if got := rec.Header().Get("Cache-Control"); got != "public, max-age=0" {
			t.Fatalf("Cache-Control=%q, want public, max-age=0", got)
		}
	})

	t.Run("cacheGuard 先 Flush 时补齐默认头并支持 Unwrap", func(t *testing.T) {
		inner := httptest.NewRecorder()
		SecurityHeaders(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			uw, ok := w.(interface{ Unwrap() http.ResponseWriter })
			if !ok || uw.Unwrap() != inner {
				t.Error("cacheGuard.Unwrap did not return inner writer")
			}
			w.(http.Flusher).Flush()
		})).ServeHTTP(inner, httptest.NewRequest(http.MethodGet, "/", nil))

		if !inner.Flushed || inner.Code != http.StatusOK || inner.Header().Get("Cache-Control") != "no-store" {
			t.Fatalf("flushed=%v code=%d cc=%q", inner.Flushed, inner.Code, inner.Header().Get("Cache-Control"))
		}
	})

	t.Run("AccessLog 隐式 200、Flush、Unwrap 与路由兜底", func(t *testing.T) {
		var logs bytes.Buffer
		log := slog.New(slog.NewJSONHandler(&logs, nil))
		obs := &fakeObserver{}
		inner := httptest.NewRecorder()
		AccessLogWithObserver(log, obs)(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			uw, ok := w.(interface{ Unwrap() http.ResponseWriter })
			if !ok || uw.Unwrap() != inner {
				t.Error("statusRecorder.Unwrap did not return inner writer")
			}
			_, _ = w.Write([]byte("hi"))
			w.(http.Flusher).Flush()
		})).ServeHTTP(inner, httptest.NewRequest(http.MethodGet, "/nope", nil))

		if obs.status != http.StatusOK || obs.bytes != 2 || obs.route != "unmatched" || !inner.Flushed {
			t.Fatalf("obs=%+v flushed=%v", obs, inner.Flushed)
		}

		// Pattern falls back to r.Pattern when RecordPattern was not mounted.
		obs2 := &fakeObserver{}
		req2 := httptest.NewRequest(http.MethodGet, "/v1/me", nil)
		req2.Pattern = "GET /v1/me"
		AccessLogWithObserver(log, obs2)(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			w.WriteHeader(http.StatusNoContent)
		})).ServeHTTP(httptest.NewRecorder(), req2)
		if obs2.route != "GET /v1/me" || obs2.status != http.StatusNoContent {
			t.Fatalf("obs2=%+v", obs2)
		}
	})

	t.Run("Recover 透传 ErrAbortHandler", func(t *testing.T) {
		defer func() {
			if v := recover(); v != http.ErrAbortHandler {
				t.Fatalf("got panic %v, want http.ErrAbortHandler", v)
			}
		}()
		log := slog.New(slog.NewTextHandler(&bytes.Buffer{}, nil))
		Recover(log)(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {
			panic(http.ErrAbortHandler)
		})).ServeHTTP(httptest.NewRecorder(), httptest.NewRequest(http.MethodGet, "/", nil))
	})
}
