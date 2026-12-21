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
