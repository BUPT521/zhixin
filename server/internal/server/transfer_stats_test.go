package server

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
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
