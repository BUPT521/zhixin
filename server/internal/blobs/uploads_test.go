package blobs

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"strconv"
	"testing"
	"testing/synctest"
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
	if resp.StatusCode != http.StatusRequestedRangeNotSatisfiable || resp.Header.Get("Content-Range") != "bytes */"+strconv.Itoa(len(payload)) ||
		resp.Header.Get("Accept-Ranges") != "bytes" || resp.Header.Get("ETag") != `"`+sha+`"` {
		t.Fatalf("bad range GET = %d headers=%v", resp.StatusCode, resp.Header)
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
	for _, action := range []string{"delete", "expire"} {
		t.Run(action, func(t *testing.T) {
			m, st := smallUploads(t, 32)
			now := time.Now()
			m.now = func() time.Time { return now }
			first := startSmall(t, m, "u", "data")
			st.statFn = func(context.Context, string, string) (int64, error) {
				st.statFn = nil
				if action == "expire" {
					now = first.ExpiresAt
				} else if err := m.Delete("u", first.ID); err != nil {
					t.Fatal(err)
				}
				return 0, ErrNotFound
			}
			next := startSmall(t, m, "u", "data")
			if next.ID == "" || next.ID == first.ID || len(m.sessions) != 1 {
				t.Fatalf("expected one replacement session, got %+v", next)
			}
		})
	}
}

func TestUploadManagerStartDuringCommit(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		m, st := smallUploads(t, 32)
		first := startSmall(t, m, "u", "data")
		done := make(chan struct{})
		started := false
		st.statFn = func(context.Context, string, string) (int64, error) {
			if started {
				return first.Size, nil
			}
			started = true
			// The initial lookup sees no file. Let the final chunk reach
			// storage before Start uses that lookup to choose a session.
			go func() {
				defer close(done)
				if _, complete, err := sendPart(t, m, "u", first, "data", first.Size); err != nil || !complete {
					t.Errorf("commit: complete=%v err=%v", complete, err)
				}
			}()
			synctest.Wait()
			return 0, ErrNotFound
		}

		exists, info, err := m.Start(t.Context(), "u", first.SHA256, first.Size)
		<-done
		if err != nil || !exists || info.Offset != first.Size || len(m.sessions) != 0 {
			t.Fatalf("expected committed attachment, got exists=%v info=%+v sessions=%d err=%v", exists, info, len(m.sessions), err)
		}
	})
}
