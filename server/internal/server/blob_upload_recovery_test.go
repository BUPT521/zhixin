package server

import (
	"bytes"
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strconv"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/store/pg"
)

type unavailableUploadEndpoint struct {
	objectstore.Store
	url string
}

func (s unavailableUploadEndpoint) PresignUpload(context.Context, string, int64) (string, string, error) {
	return s.url, "", nil
}

type lostBlobReceipt struct{ *pg.BlobStore }

func (s lostBlobReceipt) Save(ctx context.Context, user, sha string, size int64, data io.Reader) error {
	if err := s.BlobStore.Save(ctx, user, sha, size, data); err != nil {
		return err
	}
	return context.DeadlineExceeded
}

func TestBlobFallbackLostReceiptReleasesSession(t *testing.T) {
	oss := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.Copy(io.Discard, r.Body)
		w.WriteHeader(http.StatusServiceUnavailable)
	}))
	defer oss.Close()
	dir := t.TempDir()
	const chunk = 2 << 20
	data := bytes.Repeat([]byte("data"), chunk/4+1)
	sha := blobSHA(data)
	h := newHarnessWithStores(t, map[string]string{
		"ZHIXIN_UPLOAD_SESSION_DIR": dir,
		// 只容纳一次完整预扣和会话请求，不够再次预扣或另付中转分片。
		"ZHIXIN_DAILY_UPLOAD_BYTES": strconv.Itoa(len(data) + 1024),
		"ZHIXIN_S3_ENDPOINT":        "objects.example.test", "ZHIXIN_S3_PUBLIC_ENDPOINT": "objects.example.test",
		"ZHIXIN_S3_REGION": "local", "ZHIXIN_S3_DIRECT_UPLOAD": "1",
		"ZHIXIN_S3_ACCESS_KEY": "test", "ZHIXIN_S3_SECRET_KEY": "test",
	}, func(s *Stores) {
		s.Objects = unavailableUploadEndpoint{s.Objects, oss.URL}
		s.Blobs = lostBlobReceipt{s.Blobs.(*pg.BlobStore)}
	})
	token, user := h.seedAccount("lost-receipt@example.test", true)
	const path = "/v1/blobs/uploads"
	in := map[string]any{"sha256": sha, "size": len(data), "direct": true, "multipart": true, "part_size": chunk}
	var id string
	for range 2 {
		var state api.BlobUploadState
		if code := h.json("POST", path, token, in, &state); code != 201 || state.DirectUrl == nil || state.UploadId == nil || (id != "" && id != *state.UploadId) {
			t.Fatalf("direct start: %d %+v", code, state)
		}
		id = *state.UploadId
		req, err := http.NewRequestWithContext(t.Context(), "PUT", *state.DirectUrl, bytes.NewReader(data))
		if err != nil {
			t.Fatal(err)
		}
		resp, err := oss.Client().Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if resp.StatusCode != 503 {
			t.Fatalf("direct PUT: %d", resp.StatusCode)
		}
	}
	in = map[string]any{"sha256": sha, "size": len(data), "direct": false, "fallback_upload_id": id}
	for _, offset := range []int{0, chunk} {
		var state api.BlobUploadState
		if code := h.json("POST", path, token, in, &state); code != 201 || state.UploadId == nil || *state.UploadId != id || state.Offset != int64(offset) || state.DirectUrl != nil {
			t.Fatalf("resume: %d %+v", code, state)
		}
		part := data[offset:min(offset+chunk, len(data))]
		resp := h.do("PATCH", path+"/"+id, token, bytes.NewReader(part), map[string]string{
			"Content-Type": "application/offset+octet-stream", "Upload-Offset": strconv.Itoa(offset), "X-Chunk-SHA256": blobSHA(part),
		})
		if offset == 0 && (resp.StatusCode != 204 || resp.Header.Get("Upload-Offset") != strconv.Itoa(chunk)) || offset == chunk && resp.StatusCode != 500 {
			t.Fatalf("patch at %d: %d", offset, resp.StatusCode)
		}
	}
	// 客户端收到 exists=true 就结束，不会再发空 PATCH 或 DELETE。
	var done api.BlobUploadState
	if code := h.json("POST", path, token, in, &done); code != 200 || !done.Exists || done.Offset != int64(len(data)) {
		t.Fatalf("dedup: %d %+v", code, done)
	}
	if code := h.json("GET", path+"/"+id, token, nil, nil); code != 404 {
		t.Fatalf("completed upload still occupies a session: %d", code)
	}
	if left, err := filepath.Glob(filepath.Join(dir, "zhixin-upload-*")); err != nil || len(left) != 0 {
		t.Fatalf("staging files: %v %v", left, err)
	}
	if used, err := h.stores.Blobs.Used(t.Context(), user); err != nil || used != int64(len(data)) {
		t.Fatalf("attachment quota: %d %v", used, err)
	}
	if got := testutilReadBody(t, h.do("GET", "/v1/blobs/"+sha, token, nil, nil)); !bytes.Equal(got, data) {
		t.Fatalf("downloaded %d bytes, want %d", len(got), len(data))
	}
}
