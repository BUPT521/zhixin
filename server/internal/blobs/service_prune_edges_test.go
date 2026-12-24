package blobs

import (
	"context"
	"errors"
	"testing"
	"time"
)

// staleErrStore 让领取待核对索引行这一步失败，核对维护任务的错误分支。
type staleErrStore struct {
	Store
	err error
}

func (s staleErrStore) StaleAttachmentRows(context.Context, time.Time, int) ([]AttachmentRow, error) {
	return nil, s.err
}

func (s staleErrStore) DropAttachmentRow(context.Context, AttachmentRow) (bool, error) {
	return false, nil
}

// keptRowStore 让删除索引行返回“没有删掉”，模拟并发重传或其他实例已经接手核对。
type keptRowStore struct {
	*pruneStore
}

func (s keptRowStore) DropAttachmentRow(context.Context, AttachmentRow) (bool, error) {
	return false, nil
}

type cancelPruneStore struct {
	*pruneStore
	cancel       context.CancelFunc
	cancelOnStat bool
	stats, calls int
}

func (s *cancelPruneStore) Stat(ctx context.Context, userID, sha string) (int64, error) {
	s.stats++
	if s.cancelOnStat {
		s.cancel()
	}
	return s.pruneStore.Stat(ctx, userID, sha)
}

func TestPruneMissingRowsStopsDuringProbe(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	rows, absent := sampleRows(60, 0)
	store := &cancelPruneStore{
		pruneStore: &pruneStore{rows: rows, missing: absent},
		cancel:     cancel, cancelOnStat: true,
	}
	dropped, err := NewService(store, 1<<20).PruneMissingRows(ctx, pruneLogger())
	if !errors.Is(err, context.Canceled) || dropped != 0 || store.stats != 1 || store.calls != 0 {
		t.Fatalf("首行核对期间取消后仍继续清理，stats=%d calls=%d dropped=%d err=%v", store.stats, store.calls, dropped, err)
	}
}

func (s *cancelPruneStore) DropAttachmentRow(ctx context.Context, row AttachmentRow) (bool, error) {
	s.calls++
	if s.calls == 2 {
		s.cancel()
		return false, ctx.Err()
	}
	return s.pruneStore.DropAttachmentRow(ctx, row)
}

func TestPruneMissingRowsStopsOnCancellation(t *testing.T) {
	for _, missing := range [][]int{{1, 2}, {1, 2, 3}} {
		ctx, cancel := context.WithCancel(t.Context())
		rows, absent := sampleRows(60, missing...)
		store := &cancelPruneStore{pruneStore: &pruneStore{rows: rows, missing: absent}, cancel: cancel}
		dropped, err := NewService(store, 1<<20).PruneMissingRows(ctx, pruneLogger())
		cancel()
		if !errors.Is(err, context.Canceled) || dropped != 1 || store.calls != 2 {
			t.Fatalf("缺失 %d 行，第二行取消后应保留首行计数并停止，dropped=%d calls=%d err=%v", len(missing), dropped, store.calls, err)
		}
	}
}

// TestPruneMissingRowsSkippedByStoreAndOptions 核对需要跳过的几种情况：存储不提供
// 行清理能力、没有待核对的行、建库标记检查失败、领取行失败、没有注入时钟，都返回
// 零且不删任何行。
func TestPruneMissingRowsSkippedByStoreAndOptions(t *testing.T) {
	ctx := t.Context()

	t.Run("store_without_row_pruner", func(t *testing.T) {
		dropped, err := NewService(&faultyBlobStore{}, 1<<20).PruneMissingRows(ctx, nil)
		if err != nil || dropped != 0 {
			t.Fatalf("存储不提供行清理能力时应返回零: dropped=%d err=%v", dropped, err)
		}
	})

	t.Run("no_rows", func(t *testing.T) {
		store := &pruneStore{rows: nil}
		dropped, err := NewService(store, 1<<20).PruneMissingRows(ctx, nil)
		if err != nil || dropped != 0 || len(store.dropped) != 0 {
			t.Fatalf("没有待核对的行时应返回零: dropped=%d err=%v", dropped, err)
		}
	})

	t.Run("marker_error", func(t *testing.T) {
		markerErr := errors.New("install marker table unavailable")
		rows, absent := sampleRows(60, 0)
		store := &pruneStore{rows: rows, missing: absent}
		svc := NewService(store, 1<<20).SetInstallMarkerChecker(func(context.Context) (bool, error) {
			return false, markerErr
		})
		if _, err := svc.PruneMissingRows(ctx, pruneLogger()); !errors.Is(err, markerErr) {
			t.Fatalf("建库标记检查失败应原样返回: %v", err)
		}
		if len(store.dropped) != 0 {
			t.Fatalf("检查失败时不应删行: %+v", store.dropped)
		}
	})

	t.Run("stale_rows_error", func(t *testing.T) {
		rowsErr := errors.New("attachment index unavailable")
		if _, err := NewService(staleErrStore{err: rowsErr}, 1<<20).PruneMissingRows(ctx, pruneLogger()); !errors.Is(err, rowsErr) {
			t.Fatalf("领取行失败应原样返回: %v", err)
		}
	})

	t.Run("nil_clock", func(t *testing.T) {
		store := &pruneStore{}
		svc := NewService(store, 1<<20)
		svc.now = nil
		if dropped, err := svc.PruneMissingRows(ctx, nil); err != nil || dropped != 0 {
			t.Fatalf("没有注入时钟时应回落到当前时间: dropped=%d err=%v", dropped, err)
		}
	})
}

// TestPruneMissingRowsKeepsRowsWhenDropIsRejected 核对条件删除没有删掉行时不计入
// 已删条数：并发重传或其他实例已经推进过核对时间，本轮以对方为准。
func TestPruneMissingRowsKeepsRowsWhenDropIsRejected(t *testing.T) {
	rows, absent := sampleRows(60, 3, 51)
	store := keptRowStore{pruneStore: &pruneStore{rows: rows, missing: absent}}
	dropped, err := NewService(store, 1<<20).PruneMissingRows(t.Context(), pruneLogger())
	if err != nil || dropped != 0 {
		t.Fatalf("条件删除没有删掉行时不应计数: dropped=%d err=%v", dropped, err)
	}
}

// TestPruneMissingRowsReturnsZeroWhenBytesExist 核对索引行对应的字节都在时返回
// 零，不做任何条件删除。
func TestPruneMissingRowsReturnsZeroWhenBytesExist(t *testing.T) {
	rows, _ := sampleRows(60)
	store := &pruneStore{rows: rows}
	dropped, err := NewService(store, 1<<20).PruneMissingRows(t.Context(), pruneLogger())
	if err != nil || dropped != 0 || len(store.dropped) != 0 {
		t.Fatalf("字节都在时不应删行: dropped=%d err=%v rows=%+v", dropped, err, store.dropped)
	}
}
