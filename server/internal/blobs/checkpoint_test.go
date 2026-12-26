package blobs

import (
	"context"
	"errors"
	"io"
	"net/http/httptest"
	"os"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/backup"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

func TestPurgeDirectAndFallbackSessionsAfterRestart(t *testing.T) {
	dir := t.TempDir()
	objects := objectstore.NewMemory()
	restore := func() *UploadManager {
		m, _ := smallUploads(t, 16)
		m.svc.SetObjectStore(objects)
		m.SetDirectUpload(recoverySigner{}, func(context.Context, string, int64) (int64, bool, error) {
			return 0, true, nil
		})
		if err := m.Restore(dir); err != nil {
			t.Fatal(err)
		}
		return m
	}
	m := restore()
	start := func(sha string, opts uploadOptions) UploadInfo {
		t.Helper()
		_, info, err := m.start(t.Context(), "u", sha, 4, 0, "", opts)
		if err != nil {
			t.Fatal(err)
		}
		return info
	}
	a := start(blobSHA([]byte("data")), uploadOptions{direct: true})
	b := start(blobSHA([]byte("file")), uploadOptions{direct: true})
	start(b.SHA256, uploadOptions{fallbackID: b.ID})
	m.shutdown()
	m = restore()
	if err := m.purgeUser("u", true); err != nil || len(m.sessions) != 2 {
		t.Fatalf("clearing backups affected attachments: %v", err)
	}
	m.removeFile = func(path string) error {
		if strings.HasSuffix(path, "direct-"+a.ID+".json") {
			return os.ErrPermission
		}
		return os.Remove(path)
	}
	if err := m.PurgeUser("u"); !errors.Is(err, ErrUploadBusy) {
		t.Fatalf("failed to revoke checkpoint: %v", err)
	}
	if _, err := m.Get("u", a.ID); !errors.Is(err, ErrUploadNotFound) {
		t.Fatalf("session available during cleanup: %v", err)
	}
	m.removeFile = os.Remove
	if err := m.PurgeUser("u"); err != nil || len(m.sessions) != 0 {
		t.Fatalf("retry cleanup: %v", err)
	}
	m.shutdown()
	if got := len(restore().sessions); got != 0 {
		t.Fatalf("restored %d cancelled uploads", got)
	}
}

func TestBackupPurgeRevokesCheckpointBeforeFileRetry(t *testing.T) {
	dir := t.TempDir()
	store := &retryBackupStore{objects: objectstore.NewMemory()}
	restore := func() *UploadManager {
		m, _ := smallUploads(t, 4)
		m.SetBackups(backup.NewService(store, store.objects, 16, 2, 43))
		if err := m.Restore(dir); err != nil {
			t.Fatal(err)
		}
		return m
	}
	m := restore()
	_, info, err := m.start(t.Context(), "u", blobSHA([]byte("data")), 4, 43, "", uploadOptions{})
	if err != nil {
		t.Fatal(err)
	}
	if _, _, err := sendPart(t, m, "u", info, "da", 2); err != nil {
		t.Fatal(err)
	}
	m.removeFile = func(string) error { return os.ErrPermission }
	if err := m.purgeUser("u", true); !errors.Is(err, ErrUploadBusy) || m.TempBudget().TryAcquire(3) {
		t.Fatalf("failed cleanup released reservation or reported success: %v", err)
	}
	m.shutdown()
	restarted := restore()
	if _, err := restarted.Get("u", info.ID); !errors.Is(err, ErrUploadNotFound) {
		t.Fatalf("cancelled upload restored: %v", err)
	}
	if !restarted.TempBudget().TryAcquire(4) {
		t.Fatal("stale file kept its reservation after restart")
	}
}

func TestCheckpointResume(t *testing.T) {
	dir := t.TempDir()
	m, _ := smallUploads(t, 16)
	if err := m.Restore(dir); err != nil {
		t.Fatal(err)
	}
	i := startSmall(t, m, "a", "abcdef")
	_, _, err := m.Append(t.Context(), httptest.NewRecorder(), "a", i.ID, 0, io.NopCloser(strings.NewReader("abc")), 3, blobSHA([]byte("bad")))
	if !errors.Is(err, ErrChunkHash) {
		t.Fatal(err)
	}
	if _, _, err = sendPart(t, m, "a", i, "abc", 3); err != nil {
		t.Fatal(err)
	}
	m.shutdown()
	n, _ := smallUploads(t, 16)
	if err = n.Restore(dir); err != nil {
		t.Fatal(err)
	}
	j := startSmall(t, n, "a", "abcdef")
	if i.ID != j.ID || j.Offset != 3 {
		t.Fatal(j)
	}
	if _, ok, err := sendPart(t, n, "a", j, "def", 3); !ok || err != nil {
		t.Fatal(ok, err)
	}
}
