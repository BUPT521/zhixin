package admin

import (
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/glitchtip"
)

func TestErrorsAdminMapsTimeoutAndUpstreamStatus(t *testing.T) {
	slow := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		time.Sleep(150 * time.Millisecond)
		_, _ = w.Write([]byte(`[]`))
	}))
	defer slow.Close()
	client, err := glitchtip.New(slow.URL+"/errors", "secret-readonly-token", 30*time.Millisecond)
	if err != nil {
		t.Fatal(err)
	}
	handler := NewErrorsAdmin(client, slog.New(slog.NewTextHandler(io.Discard, nil)))
	rec := httptest.NewRecorder()
	handler.ListIssues(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/errors/issues", nil), api.GetAdminV1ErrorsIssuesParams{})
	if rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("timeout status = %d, body = %s", rec.Code, rec.Body.String())
	}
	var problem struct {
		Code string `json:"code"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &problem)
	if problem.Code != "unavailable" || strings.Contains(rec.Body.String(), "secret-readonly-token") {
		t.Fatalf("timeout problem = %s", rec.Body.String())
	}

	failing := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "internal upstream body with secret-readonly-token", http.StatusInternalServerError)
	}))
	defer failing.Close()
	client, err = glitchtip.New(failing.URL+"/errors", "secret-readonly-token", time.Second)
	if err != nil {
		t.Fatal(err)
	}
	handler = NewErrorsAdmin(client, slog.New(slog.NewTextHandler(io.Discard, nil)))
	rec = httptest.NewRecorder()
	handler.ListIssues(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/errors/issues", nil), api.GetAdminV1ErrorsIssuesParams{})
	if rec.Code != http.StatusBadGateway || strings.Contains(rec.Body.String(), "secret-readonly-token") ||
		strings.Contains(rec.Body.String(), "internal upstream") {
		t.Fatalf("upstream status = %d, body = %s", rec.Code, rec.Body.String())
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &problem)
	if problem.Code != "upstream_failed" {
		t.Fatalf("upstream code = %q", problem.Code)
	}
}

func TestErrorsAdminValidatesInputBeforeCallingUpstream(t *testing.T) {
	client, err := glitchtip.New("http://127.0.0.1:1", "token", time.Second)
	if err != nil {
		t.Fatal(err)
	}
	handler := NewErrorsAdmin(client, slog.New(slog.NewTextHandler(io.Discard, nil)))
	cases := []func(http.ResponseWriter, *http.Request){
		func(w http.ResponseWriter, r *http.Request) {
			handler.ListIssues(w, r, api.GetAdminV1ErrorsIssuesParams{Status: ptr("bad")})
		},
		func(w http.ResponseWriter, r *http.Request) {
			handler.ListIssues(w, r, api.GetAdminV1ErrorsIssuesParams{Limit: ptr(101)})
		},
		func(w http.ResponseWriter, r *http.Request) { handler.GetIssue(w, r, "not-a-number") },
		func(w http.ResponseWriter, r *http.Request) { handler.GetEvent(w, r, "7", "not-an-event") },
	}
	for _, invoke := range cases {
		rec := httptest.NewRecorder()
		invoke(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/errors/issues", nil))
		if rec.Code != http.StatusBadRequest {
			t.Fatalf("invalid input status = %d, body = %s", rec.Code, rec.Body.String())
		}
	}
}

func ptr[T any](v T) *T { return &v }
