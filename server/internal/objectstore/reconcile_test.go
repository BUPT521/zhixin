package objectstore

import (
	"context"
	"errors"
	"log/slog"
	"strings"
	"testing"
	"time"
)

type purgeTestStore struct {
	*Memory
	listCalls     int
	listPageCalls int
	failKey       string
}

func (s *purgeTestStore) List(ctx context.Context, prefix string) ([]Object, error) {
	s.listCalls++
	return s.Memory.List(ctx, prefix)
}

func (s *purgeTestStore) ListPage(ctx context.Context, prefix, after string, limit int) ([]Object, error) {
	s.listPageCalls++
	return s.Memory.ListPage(ctx, prefix, after, limit)
}

func (s *purgeTestStore) Remove(ctx context.Context, key string) error {
	if key == s.failKey {
		return errors.New("transient remove failure")
	}
	return s.Memory.Remove(ctx, key)
}

func TestPurgeQuarantinePaginatesAndContinuesOnRemoveError(t *testing.T) {
	ctx := context.Background()
	day0 := time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)
	now := day0.Add(9 * 24 * time.Hour)
	mem := NewMemory()
	k1 := QuarantineKey("2026-12-01", BackupKey("u1", strings.Repeat("1", 32)))
	k2 := QuarantineKey("2026-12-01", BackupKey("u1", strings.Repeat("2", 32)))
	k3 := QuarantineKey("2026-12-08", BackupKey("u1", strings.Repeat("3", 32)))
	for _, k := range []string{k1, k2, k3} {
		if err := mem.PutAt(ctx, k, strings.NewReader("x"), Info{Size: 1}, day0); err != nil {
			t.Fatalf("seed %s: %v", k, err)
		}
	}
	st := &purgeTestStore{Memory: mem, failKey: k1}
	log := slog.New(slog.NewTextHandler(discardWriter{}, nil))
	purged, err := PurgeQuarantine(ctx, st, []string{BackupObjectPrefix}, now, log)
	if err == nil {
		t.Fatal("expected error when one quarantined object fails to remove")
	}
	if purged != 1 {
		t.Fatalf("expected 1 subsequent expired object to be purged despite earlier error, got %d", purged)
	}
	if st.listCalls != 0 || st.listPageCalls == 0 {
		t.Fatalf("expected paged listing only, got listCalls=%d listPageCalls=%d", st.listCalls, st.listPageCalls)
	}
	if _, statErr := mem.Stat(ctx, k1); statErr != nil {
		t.Fatalf("failing object should remain: %v", statErr)
	}
	if _, statErr := mem.Stat(ctx, k2); !errors.Is(statErr, ErrNotFound) {
		t.Fatalf("subsequent expired object should be removed, got %v", statErr)
	}
	if _, statErr := mem.Stat(ctx, k3); statErr != nil {
		t.Fatalf("unexpired object should remain: %v", statErr)
	}
}

type discardWriter struct{}

func (discardWriter) Write(p []byte) (int, error) { return len(p), nil }

func TestParseBackupAndAttachmentKeys(t *testing.T) {
	u, id, ok := ParseBackupKey(BackupKey("u-1", "b123"))
	if !ok || u != "u-1" || id != "b123" {
		t.Fatalf("ParseBackupKey failed: ok=%v u=%q id=%q", ok, u, id)
	}
	for _, bad := range []string{"backups/", "backups/u1/", "backups/u1/nozip", "backups/u1/.zip", "backups/u1/a/b.zip", "other/u1/b1.zip"} {
		if _, _, ok := ParseBackupKey(bad); ok {
			t.Fatalf("ParseBackupKey(%q) should fail", bad)
		}
	}
	u, sha, ok := ParseAttachmentKey(AttachmentKey("u-2", "abcdef"))
	if !ok || u != "u-2" || sha != "abcdef" {
		t.Fatalf("ParseAttachmentKey failed: ok=%v u=%q sha=%q", ok, u, sha)
	}
	for _, bad := range []string{"attachments/", "attachments/u1/", "attachments//sha", "attachments/u1/a/b", "backups/u1/sha"} {
		if _, _, ok := ParseAttachmentKey(bad); ok {
			t.Fatalf("ParseAttachmentKey(%q) should fail", bad)
		}
	}
}

func TestQuarantineOrphansByPageSkipsFreshAndAbortsOnError(t *testing.T) {
	ctx := context.Background()
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	mem := NewMemory()
	fresh := BackupKey("u1", "fresh")
	stale := BackupKey("u1", "stale")
	if err := mem.PutAt(ctx, fresh, strings.NewReader("n"), Info{Size: 1}, now.Add(-10*time.Minute)); err != nil {
		t.Fatal(err)
	}
	if err := mem.PutAt(ctx, stale, strings.NewReader("o"), Info{Size: 1}, now.Add(-2*ReconcileGrace)); err != nil {
		t.Fatal(err)
	}
	log := slog.New(slog.NewTextHandler(discardWriter{}, nil))
	var checked []string
	_, err := QuarantineOrphansByPage(ctx, mem, BackupObjectPrefix, func(_ context.Context, keys []string) (map[string]bool, error) {
		checked = append(checked, keys...)
		return nil, errors.New("db down")
	}, now.Add(-ReconcileGrace), now, log, 10)
	if err == nil {
		t.Fatal("expected error when batch live check fails")
	}
	if len(checked) != 1 || checked[0] != stale {
		t.Fatalf("expected only stale key to be queried, got %v", checked)
	}
	if _, statErr := mem.Stat(ctx, stale); statErr != nil {
		t.Fatalf("stale object must not be moved on query error: %v", statErr)
	}
}

func TestReconcileIgnoresDirectUploadStaging(t *testing.T) {
	ctx := t.Context()
	mem := NewMemory()
	keys := []string{UploadStagingPrefix + "u/session.part", AttachmentKey("u", strings.Repeat("a", 64))}
	for _, key := range keys {
		if err := mem.Put(ctx, key, strings.NewReader("a"), Info{Size: 1}); err != nil {
			t.Fatal(err)
		}
	}
	checked := 0
	now := time.Now().Add(90 * time.Minute)
	_, err := QuarantineOrphansByPage(ctx, mem, AttachmentObjectPrefix, func(_ context.Context, keys []string) (map[string]bool, error) {
		checked += len(keys)
		for _, key := range keys {
			if strings.HasPrefix(key, UploadStagingPrefix) {
				t.Fatal("staged data reached attachment lookup")
			}
		}
		return map[string]bool{keys[0]: true}, nil
	}, now.Add(-ReconcileGrace), now, nil, 1)
	if err != nil || checked != 1 {
		t.Fatalf("checked=%d, error=%v", checked, err)
	}
}
