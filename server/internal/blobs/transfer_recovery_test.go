package blobs

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

type recoverySigner struct{}

func (recoverySigner) PresignUpload(context.Context, string, int64) (string, string, error) {
	return "https://example.org/part", "", nil
}

type recoveryBody struct {
	io.ReadCloser
	paid int64
}

func (b *recoveryBody) UsePrepaid(n int64) { b.paid += n }

type recoveryWriter struct {
	*httptest.ResponseRecorder
	paid int64
}

func (w *recoveryWriter) UsePrepaid(n int64) { w.paid += n }

type ticketErrorWriter struct {
	*httptest.ResponseRecorder
	tickets  *downloadTickets
	unlocked bool
}

func (w *ticketErrorWriter) WriteHeader(code int) {
	if w.tickets.mu.TryLock() {
		w.unlocked = true
		w.tickets.mu.Unlock()
	}
	w.ResponseRecorder.WriteHeader(code)
}

func TestTicketErrorResponseOutsideLock(t *testing.T) {
	h := &Handler{}
	id := h.tickets.issue("user", shaA, 4)
	h.tickets.dir = filepath.Join(t.TempDir(), "missing")
	for ticket, want := range map[string]int{"expired": 409, id: 503} {
		req := httptest.NewRequest("GET", "/", nil)
		req.Header.Set(ticketHeader, ticket)
		w := &ticketErrorWriter{ResponseRecorder: httptest.NewRecorder(), tickets: &h.tickets}
		if _, ok := h.proxyCredit(w, req, "user", shaA, 4, 4); ok || w.Code != want || !w.unlocked {
			t.Fatalf("credit=%v status=%d unlocked=%v", ok, w.Code, w.unlocked)
		}
	}
	if h.tickets.index[id].remaining != 4 {
		t.Fatal("failed claim consumed credit")
	}
}

func TestFallbackRestoresPaidUpload(t *testing.T) {
	dir := t.TempDir()
	ctx := t.Context()
	sha := blobSHA([]byte("data"))
	var charged int64
	restore := func() *UploadManager {
		m, _ := smallUploads(t, 16)
		m.svc.SetObjectStore(objectstore.NewMemory())
		m.SetDirectUpload(recoverySigner{}, func(_ context.Context, _ string, size int64) (int64, bool, error) {
			charged += size
			return 0, true, nil
		})
		if err := m.Restore(dir); err != nil {
			t.Fatal(err)
		}
		return m
	}
	m := restore()
	_, initial, err := m.start(ctx, "owner", sha, 4, 0, "", uploadOptions{direct: true})
	if err != nil || initial.directURL == nil {
		t.Fatalf("direct %v", err)
	}
	m.shutdown()
	m = restore()
	opts := uploadOptions{fallbackID: initial.ID}
	if _, _, err = m.start(ctx, "other", sha, 4, 0, "", opts); !errors.Is(err, ErrUploadNotFound) {
		t.Fatalf("cross-account %v", err)
	}
	if _, _, err = m.start(ctx, "owner", sha, 5, 0, "", opts); !errors.Is(err, ErrUploadNotFound) {
		t.Fatalf("wrong size %v", err)
	}
	_, fallback, err := m.start(ctx, "owner", sha, 4, 0, "", opts)
	if err != nil || fallback.ID != initial.ID || fallback.directURL != nil || fallback.Offset != 0 {
		t.Fatalf("fallback %+v %v", fallback, err)
	}
	for i, part := range []string{"da", "ta"} {
		m.shutdown()
		m = restore()
		body := &recoveryBody{ReadCloser: io.NopCloser(strings.NewReader(part))}
		_, complete, err := m.Append(ctx, httptest.NewRecorder(), "owner", initial.ID, int64(i*2), body, 2)
		if err != nil || complete != (i == 1) || body.paid != 2 || charged != 4 {
			t.Fatalf("part %d complete=%v paid=%d charged=%d %v", i, complete, body.paid, charged, err)
		}
	}
}

func TestPartialDownloadsRestoreTicketAndBoundProxyCredit(t *testing.T) {
	dir := t.TempDir()
	ctx := t.Context()
	var charged int64
	restore := func() *Handler {
		store := &faultyBlobStore{}
		h := NewHandler(store, NewService(store, 128), slog.Default())
		h.SetDirectDownload(&stubPresigner{}, func(_ context.Context, _ string, n int64) (int64, bool, error) {
			if charged+n > 5 {
				return 10, false, nil
			}
			charged += n
			return 0, true, nil
		})
		if err := h.RestoreTickets(dir); err != nil {
			t.Fatal(err)
		}
		return h
	}
	h := restore()
	shaB := blobSHA([]byte("second"))
	out := api.BlobDownloadsResult{Items: []api.BlobDownload{{Sha256: shaB, Size: 7}, {Sha256: shaA, Size: 5}}}
	if err := h.authorizePartial(ctx, "user", &out); err != nil || len(out.Items) != 1 || out.Items[0].Sha256 != shaA || out.Denied == nil || len(*out.Denied) != 1 || (*out.Denied)[0] != shaB || charged != 5 {
		t.Fatalf("grant %+v %d %v", out, charged, err)
	}
	id := out.Items[0].Ticket
	h = restore()
	if err := h.authorizePartial(ctx, "user", &out); err != nil || len(out.Items) != 1 || out.Items[0].Ticket != id || charged != 5 {
		t.Fatalf("reuse %+v %d %v", out, charged, err)
	}
	req := httptest.NewRequest("GET", "/", nil)
	req.Header.Set(ticketHeader, id)
	check := func(user, sha string, n, written int64, allow bool) {
		t.Helper()
		w := &recoveryWriter{ResponseRecorder: httptest.NewRecorder()}
		settle, ok := h.proxyCredit(w, req, user, sha, 5, n)
		if ok != allow {
			t.Fatalf("proxy grant %v want %v", ok, allow)
		}
		if !allow {
			if w.paid != 0 || w.Code != 409 {
				t.Fatalf("denied %d paid=%d", w.Code, w.paid)
			}
			return
		}
		if w.paid != n {
			t.Fatalf("proxy paid %d want %d", w.paid, n)
		}
		settle(written)
	}
	check("other", shaA, 5, 0, false)
	check("user", shaB, 5, 0, false)
	check("user", shaA, 5, 2, true)
	h = restore()
	check("user", shaA, 5, 0, false)
	check("user", shaA, 3, 3, true)
	h = restore()
	check("user", shaA, 1, 0, false)
	other := h.tickets.issue("other", shaA, 5)
	h.PurgeTickets("user")
	h = restore()
	if h.tickets.valid(id, "user", shaA, 5) || !h.tickets.valid(other, "other", shaA, 5) {
		t.Fatal("purge affected the wrong tickets")
	}
}

type partLister struct {
	objectstore.MultipartStore
	parts []objectstore.UploadedPart
	err   error
}

func (p *partLister) ListParts(context.Context, string, string) ([]objectstore.UploadedPart, error) {
	return p.parts, p.err
}
func (*partLister) SignPart(context.Context, string, string, int, int64) (string, string, error) {
	return "https://example.org/part", "", nil
}

func TestMultipartSigningWindowAndLostReceipt(t *testing.T) {
	m, _ := smallUploads(t, 16)
	objects := objectstore.NewMemory()
	m.svc.SetObjectStore(objects)
	lister := &partLister{}
	m.multipart = lister
	ctx := t.Context()
	s := &uploadSession{userID: "user", id: newUploadID(), size: 9*minPartSize + 1, multipartID: "id", partSize: minPartSize, direct: true}
	var state UploadInfo
	if err := m.prepareParts(ctx, s, &state); err != nil || !*state.moreParts || len(*state.parts) != 8 {
		t.Fatalf("first window %v %+v", err, state)
	}
	for i := 1; i <= 8; i++ {
		lister.parts = append(lister.parts, objectstore.UploadedPart{Number: i, Size: minPartSize, ETag: "uploaded"})
	}
	if err := m.prepareParts(ctx, s, &state); err != nil || *state.moreParts || len(*state.parts) != 2 || (*state.parts)[0].Number != 9 || (*state.parts)[1].Size != 1 {
		t.Fatalf("second window %v %+v", err, state)
	}
	if err := m.completeMultipart(ctx, s); !errors.Is(err, ErrUploadBusy) {
		t.Fatalf("premature completion %v", err)
	}
	for _, p := range []objectstore.UploadedPart{{Number: 1, Size: minPartSize, ETag: "duplicate"}, {Number: 11, Size: 1, ETag: "invalid"}, {Number: 10, Size: 2, ETag: "too long"}, {Number: 10, Size: 1}} {
		lister.parts = append(lister.parts[:8], p)
		if err := m.completeMultipart(ctx, s); !errors.Is(err, ErrHashMismatch) {
			t.Fatalf("invalid part %+v %v", p, err)
		}
	}
	lister.err = objectstore.ErrNotFound
	s.size = 4
	if err := objects.Put(ctx, s.stagingKey()+".part", strings.NewReader("data"), objectstore.Info{Size: 4}); err != nil {
		t.Fatal(err)
	}
	if err := m.completeMultipart(ctx, s); err != nil || !s.merged || s.offset != s.size {
		t.Fatalf("lost receipt %v", err)
	}
}
