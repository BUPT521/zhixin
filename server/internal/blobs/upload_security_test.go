package blobs

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"testing/iotest"
	"testing/synctest"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
)

func smallUploads(t *testing.T, budget int64) (*UploadManager, *faultyBlobStore) {
	t.Helper()
	st := &faultyBlobStore{}
	m := NewUploadManager(st, NewService(st, 256).SetAccountBytes(512), budget, nil)
	t.Cleanup(func() { m.removeFile = os.Remove; m.CloseAll() })
	return m, st
}

func startSmall(t *testing.T, m *UploadManager, user, body string) UploadInfo {
	t.Helper()
	_, info, err := m.Start(t.Context(), user, blobSHA([]byte(body)), int64(len(body)))
	if err != nil {
		t.Fatal(err)
	}
	return info
}

func sendPart(t *testing.T, m *UploadManager, user string, info UploadInfo, part string, n int64) (UploadInfo, bool, error) {
	t.Helper()
	return m.Append(t.Context(), httptest.NewRecorder(), user, info.ID, info.Offset, io.NopCloser(strings.NewReader(part)), n)
}

func TestConcurrentStartSingleFile(t *testing.T) {
	m, _ := smallUploads(t, 16)
	const workers = 20
	start := make(chan struct{})
	results := make(chan string, workers)
	for range workers {
		go func() {
			<-start
			_, info, err := m.Start(t.Context(), "a", shaA, 9)
			if err != nil {
				t.Error(err)
			}
			results <- info.ID
		}()
	}
	close(start)
	id := <-results
	for i := 1; i < workers; i++ {
		if got := <-results; got != id || got == "" {
			t.Errorf("duplicate sessions %s %s", id, got)
		}
	}
	if len(m.sessions) != 1 {
		t.Fatalf("sessions=%d", len(m.sessions))
	}
	if _, err := m.Get("other", id); !errors.Is(err, ErrUploadNotFound) {
		t.Fatal(err)
	}
	startSmall(t, m, "a", "second")
	if _, _, err := m.Start(t.Context(), "a", shaA, 10); !errors.Is(err, ErrTooManyUploads) {
		t.Fatal(err)
	}
	for i := 2; i < maxUploadSessions; i++ {
		startSmall(t, m, fmt.Sprint(i), "file")
	}
	if _, _, err := m.Start(t.Context(), "new", shaA, 10); !errors.Is(err, ErrUploadBusy) {
		t.Fatal(err)
	}
	m.PurgeUser("a")
	if len(m.sessions) != maxUploadSessions-2 {
		t.Fatal(len(m.sessions))
	}
}

func TestRetryUploadFinalCommit(t *testing.T) {
	m, st := smallUploads(t, 4)
	info := startSmall(t, m, "u", "data")
	errSave := errors.New("temporary failure")
	st.saveFn = func(_ context.Context, _, _ string, _ int64, data io.Reader) error {
		if b, err := io.ReadAll(data); err != nil || string(b) != "data" {
			t.Fatalf("commit body = %q %v", b, err)
		}
		if st.saveCalls == 1 {
			return errSave
		}
		return nil
	}
	if _, _, err := sendPart(t, m, "u", info, "data", 4); !errors.Is(err, errSave) {
		t.Fatal(err)
	}
	info = startSmall(t, m, "u", "data")
	if info.Offset != info.Size || m.TempBudget().TryAcquire(1) {
		t.Fatal("complete staged upload lost or budget released too early")
	}
	stalled := io.NopCloser(iotest.ErrReader(os.ErrDeadlineExceeded))
	if _, _, err := m.Append(t.Context(), httptest.NewRecorder(), "u", info.ID, info.Offset, stalled, -1); !errors.Is(err, os.ErrDeadlineExceeded) || st.saveCalls != 1 {
		t.Fatalf("confirmation timeout: saves=%d err=%v", st.saveCalls, err)
	}
	if _, done, err := sendPart(t, m, "u", info, "", 0); err != nil || !done {
		t.Fatalf("retry without retransmit: %v %v", done, err)
	}
	if !m.TempBudget().TryAcquire(4) {
		t.Fatal("budget not released")
	}
	st.statFn = func(context.Context, string, string) (int64, error) { return 4, nil }
	if exists, _, err := m.Start(t.Context(), "u", info.SHA256, info.Size); !exists || err != nil {
		t.Fatalf("lost receipt: %v %v", exists, err)
	}
}

func TestUploadExpiryRequiresProgress(t *testing.T) {
	m, _ := smallUploads(t, 32)
	now := time.Unix(1_800_000_000, 0)
	m.now = func() time.Time { return now }
	const data = "abcdefghijklmnop"
	info := startSmall(t, m, "u", data)
	now = now.Add(20 * time.Minute)
	if resumed := startSmall(t, m, "u", data); resumed != info {
		t.Fatal("idle resume prolonged expiry")
	}
	for _, n := range []int64{0, -1} {
		if _, _, err := sendPart(t, m, "u", info, "", n); !errors.Is(err, ErrEmptyChunk) {
			t.Fatal(err)
		}
	}
	wrong := info
	wrong.Offset++
	if _, _, err := sendPart(t, m, "u", wrong, "a", 1); err == nil {
		t.Fatal("accepted wrong offset")
	}
	if got, err := m.Get("u", info.ID); err != nil || got != info {
		t.Fatalf("query prolonged expiry: %+v %v", got, err)
	}
	now = info.ExpiresAt
	if _, err := m.Get("u", info.ID); !errors.Is(err, ErrUploadNotFound) {
		t.Fatal("expired session visible")
	}
	info = startSmall(t, m, "u", data)
	end := now.Add(uploadMaxLifetime)
	for range 5 {
		now = now.Add(20 * time.Minute)
		next, _, err := sendPart(t, m, "u", info, "a", 1)
		if err != nil {
			t.Fatal(err)
		}
		info = next
	}
	if !info.ExpiresAt.Equal(end) {
		t.Fatal(info.ExpiresAt)
	}
	now = end
	m.sweep()
	if len(m.sessions) != 0 || !m.TempBudget().TryAcquire(32) {
		t.Fatal("expired reservation was retained")
	}
}

func TestUploadSharedCapacityCleanupRetryAndAccountQuota(t *testing.T) {
	m, st := smallUploads(t, 6)
	ctx := t.Context()
	a := startSmall(t, m, "a", "abcd")
	b := startSmall(t, m, "b", "abcd")
	path := m.sessions[a.ID].file.Name()
	if !m.TempBudget().TryAcquire(4) {
		t.Fatal("regular reservation failed")
	}
	if _, _, err := sendPart(t, m, "a", a, "abc", 3); !errors.Is(err, ErrUploadBusy) {
		t.Fatal(err)
	}
	m.TempBudget().Release(4)
	if _, _, err := sendPart(t, m, "a", a, "abc", 3); err != nil {
		t.Fatal(err)
	}
	if _, _, err := sendPart(t, m, "b", b, "abcd", 4); !errors.Is(err, ErrUploadBusy) {
		t.Fatal(err)
	}
	m.removeFile = func(string) error { return os.ErrPermission }
	m.PurgeUser("a")
	if m.TempBudget().TryAcquire(4) {
		t.Fatal("failed removal released capacity")
	}
	m.removeFile = os.Remove
	m.sweep()
	if _, err := os.Stat(path); !errors.Is(err, os.ErrNotExist) {
		t.Fatal(err)
	}
	if _, err := m.Get("b", b.ID); err != nil {
		t.Fatal(err)
	}
	st.usedFn = func(context.Context, string) (int64, error) { return 512, nil }
	var full *StorageFullError
	if _, _, err := m.Start(ctx, "a", shaA, 4); !errors.As(err, &full) {
		t.Fatalf("start quota: %v", err)
	}
	st.reserveFn = func(context.Context, string, string, int64, int64) (int64, error) {
		return 512, &StorageFullError{Used: 512, Limit: 512}
	}
	if _, _, err := sendPart(t, m, "b", b, "abcd", 4); !errors.As(err, &full) {
		t.Fatalf("commit quota: %v", err)
	}
	if len(m.sessions) != 0 || !m.TempBudget().TryAcquire(6) {
		t.Fatal("commit rejection retained capacity")
	}
}

func TestConcurrentAttachmentSavesSerialize(t *testing.T) {
	for _, failFirst := range []bool{true, false} {
		t.Run(fmt.Sprint(failFirst), func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				st := &reservationBlobStore{}
				svc := NewService(st, 10)
				entered := make(chan struct{})
				release := make(chan struct{})

				var stored, reserved bool
				failure := errors.New("save failed")
				st.reserveGenFn = func(context.Context, string, string, int64, int64) (int64, int64, error) {
					reserved = true
					return 1, int64(st.reserveCalls), nil
				}
				st.saveFn = func(context.Context, string, string, int64, io.Reader) error {
					first := st.saveCalls == 1
					if first {
						close(entered)
						<-release
					}
					if first == failFirst {
						return failure
					}
					stored = true
					return nil
				}
				st.releaseGenFn = func(context.Context, string, string, int64) error { reserved = stored; return nil }
				results := make(chan error, 2)
				put := func() { results <- svc.Put(t.Context(), "u", shaA, 1, strings.NewReader("a")) }
				go put()
				<-entered
				go put()
				synctest.Wait()
				if st.reserveCalls != 1 {
					t.Fatal("new upload reserved before earlier upload finished")
				}
				close(release)
				a, b := <-results, <-results
				if !stored || !reserved || st.reserveCalls != 2 || st.releaseCalls != 1 || !errors.Is(errors.Join(a, b), failure) {
					t.Fatalf("stored=%v reserved=%v, %v %v", stored, reserved, a, b)
				}
			})
		})
	}
}

func TestChunkStagingWriteFailureIsServerError(t *testing.T) {
	m, st := smallUploads(t, 4)
	info := startSmall(t, m, "u", "abcd")
	s := m.sessions[info.ID]
	path := s.file.Name()
	if err := s.file.Close(); err != nil {
		t.Fatal(err)
	}
	// A read-only handle still supports Seek, so the failure occurs during copy.
	readOnly, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	s.file = readOnly
	h := NewHandler(st, m.svc, slog.New(slog.NewTextHandler(io.Discard, nil)))
	h.SetUploads(m)
	r := httptest.NewRequest("PATCH", "/", strings.NewReader("abcd"))
	r = r.WithContext(auth.WithPrincipal(r.Context(), auth.Principal{UserID: "u"}))
	w := httptest.NewRecorder()
	h.PatchUpload(w, r, info.ID, api.PatchV1BlobsUploadsUploadIdParams{})
	if w.Code != http.StatusInternalServerError || strings.Contains(w.Body.String(), path) {
		t.Fatalf("staging failure: %d %s", w.Code, w.Body.String())
	}
	if !m.TempBudget().TryAcquire(4) {
		t.Fatal("failed write retained temporary storage reservation")
	}
	m.TempBudget().Release(4)
}

func TestChunkHTTPErrorCodes(t *testing.T) {
	m, st := smallUploads(t, 2)
	h := NewHandler(st, m.svc, slog.Default())
	h.SetUploads(m)
	req := func(method, body string) *http.Request {
		r := httptest.NewRequest(method, "/", strings.NewReader(body))
		return r.WithContext(auth.WithPrincipal(r.Context(), auth.Principal{UserID: "u"}))
	}
	start := func(sha string, size int64) *httptest.ResponseRecorder {
		w := httptest.NewRecorder()
		h.StartUpload(w, req("POST", fmt.Sprintf(`{"sha256":%q,"size":%d}`, sha, size)))
		return w
	}
	info := startSmall(t, m, "u", "abcd")
	startSmall(t, m, "u", "efgh")
	if got := start(shaA, 4); got.Code != 429 {
		t.Fatalf("concurrent limit: %d", got.Code)
	}
	for _, tc := range []struct {
		body string
		code int
	}{{"", 400}, {"abc", 503}} {
		w := httptest.NewRecorder()
		h.PatchUpload(w, req("PATCH", tc.body), info.ID, api.PatchV1BlobsUploadsUploadIdParams{})
		if w.Code != tc.code {
			t.Fatalf("patch error: %d %s", w.Code, w.Body.String())
		}
	}
	st.usedFn = func(context.Context, string) (int64, error) { return 511, nil }
	if got := start(shaA, 4); got.Code != 413 || !strings.Contains(got.Body.String(), "storage_full") {
		t.Fatalf("quota: %d %s", got.Code, got.Body.String())
	}
}

func TestChunkReadTimeoutResumesFromLastConfirmedOffset(t *testing.T) {
	m, st := smallUploads(t, 4)
	h := NewHandler(st, m.svc, slog.Default())
	h.SetUploads(m)
	info := startSmall(t, m, "u", "abcd")
	info, _, err := sendPart(t, m, "u", info, "ab", 2)
	if err != nil {
		t.Fatal(err)
	}
	ctx := auth.WithPrincipal(t.Context(), auth.Principal{UserID: "u"})
	patch := func(body io.Reader) *httptest.ResponseRecorder {
		w := httptest.NewRecorder()
		req := httptest.NewRequestWithContext(ctx, "PATCH", "/", body)
		h.PatchUpload(w, req, info.ID, api.PatchV1BlobsUploadsUploadIdParams{UploadOffset: info.Offset})
		return w
	}
	w := patch(io.MultiReader(strings.NewReader("c"), iotest.ErrReader(os.ErrDeadlineExceeded)))
	if w.Code != http.StatusRequestTimeout || !strings.Contains(w.Body.String(), "unavailable") {
		t.Fatalf("timeout: %d %s", w.Code, w.Body)
	}
	if got, err := m.Get("u", info.ID); err != nil || got.Offset != 2 || st.saveCalls != 0 {
		t.Fatalf("interrupted upload: offset=%d saves=%d err=%v", got.Offset, st.saveCalls, err)
	}
	if w := patch(strings.NewReader("cd")); w.Code != http.StatusCreated || st.saveCalls != 1 {
		t.Fatalf("retry: %d %s saves=%d", w.Code, w.Body, st.saveCalls)
	}
}
