package syncsvc

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
)

// TestReferencedHashesFromRowsCoversDeclaredColumns 守住 docs/01 第 1 章列出的
// 四列附件引用：material.source_file_hash、material_page.image_hash、
// question.image_hashes_json 与 message.image_hashes_json。题干图片曾经漏扫，
// 会被未引用附件回收当成孤儿删掉；这里把四列都作为正例，墓碑与声明之外的
// 表作为反例。
func TestReferencedHashesFromRowsCoversDeclaredColumns(t *testing.T) {
	now := time.Date(2026, 12, 16, 0, 0, 0, 0, time.UTC)
	shaSource := strings.Repeat("1", 64)
	shaPage := strings.Repeat("2", 64)
	shaQuestion := strings.Repeat("3", 64)
	shaMessage := strings.Repeat("4", 64)
	shaTombstone := strings.Repeat("5", 64)

	row := func(table api.SyncTable, payload string) Row {
		return Row{
			TableName: table,
			UpdatedAt: now,
			Payload:   []byte(payload),
		}
	}
	tombstone := row(api.Question, `{"image_hashes_json":"[\"`+shaTombstone+`\"]"}`)
	deleted := now
	tombstone.DeletedAt = &deleted

	rows := map[RowKey]Row{
		{"material", "m1"}: row(api.Material, `{"source_file_hash":"`+shaSource+`"}`),
		{"material_page", "p1"}: row(api.MaterialPage,
			`{"image_hash":"`+shaPage+`"}`),
		{"question", "q1"}: row(api.Question,
			`{"image_hashes_json":"[\"`+shaQuestion+`\"]"}`),
		{"message", "g1"}: row(api.Message,
			`{"image_hashes_json":"[\"`+shaMessage+`\"]"}`),
		{"question", "q2"}: tombstone,
		// attempt 在 1.0.0 结构里没有附件列；即使载荷里出现哈希形状文本，
		// 也不应计入引用。
		{"attempt", "a1"}: row(api.Attempt,
			`{"image_hashes_json":"[\"`+strings.Repeat("6", 64)+`\"]"}`),
	}

	refs := ReferencedHashesFromRows(rows)
	for _, sha := range []string{shaSource, shaPage, shaQuestion, shaMessage} {
		if !refs[sha] {
			t.Errorf("四列引用中的 %s 应计入引用", sha[:8])
		}
	}
	if refs[shaTombstone] {
		t.Error("墓碑行的旧载荷不应计入引用")
	}
	if refs[strings.Repeat("6", 64)] {
		t.Error("attempt 不在四列附件引用之内，不应计入引用")
	}
}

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
	svc := NewService(st, 2, 42).SetLogger(slog.New(slog.NewTextHandler(io.Discard, nil)))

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
