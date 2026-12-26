package server

import (
	"encoding/json"
	"net/http"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

func TestBackupDownloadChecksObjectBeforeSuccess(t *testing.T) {
	h := newHarness(t, map[string]string{"ZHIXIN_DAILY_DOWNLOAD_BYTES": "10"})
	token, user := h.seedAccount("restore@example.test", true)
	const data = "0123456789"
	resp := upload(h, token, []byte(data), ClientSchemaVersion)
	var item struct{ ID string }
	if err := json.NewDecoder(resp.Body).Decode(&item); err != nil || item.ID == "" {
		t.Fatalf("upload status=%d: %v", resp.StatusCode, err)
	}
	path := "/v1/backups/" + item.ID
	key := objectstore.BackupKey(user, item.ID)
	objects := h.stores.Objects
	if err := objects.Remove(t.Context(), key); err != nil {
		t.Fatal(err)
	}
	put := func(raw string) {
		t.Helper()
		if err := objects.Put(t.Context(), key, strings.NewReader(raw), objectstore.Info{Size: int64(len(raw))}); err != nil {
			t.Fatal(err)
		}
	}
	check := func(want int) {
		t.Helper()
		for _, headers := range []map[string]string{
			nil,
			{"Range": "bytes=1-3"},
			{"Range": "bytes=2-", "If-Range": `"other"`},
		} {
			r := h.do("GET", path, token, nil, headers)
			if r.StatusCode != want || r.Header.Get("Content-Type") != "application/problem+json" || r.Header.Get("X-Content-SHA256") != "" || r.Header.Get("ETag") != "" {
				t.Errorf("headers=%v response=%d %v, want %d problem", headers, r.StatusCode, r.Header, want)
				continue
			}
			if p := readProblem(t, r); p.Status != want || p.RequestID == "" {
				t.Errorf("problem=%+v", p)
			}
		}
	}
	check(http.StatusNotFound)
	put(data[:5])
	check(http.StatusInternalServerError)
	put(data + "extra")
	check(http.StatusInternalServerError)

	// 修复原件后仍能使用原编号。拒绝交付的请求没有消耗下载额度。
	put(data)
	etag := `"` + blobSHA([]byte(data)) + `"`
	r := h.do("GET", path, token, nil, map[string]string{"Range": "bytes=10-"})
	if r.StatusCode != 416 || r.Header.Get("Content-Range") != "bytes */10" || r.Header.Get("Accept-Ranges") != "bytes" || r.Header.Get("ETag") != etag {
		t.Errorf("invalid offset: %d %v", r.StatusCode, r.Header)
	}
	r = h.do("GET", path, token, nil, nil)
	if got := testutilReadBody(t, r); r.StatusCode != 200 || string(got) != data || r.Header.Get("ETag") != etag {
		t.Fatalf("restored: %d %q", r.StatusCode, got)
	}
}
