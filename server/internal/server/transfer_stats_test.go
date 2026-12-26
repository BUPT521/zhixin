package server

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/blobs"
)

func TestTransferStatsPrepaid(t *testing.T) {
	store := &recordedTransfers{up: 8, down: 8}
	cfg := testTransferConfig()
	cfg.stats = newTransferStats()
	handler := transferLimits(store, cfg, transferIP)(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "GET" {
			w.(interface{ UsePrepaid(int64) }).UsePrepaid(8)
			w.WriteHeader(206)
			if _, err := io.WriteString(w, "data"); err != nil {
				t.Fatal(err)
			}
		} else {
			r.Body.(interface{ UsePrepaid(int64) }).UsePrepaid(4)
			if data, err := io.ReadAll(r.Body); string(data) != "data" || err != nil {
				t.Fatalf("prepaid read: %q %v", data, err)
			}
		}
	}))
	handler.ServeHTTP(httptest.NewRecorder(), transferRequest("GET /v1/blobs/{sha256}", ""))
	handler.ServeHTTP(httptest.NewRecorder(), transferRequest("PATCH /v1/blobs/uploads/{upload_id}", "data"))
	if store.calls != 0 || store.up != 8 || store.down != 8 {
		t.Fatalf("prepaid accounting: %+v", store)
	}
	cfg.stats.recordEvent("unexpected", 10)
	cfg.stats.recordEvent("dedup", 20)
	rr := httptest.NewRecorder()
	cfg.stats.serve(rr)
	var result struct{ Requests, Events map[string]map[string]int64 }
	if err := json.Unmarshal(rr.Body.Bytes(), &result); err != nil {
		t.Fatal(err)
	}
	if result.Requests["download"]["bytes"] != 4 || result.Requests["upload"]["bytes"] != 4 || result.Events["range_download"]["count"] != 1 || result.Events["dedup"]["bytes"] != 20 || len(result.Events) != 2 {
		t.Fatal(rr.Body.String())
	}
}

func TestTransferStatsAdminOnly(t *testing.T) {
	h := newHarness(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken})
	const path = "/admin/v1/transfer-stats"
	token, _ := h.seedAccount("transfers@example.test", false)
	for _, cred := range []string{"", token} {
		if code := h.json("GET", path, cred, nil, nil); code != http.StatusUnauthorized && code != http.StatusForbidden {
			t.Fatalf("expected admin protection, got %d", code)
		}
	}
	var summary map[string]json.RawMessage
	if code := h.json("GET", path, testAdminToken, nil, &summary); code != http.StatusOK || len(summary) != 3 || summary["since"] == nil || summary["events"] == nil || summary["requests"] == nil {
		t.Fatalf("admin summary status=%d keys=%d", code, len(summary))
	}
}

func TestTransferStatsIncompleteDownload(t *testing.T) {
	cfg := testTransferConfig()
	cfg.stats = newTransferStats()
	handler := transferLimits(&recordedTransfers{}, cfg, transferIP)(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", "7")
		_, _ = io.WriteString(w, "short")
	}))
	handler.ServeHTTP(httptest.NewRecorder(), transferRequest("GET /v1/blobs/{sha256}", ""))
	if g := cfg.stats.requests["download"]; g == nil || g.Failed != 1 || g.Bytes != 5 {
		t.Fatal("incomplete response was not recorded")
	}
}

type partialDownloadStore struct{ blobs.Store }

func (partialDownloadStore) Stat(context.Context, string, string) (int64, error) {
	return 8, nil
}

func (partialDownloadStore) Open(context.Context, string, string) (io.ReadCloser, int64, error) {
	return io.NopCloser(strings.NewReader("data")), 8, nil
}

func (partialDownloadStore) PresignGet(context.Context, string, string) (string, string, bool, error) {
	return "https://example.test/file", "", true, nil
}

func TestTransferStatsFallbackDownload(t *testing.T) {
	cfg := testTransferConfig()
	cfg.stats = newTransferStats()
	store := partialDownloadStore{}
	h := blobs.NewHandler(store, nil, nil)
	h.SetTransferObserver(cfg.stats.recordEvent)
	h.SetDirectDownload(store, func(context.Context, string, int64) (int64, bool, error) {
		return 0, true, nil
	})
	const pattern = "GET /v1/blobs/{sha256}"
	const ticket = "X-Zhixin-Download-Ticket"
	handler := transferLimits(&recordedTransfers{}, cfg, transferIP)(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h.Get(w, r, strings.Repeat("a", 64), r.Header.Get(ticket) == "")
	}))
	direct := httptest.NewRecorder()
	handler.ServeHTTP(direct, transferRequest(pattern, ""))
	if direct.Code != http.StatusTemporaryRedirect || direct.Header().Get(ticket) == "" {
		t.Fatalf("download ticket missing, status=%d", direct.Code)
	}
	req := transferRequest(pattern, "")
	req.Header.Set(ticket, direct.Header().Get(ticket))
	rr := httptest.NewRecorder()
	handler.ServeHTTP(rr, req)
	if g := cfg.stats.events["direct_download"]; g == nil || g.Count != 1 || g.Bytes != 8 {
		t.Fatal("direct download must count the signed size")
	}
	if g := cfg.stats.events["fallback_download"]; g == nil || g.Count != 1 || g.Bytes != 4 || rr.Body.String() != "data" {
		t.Fatal("fallback download must count only the bytes written")
	}
	if g := cfg.stats.requests["download"]; g == nil || g.Count != 1 || g.Failed != 1 || g.Bytes != 4 {
		t.Fatal("incomplete fallback should count as one failed download")
	}
}

func TestTransferStatsSkipHeadAndRejectedRange(t *testing.T) {
	cfg := testTransferConfig()
	cfg.stats = newTransferStats()
	mux := http.NewServeMux()
	mux.Handle("GET /v1/backups/{id}", transferLimits(&recordedTransfers{}, cfg, transferIP)(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", "9")
		w.WriteHeader(http.StatusPartialContent)
		_, _ = io.WriteString(w, "123456789")
	})))
	head := httptest.NewRecorder()
	mux.ServeHTTP(head, transferRequest("HEAD /v1/backups/one", ""))
	if head.Code != http.StatusPartialContent || len(cfg.stats.requests) != 0 || len(cfg.stats.events) != 0 {
		t.Error("HEAD should not count as a download")
	}
	get := httptest.NewRecorder()
	mux.ServeHTTP(get, transferRequest("GET /v1/backups/one", ""))
	if get.Code != http.StatusTooManyRequests || cfg.stats.events["range_download"] != nil {
		t.Error("a rejected range was recorded as a partial transfer")
	}
	if g := cfg.stats.requests["download"]; g == nil || g.Count != 1 || g.Failed != 1 || g.Bytes != 0 {
		t.Fatal("only the rejected GET should count as a failed download")
	}
}
