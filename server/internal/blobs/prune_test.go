package blobs

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

// pruneStore 是 PruneMissingRows 的测试替身：在内存附件存储之上覆盖行列举与
// Stat，模拟“索引行在、对象没有字节”、对象存储暂时不可用两种情形。
type pruneStore struct {
	*ObjectStore
	rows    []AttachmentRow
	missing map[string]bool
	statErr error
	dropErr error
	dropped []AttachmentRow
}

func (p *pruneStore) StaleAttachmentRows(context.Context, time.Time, int) ([]AttachmentRow, error) {
	return p.rows, nil
}

func (p *pruneStore) DropAttachmentRow(_ context.Context, userID, sha string) error {
	if p.dropErr != nil {
		return p.dropErr
	}
	p.dropped = append(p.dropped, AttachmentRow{UserID: userID, SHA256: sha})
	return nil
}

func (p *pruneStore) Stat(_ context.Context, userID, sha string) (int64, error) {
	if p.statErr != nil {
		return 0, p.statErr
	}
	if p.missing[rowKey(userID, sha)] {
		return 0, ErrNotFound
	}
	return 8, nil
}

func rowKey(userID, sha string) string { return userID + "|" + sha }

// sampleRows 造 n 行；missing 里列出的下标在对象存储里查不到。
func sampleRows(n int, missing ...int) ([]AttachmentRow, map[string]bool) {
	rows := make([]AttachmentRow, 0, n)
	absent := map[string]bool{}
	for i := 0; i < n; i++ {
		rows = append(rows, AttachmentRow{
			UserID: "u1",
			SHA256: fmt.Sprintf("%064x", i),
		})
	}
	for _, i := range missing {
		absent[rowKey(rows[i].UserID, rows[i].SHA256)] = true
	}
	return rows, absent
}

func pruneLogger() *slog.Logger {
	return slog.New(slog.NewTextHandler(io.Discard, nil))
}

// TestPruneMissingRowsDropsOnlyMissingOnes 守住主路径：样本够大、缺失在比例
// 之内时，只删对象确实不存在的那几行，其余行不动。
func TestPruneMissingRowsDropsOnlyMissingOnes(t *testing.T) {
	rows, absent := sampleRows(60, 3, 51)
	store := &pruneStore{ObjectStore: NewStore(objectstore.NewMemory()), rows: rows, missing: absent}
	svc := NewService(store, 1<<20)

	dropped, err := svc.PruneMissingRows(context.Background(), pruneLogger())
	if err != nil {
		t.Fatalf("prune: %v", err)
	}
	if dropped != 2 || len(store.dropped) != 2 {
		t.Fatalf("应删除 2 行，得到 %d / %+v", dropped, store.dropped)
	}
	if store.dropped[0].SHA256 != rows[3].SHA256 || store.dropped[1].SHA256 != rows[51].SHA256 {
		t.Fatalf("删错行：%+v", store.dropped)
	}
}

// TestPruneMissingRowsSkipsWhenTooManyMissing 守住防误删：缺失比例超过 5% 时
// 一行都不删，说明对象存储多半指错了桶或者库连错了。
func TestPruneMissingRowsSkipsWhenTooManyMissing(t *testing.T) {
	rows, absent := sampleRows(60, 1, 2, 3, 4, 5, 6, 7)
	store := &pruneStore{ObjectStore: NewStore(objectstore.NewMemory()), rows: rows, missing: absent}
	svc := NewService(store, 1<<20)

	dropped, err := svc.PruneMissingRows(context.Background(), pruneLogger())
	if err != nil {
		t.Fatalf("prune: %v", err)
	}
	if dropped != 0 || len(store.dropped) != 0 {
		t.Fatalf("缺失比例超过 5%% 时不应删行，得到 %d / %+v", dropped, store.dropped)
	}
}

// TestPruneMissingRowsSkipsSmallSamples 守住小样本：行数少于 20 时按比例判断会
// 失真，只记日志不删。
func TestPruneMissingRowsSkipsSmallSamples(t *testing.T) {
	rows, absent := sampleRows(10, 0)
	store := &pruneStore{ObjectStore: NewStore(objectstore.NewMemory()), rows: rows, missing: absent}
	svc := NewService(store, 1<<20)

	dropped, err := svc.PruneMissingRows(context.Background(), pruneLogger())
	if err != nil {
		t.Fatalf("prune: %v", err)
	}
	if dropped != 0 || len(store.dropped) != 0 {
		t.Fatalf("样本太小不应删行，得到 %d / %+v", dropped, store.dropped)
	}
}

// TestPruneMissingRowsKeepsRowsOnStoreError 守住暂时性错误：对象存储回的不是
// “确定没有”时一行都不动，下一轮再试。
func TestPruneMissingRowsKeepsRowsOnStoreError(t *testing.T) {
	rows, absent := sampleRows(60, 0)
	store := &pruneStore{
		ObjectStore: NewStore(objectstore.NewMemory()), rows: rows, missing: absent,
		statErr: errors.New("object storage timeout"),
	}
	svc := NewService(store, 1<<20)

	dropped, err := svc.PruneMissingRows(context.Background(), pruneLogger())
	if err == nil || dropped != 0 || len(store.dropped) != 0 {
		t.Fatalf("对象存储出错时不应删行：dropped=%d err=%v rows=%+v", dropped, err, store.dropped)
	}
}

// TestPruneMissingRowsNeedsInstallMarker 守住错库保护：库里没有建库标记时不删行。
func TestPruneMissingRowsNeedsInstallMarker(t *testing.T) {
	rows, absent := sampleRows(60, 0)
	store := &pruneStore{ObjectStore: NewStore(objectstore.NewMemory()), rows: rows, missing: absent}
	svc := NewService(store, 1<<20).SetInstallMarkerChecker(func(context.Context) (bool, error) {
		return false, nil
	})

	dropped, err := svc.PruneMissingRows(context.Background(), pruneLogger())
	if err != nil || dropped != 0 || len(store.dropped) != 0 {
		t.Fatalf("没有建库标记时不应删行：dropped=%d err=%v rows=%+v", dropped, err, store.dropped)
	}
}

// TestPruneMissingRowsContinuesOnDropFailure 守住单行删除失败：其余行照常删，
// 失败的那一行下一轮还会被取到并重试。
func TestPruneMissingRowsContinuesOnDropFailure(t *testing.T) {
	rows, absent := sampleRows(60, 1, 2)
	store := &pruneStore{
		ObjectStore: NewStore(objectstore.NewMemory()), rows: rows, missing: absent,
		dropErr: errors.New("delete failed"),
	}
	svc := NewService(store, 1<<20)

	dropped, err := svc.PruneMissingRows(context.Background(), pruneLogger())
	if err != nil {
		t.Fatalf("prune: %v", err)
	}
	if dropped != 0 {
		t.Fatalf("删除失败时不应计入已删条数，得到 %d", dropped)
	}
}
