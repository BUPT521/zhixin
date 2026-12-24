package server

import (
	"bytes"
	"io"
	"net/http"
	"testing"
)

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
