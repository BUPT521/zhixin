package server

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"strings"
	"testing"
)

func TestSyncPullFitsDownloadBudgetWithMathAndCode(t *testing.T) {
	h := newHarness(t, map[string]string{"ZHIXIN_DAILY_DOWNLOAD_BYTES": "4096"})
	token := h.signUp("pull-budget@example.com")
	stem := strings.Repeat("x < y && y > z\n", 200)
	body := map[string]any{"generation": 1, "rows": []map[string]any{{
		"table_name": "question", "row_id": "q1", "updated_at": "2026-01-01T00:00:00.000Z",
		"payload": map[string]any{"id": "q1", "stem": stem},
	}}}
	if code := h.json("POST", "/v2/sync/push", token, body, nil); code != http.StatusOK {
		t.Fatalf("push status %d", code)
	}
	resp := h.do("GET", "/v2/sync/pull?generation=1", token, nil, map[string]string{"Accept-Encoding": "identity"})
	data := testutilReadBody(t, resp)
	if resp.StatusCode != http.StatusOK || len(data) > 4096 {
		t.Fatalf("pull status %d, bytes %d", resp.StatusCode, len(data))
	}
	var page struct {
		Rows []struct{ Payload map[string]string }
	}
	if err := json.Unmarshal(data, &page); err != nil || len(page.Rows) != 1 || page.Rows[0].Payload["stem"] != stem {
		t.Fatalf("pull changed question text: %v", err)
	}
}

func TestTransferHTTPSharedLimits(t *testing.T) {
	h := newHarness(t, map[string]string{"ZHIXIN_DAILY_UPLOAD_BYTES": "4", "ZHIXIN_DAILY_DOWNLOAD_BYTES": "4"})
	token := h.signUp("transfer@b.cn")
	body := []byte("abcd")
	path := "/v1/blobs/" + blobSHA(body)
	check := func(r *http.Response, status int, contains string) {
		t.Helper()
		data, err := io.ReadAll(r.Body)
		if err != nil || r.StatusCode != status || !bytes.Contains(data, []byte(contains)) {
			t.Fatalf("want %d %q got %d %s %v", status, contains, r.StatusCode, data, err)
		}
		if status == 429 && r.Header.Get("Retry-After") == "" {
			t.Fatal("missing Retry-After")
		}
	}
	check(h.do("PUT", path, token, bytes.NewReader(body), nil), 201, "")
	check(upload(h, token, []byte("zip"), ClientSchemaVersion), 429, "transfer_daily_limit")
	check(h.do("GET", path, token, nil, map[string]string{"Range": "bytes=0-1"}), 206, "ab")
	check(h.do("GET", path, token, nil, nil), 429, "transfer_daily_limit")
	check(h.do("GET", path, token, nil, map[string]string{"Range": "bytes=2-3"}), 206, "cd")
	check(h.do("GET", "/v2/sync/state", token, nil, nil), 429, "transfer_daily_limit")
	check(h.do("GET", path, "", nil, nil), 401, "")
}
