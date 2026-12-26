package blobs

import (
	"context"
	"errors"
	"io"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/backup"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

type retryBackupStore struct {
	backup.Store
	objects *objectstore.Memory
	saved   []backup.Meta
	calls   int
}

func (s *retryBackupStore) List(context.Context, string) ([]backup.Meta, error) {
	return s.saved, nil
}

func (s *retryBackupStore) Put(ctx context.Context, user string, meta backup.Meta, data io.Reader, _ int) error {
	s.calls++
	if err := s.objects.Put(ctx, objectstore.BackupKey(user, meta.ID), data, objectstore.Info{Size: meta.Size}); err != nil {
		return err
	}
	s.saved = append(s.saved, meta)
	if s.calls == 1 {
		return context.DeadlineExceeded
	}
	return nil
}

func TestBackupRetryAfterRestart(t *testing.T) {
	for _, tc := range []struct {
		name                               string
		removeObject, rollback, retryStart bool
		wantCalls                          int
	}{
		{name: "lost receipt", wantCalls: 1},
		{name: "resume by start", retryStart: true, wantCalls: 1},
		{name: "metadata rollback", removeObject: true, rollback: true, wantCalls: 2},
		{name: "missing object", removeObject: true, wantCalls: 2},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			ctx := t.Context()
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
			_, info, err := m.start(ctx, "u", blobSHA([]byte("data")), 4, 43, "phone", uploadOptions{})
			if err != nil {
				t.Fatal(err)
			}
			if _, done, err := sendPart(t, m, "u", info, "data", 4); done || !errors.Is(err, context.DeadlineExceeded) {
				t.Fatalf("initial commit: %v %v", done, err)
			}
			if tc.removeObject {
				if err := store.objects.Remove(ctx, objectstore.BackupKey("u", store.saved[0].ID)); err != nil {
					t.Fatal(err)
				}
			}
			if tc.rollback {
				store.saved = nil
			}
			m.shutdown()
			m = restore()
			resumed, err := m.Get("u", info.ID)
			if err != nil || resumed.Offset != 4 || m.TempBudget().TryAcquire(1) {
				t.Fatalf("restored session: %+v %v", resumed, err)
			}
			if tc.retryStart {
				if exists, _, err := m.start(ctx, "u", info.SHA256, 4, 43, "phone", uploadOptions{}); err != nil || !exists {
					t.Fatalf("lost receipt: %v %v", exists, err)
				}
			} else if _, done, err := sendPart(t, m, "u", resumed, "", 0); err != nil || !done {
				t.Fatalf("empty confirmation: %v %v", done, err)
			}
			if store.calls != tc.wantCalls || !m.TempBudget().TryAcquire(4) || len(m.sessions) != 0 {
				t.Fatalf("commit calls=%d sessions=%d", store.calls, len(m.sessions))
			}
			if exists, _, err := m.start(ctx, "u", info.SHA256, 4, 43, "phone", uploadOptions{}); err != nil || !exists {
				t.Fatalf("deduplication: %v %v", exists, err)
			}
		})
	}
}
