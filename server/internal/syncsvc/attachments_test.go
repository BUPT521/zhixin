package syncsvc

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"testing"
	"time"
)

type orphanBatchStore struct {
	Store
	items    []OrphanedAttachment
	failKey  string
	attempts map[string]int
}

func (s *orphanBatchStore) UnreferencedAttachmentsBefore(_ context.Context, _ time.Time, limit int) ([]OrphanedAttachment, error) {
	if len(s.items) <= limit {
		return append([]OrphanedAttachment(nil), s.items...), nil
	}
	return append([]OrphanedAttachment(nil), s.items[:limit]...), nil
}

func (s *orphanBatchStore) ReclaimUnreferencedAttachment(_ context.Context, userID, sha string, _ time.Time) error {
	key := userID + "\x00" + sha
	s.attempts[key]++
	if key == s.failKey {
		return errors.New("remove failed")
	}
	for i, it := range s.items {
		if it.UserID == userID && it.SHA256 == sha {
			s.items = append(s.items[:i], s.items[i+1:]...)
			return nil
		}
	}
	return nil
}

func TestReclaimExpiredOrphansDrainsMultipleBatchesAndSkipsFailed(t *testing.T) {
	const totalItems = 505
	items := make([]OrphanedAttachment, 0, totalItems)
	for i := range totalItems {
		items = append(items, OrphanedAttachment{UserID: "u1", SHA256: fmt.Sprintf("%064x", i+1)})
	}
	failKey := items[0].UserID + "\x00" + items[0].SHA256
	st := &orphanBatchStore{items: items, failKey: failKey, attempts: map[string]int{}}
	svc := NewService(st, 2, 42, 42).SetLogger(slog.New(slog.NewTextHandler(io.Discard, nil)))

	reclaimed, err := svc.ReclaimExpiredOrphans(context.Background())
	if err != nil {
		t.Fatalf("ReclaimExpiredOrphans: %v", err)
	}
	if reclaimed != totalItems-1 {
		t.Fatalf("expected %d items reclaimed across batches, got %d (remaining=%d)", totalItems-1, reclaimed, len(st.items))
	}
	if st.attempts[failKey] != 1 {
		t.Fatalf("expected persistently failing item to be attempted once per run, got %d", st.attempts[failKey])
	}
}
