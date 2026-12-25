package blobs

import (
	"context"
	"log/slog"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/testutil"
)

func (a directAPI) PostV1BlobsDownloads(w http.ResponseWriter, r *http.Request) {
	a.h.Downloads(w, r)
}

func TestBatchDownloadsChargeOnlyNewObjects(t *testing.T) {
	shaB := blobSHA([]byte("second"))
	store := &faultyBlobStore{statFn: func(_ context.Context, _, sha string) (int64, error) {
		switch sha {
		case shaA:
			return 5, nil
		case shaB:
			return 7, nil
		default:
			return 0, ErrNotFound
		}
	}}
	h := NewHandler(store, NewService(store, 128), slog.Default())
	c := testutil.NewClient(t, testutil.NewServer(directAPI{h: h}, func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			user := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
			next.ServeHTTP(w, r.WithContext(auth.WithPrincipal(r.Context(), auth.Principal{UserID: user})))
		})
	}))
	const path = "/v1/blobs/downloads"
	var charged int64
	allowed := true
	in := map[string]any{"hashes": []string{shaA, shaA, shaB, blobSHA([]byte("missing"))}}
	var out api.BlobDownloadsResult
	if code := c.JSON("POST", path, "user", in, &out); code != 200 || out.Items == nil || len(out.Items) != 0 {
		t.Fatal("disabled presigning")
	}
	h.SetDirectDownload(&stubPresigner{url: "https://example.org/object", ok: true},
		func(_ context.Context, _ string, n int64) (int64, bool, error) {
			if !allowed {
				return 10, false, nil
			}
			charged += n
			return 0, true, nil
		})
	if code := c.JSON("POST", path, "user", in, &out); code != 200 || len(out.Items) != 2 || charged != 12 {
		t.Fatalf("batch %d %d %v", code, charged, out)
	}
	ticket := out.Items[0].Ticket
	if !validUploadID(ticket) {
		t.Fatal("missing ticket")
	}
	in["tickets"] = map[string]string{shaA: ticket, shaB: ticket}
	if code := c.JSON("POST", path, "user", in, &out); code != 200 || charged != 19 || out.Items[0].Ticket != ticket {
		t.Fatalf("wrong amount %d %d", code, charged)
	}
	renew := func(user string) string {
		t.Helper()
		resp := c.Do("GET", "/v1/blobs/"+shaA+"?direct=1", user, nil, map[string]string{ticketHeader: ticket})
		defer resp.Body.Close()
		if resp.StatusCode != 307 {
			t.Fatalf("renew %d", resp.StatusCode)
		}
		return resp.Header.Get(ticketHeader)
	}
	if renew("user") != ticket || charged != 19 {
		t.Fatal("recharged valid ticket")
	}
	if renew("other") == ticket || charged != 24 {
		t.Fatal("cross-account ticket")
	}
	expired := h.tickets.index[ticket]
	expired.expires = time.Now().Add(-time.Second)
	h.tickets.index[ticket] = expired
	if renew("user") == ticket || charged != 29 {
		t.Fatal("expired ticket")
	}
	allowed = false
	var denied testutil.Problem
	if code := c.JSON("POST", path, "user", in, &denied); code != 429 || denied.Extra["resource"] != "download" || charged != 29 {
		t.Fatalf("denied %d %+v", code, denied)
	}
	in["hashes"] = []string{shaA, shaA, shaA, shaA, shaA}
	if code := c.JSON("POST", path, "user", in, nil); code != 400 {
		t.Fatalf("oversized batch %d", code)
	}
}

func TestSweepAbandonedDirectUploads(t *testing.T) {
	m, _ := smallUploads(t, 16)
	objects := objectstore.NewMemory()
	m.svc.SetObjectStore(objects)
	now := time.Now()
	m.now = func() time.Time { return now }
	for key, age := range map[string]time.Duration{
		objectstore.UploadStagingPrefix + "u/old.part":  3 * time.Hour,
		objectstore.UploadStagingPrefix + "u/old.check": 3 * time.Hour,
		objectstore.UploadStagingPrefix + "u/live.part": time.Minute,
		objectstore.AttachmentKey("u", shaA):            24 * time.Hour,
	} {
		if err := objects.PutAt(t.Context(), key, strings.NewReader("data"), objectstore.Info{Size: 4}, now.Add(-age)); err != nil {
			t.Fatal(err)
		}
	}
	m.sweepDirect(t.Context())
	if left, err := objects.List(t.Context(), objectstore.UploadStagingPrefix); err != nil || len(left) != 1 || !strings.HasSuffix(left[0].Key, "live.part") {
		t.Fatalf("stale cleanup %v %v", left, err)
	}
	if _, err := objects.Stat(t.Context(), objectstore.AttachmentKey("u", shaA)); err != nil {
		t.Fatal(err)
	}
}
