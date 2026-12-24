package blobs

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"strconv"
	"sync"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/testutil"
)

type uploadTestAPI struct {
	testAPI
}

func (a uploadTestAPI) PostV1BlobsUploads(w http.ResponseWriter, r *http.Request) {
	a.h.StartUpload(w, r)
}
func (a uploadTestAPI) GetV1BlobsUploadsUploadId(w http.ResponseWriter, r *http.Request, id string) {
	a.h.GetUpload(w, r, id)
}
func (a uploadTestAPI) PatchV1BlobsUploadsUploadId(w http.ResponseWriter, r *http.Request, id string, params api.PatchV1BlobsUploadsUploadIdParams) {
	a.h.PatchUpload(w, r, id, params)
}
func (a uploadTestAPI) DeleteV1BlobsUploadsUploadId(w http.ResponseWriter, r *http.Request, id string) {
	a.h.DeleteUpload(w, r, id)
}

type rangeMemBlobStore struct {
	*TestStore
}

func (r *rangeMemBlobStore) OpenRange(ctx context.Context, userID, sha string, start, end int64) (io.ReadCloser, int64, error) {
	rc, size, err := r.Open(ctx, userID, sha)
	if err != nil {
		return nil, 0, err
	}
	defer rc.Close()
	data, err := io.ReadAll(rc)
	if err != nil {
		return nil, 0, err
	}
	if end < 0 || end >= size {
		end = size - 1
	}
	return io.NopCloser(bytes.NewReader(data[start : end+1])), size, nil
}

func TestResumableUploadAndRangeDownload(t *testing.T) {
	baseStore := OpenTestStore(t)
	store := &rangeMemBlobStore{TestStore: baseStore}
	authSvc := auth.NewService(store.Auth, time.Hour, 24*time.Hour)
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	svc := NewService(store, 64<<20).SetAccountBytes(128 << 20)
	mgr := NewUploadManager(store, svc, 128<<20, log)
	t.Cleanup(mgr.CloseAll)
	h := NewHandler(store, svc, log)
	h.SetUploads(mgr)
	client := testutil.NewClient(t, testutil.NewServer(
		uploadTestAPI{testAPI: testAPI{h: h}},
		auth.Middleware(authSvc, log),
	))
	tok := signIn(t, authSvc, "resumable@example.com")

	payload := bytes.Repeat([]byte("0123456789abcdef"), 1024)
	sha := blobSHA(payload)

	// Start upload session.
	var state api.BlobUploadState
	if code := client.JSON(http.MethodPost, "/v1/blobs/uploads", tok, map[string]any{
		"sha256": sha,
		"size":   len(payload),
	}, &state); code != http.StatusCreated || state.UploadId == nil || state.Offset != 0 {
		t.Fatalf("start upload = %d %+v", code, state)
	}
	id := *state.UploadId

	// Starting again for the same (user, sha, size) resumes the same session.
	var resumed api.BlobUploadState
	if code := client.JSON(http.MethodPost, "/v1/blobs/uploads", tok, map[string]any{
		"sha256": sha,
		"size":   len(payload),
	}, &resumed); code != http.StatusCreated || *resumed.UploadId != id {
		t.Fatalf("resume start = %d %+v", code, resumed)
	}

	// Upload first half.
	half := len(payload) / 2
	resp := client.Do(http.MethodPatch, "/v1/blobs/uploads/"+id, tok, bytes.NewReader(payload[:half]), map[string]string{
		"Content-Type":  "application/offset+octet-stream",
		"Upload-Offset": "0",
	})
	if resp.StatusCode != http.StatusNoContent || resp.Header.Get("Upload-Offset") != strconv.Itoa(half) {
		t.Fatalf("patch 1 = %d offset=%s", resp.StatusCode, resp.Header.Get("Upload-Offset"))
	}

	// Mismatched offset returns 409 with current Upload-Offset.
	resp = client.Do(http.MethodPatch, "/v1/blobs/uploads/"+id, tok, bytes.NewReader(payload[:10]), map[string]string{
		"Content-Type":  "application/offset+octet-stream",
		"Upload-Offset": "0",
	})
	if resp.StatusCode != http.StatusConflict || resp.Header.Get("Upload-Offset") != strconv.Itoa(half) {
		t.Fatalf("mismatch patch = %d offset=%s", resp.StatusCode, resp.Header.Get("Upload-Offset"))
	}

	// GET reports server offset.
	resp = client.Do(http.MethodGet, "/v1/blobs/uploads/"+id, tok, nil, nil)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("get upload = %d", resp.StatusCode)
	}
	_ = json.NewDecoder(resp.Body).Decode(&state)
	resp.Body.Close()
	if state.Offset != int64(half) {
		t.Fatalf("GET offset = %d, want %d", state.Offset, half)
	}

	// Upload second half -> 201 Created.
	resp = client.Do(http.MethodPatch, "/v1/blobs/uploads/"+id, tok, bytes.NewReader(payload[half:]), map[string]string{
		"Content-Type":  "application/offset+octet-stream",
		"Upload-Offset": strconv.Itoa(half),
	})
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("patch 2 = %d", resp.StatusCode)
	}

	// Starting again after completion deduplicates with 200 exists=true.
	if code := client.JSON(http.MethodPost, "/v1/blobs/uploads", tok, map[string]any{
		"sha256": sha,
		"size":   len(payload),
	}, &state); code != http.StatusOK || !state.Exists {
		t.Fatalf("dedup start = %d %+v", code, state)
	}

	// Range download returns 206 with exact slice and Accept-Ranges.
	resp = client.Do(http.MethodGet, "/v1/blobs/"+sha, tok, nil, map[string]string{
		"Range": "bytes=16-31",
	})
	defer resp.Body.Close()
	slice, _ := io.ReadAll(resp.Body)
	if resp.StatusCode != http.StatusPartialContent || resp.Header.Get("Accept-Ranges") != "bytes" || !bytes.Equal(slice, payload[16:32]) {
		t.Fatalf("range GET = %d len=%d accept=%q", resp.StatusCode, len(slice), resp.Header.Get("Accept-Ranges"))
	}

	// Out-of-bounds range returns 416.
	resp = client.Do(http.MethodGet, "/v1/blobs/"+sha, tok, nil, map[string]string{
		"Range": "bytes=999999-",
	})
	if resp.StatusCode != http.StatusRequestedRangeNotSatisfiable {
		t.Fatalf("bad range GET = %d", resp.StatusCode)
	}
}

func TestResumableUploadMismatchHashAndCancel(t *testing.T) {
	store := OpenTestStore(t)
	authSvc := auth.NewService(store.Auth, time.Hour, 24*time.Hour)
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	svc := NewService(store, 64<<20).SetAccountBytes(128 << 20)
	mgr := NewUploadManager(store, svc, 128<<20, log)
	t.Cleanup(mgr.CloseAll)
	h := NewHandler(store, svc, log)
	h.SetUploads(mgr)
	client := testutil.NewClient(t, testutil.NewServer(
		uploadTestAPI{testAPI: testAPI{h: h}},
		auth.Middleware(authSvc, log),
	))
	tok := signIn(t, authSvc, "mismatch@example.com")

	badBody := []byte("wrong content")
	wrongSHA := blobSHA([]byte("expected content"))
	var state api.BlobUploadState
	if code := client.JSON(http.MethodPost, "/v1/blobs/uploads", tok, map[string]any{
		"sha256": wrongSHA,
		"size":   len(badBody),
	}, &state); code != http.StatusCreated {
		t.Fatalf("start = %d", code)
	}
	resp := client.Do(http.MethodPatch, "/v1/blobs/uploads/"+*state.UploadId, tok, bytes.NewReader(badBody), map[string]string{
		"Content-Type":  "application/offset+octet-stream",
		"Upload-Offset": "0",
	})
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("expected 400 on hash mismatch, got %d", resp.StatusCode)
	}

	// Cancel deletes session cleanly.
	if code := client.JSON(http.MethodPost, "/v1/blobs/uploads", tok, map[string]any{
		"sha256": wrongSHA,
		"size":   len(badBody),
	}, &state); code != http.StatusCreated {
		t.Fatalf("restart = %d", code)
	}
	resp = client.Do(http.MethodDelete, "/v1/blobs/uploads/"+*state.UploadId, tok, nil, nil)
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("delete = %d", resp.StatusCode)
	}
	resp = client.Do(http.MethodGet, "/v1/blobs/uploads/"+*state.UploadId, tok, nil, nil)
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("get after delete = %d", resp.StatusCode)
	}
}

func TestUploadManagerStartRetriesClosedOrExpiredSession(t *testing.T) {
	var mu sync.Mutex
	var committed int64
	store := &faultyBlobStore{
		statFn: func(_ context.Context, _, _ string) (int64, error) {
			mu.Lock()
			c := committed
			mu.Unlock()
			if c > 0 {
				return c, nil
			}
			return 0, ErrNotFound
		},
	}
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	svc := NewService(store, 64<<20).SetAccountBytes(128 << 20)
	mgr := NewUploadManager(store, svc, 128<<20, log)
	t.Cleanup(mgr.CloseAll)

	now := time.Now()
	mgr.now = func() time.Time {
		mu.Lock()
		defer mu.Unlock()
		return now
	}
	payload := []byte("retry-session-payload")
	sha := blobSHA(payload)

	// Subcase 1: session closes while Start waits on existing.mu (without committing).
	_, first, err := mgr.Start(context.Background(), "u1", sha, int64(len(payload)))
	if err != nil {
		t.Fatalf("first start: %v", err)
	}
	mgr.mu.Lock()
	existing := mgr.sessions[first.ID]
	mgr.mu.Unlock()
	existing.mu.Lock()
	started := make(chan struct{})
	type startRes struct {
		exists bool
		info   UploadInfo
		err    error
	}
	resCh := make(chan startRes, 1)
	go func() {
		close(started)
		ex, info, e := mgr.Start(context.Background(), "u1", sha, int64(len(payload)))
		resCh <- startRes{exists: ex, info: info, err: e}
	}()
	<-started
	time.Sleep(20 * time.Millisecond)
	mgr.removeSessionLocked(existing)
	existing.mu.Unlock()

	res := <-resCh
	if res.err != nil || res.exists || res.info.ID == "" || res.info.ID == first.ID {
		t.Fatalf("expected fresh session after closed race, got %+v", res)
	}

	// Subcase 2: session expires while Start waits on existing.mu (not yet swept).
	mgr.mu.Lock()
	second := mgr.sessions[res.info.ID]
	mgr.mu.Unlock()
	second.mu.Lock()
	started2 := make(chan struct{})
	resCh2 := make(chan startRes, 1)
	go func() {
		close(started2)
		ex, info, e := mgr.Start(context.Background(), "u1", sha, int64(len(payload)))
		resCh2 <- startRes{exists: ex, info: info, err: e}
	}()
	<-started2
	time.Sleep(20 * time.Millisecond)
	mu.Lock()
	now = now.Add(uploadSessionTTL + time.Second)
	mu.Unlock()
	second.mu.Unlock()

	res2 := <-resCh2
	if res2.err != nil || res2.exists || res2.info.ID == "" || res2.info.ID == res.info.ID {
		t.Fatalf("expected fresh session after expiry race, got %+v", res2)
	}

	// Subcase 3: session closes because the blob was committed while Start waited.
	mgr.mu.Lock()
	third := mgr.sessions[res2.info.ID]
	mgr.mu.Unlock()
	third.mu.Lock()
	started3 := make(chan struct{})
	resCh3 := make(chan startRes, 1)
	go func() {
		close(started3)
		ex, info, e := mgr.Start(context.Background(), "u1", sha, int64(len(payload)))
		resCh3 <- startRes{exists: ex, info: info, err: e}
	}()
	<-started3
	time.Sleep(20 * time.Millisecond)
	mu.Lock()
	committed = int64(len(payload))
	mu.Unlock()
	mgr.removeSessionLocked(third)
	third.mu.Unlock()

	res3 := <-resCh3
	if res3.err != nil || !res3.exists || res3.info.Size != int64(len(payload)) {
		t.Fatalf("expected exists=true after commit race, got %+v", res3)
	}
}
