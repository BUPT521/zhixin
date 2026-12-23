package objectstore

import (
	"context"
	"errors"
	"fmt"
	"testing"
	"time"
)

// agingObjects 造 n 个写入时间是 at 的对象，键按序号排序。
func agingObjects(t *testing.T, store *Memory, prefix string, n int, at time.Time) {
	t.Helper()
	for i := 0; i < n; i++ {
		seedObjects(t, store, at, fmt.Sprintf("%s%03d", prefix, i))
	}
}

// liveChecker 返回给定键里仍登记的集合，模拟按批回查索引行。
func liveChecker(live map[string]bool) func(context.Context, []string) (map[string]bool, error) {
	return func(_ context.Context, keys []string) (map[string]bool, error) {
		found := make(map[string]bool)
		for _, key := range keys {
			if live[key] {
				found[key] = true
			}
		}
		return found, nil
	}
}

// TestQuarantineOrphansByPageSkipsWhenNothingStale 核对没有超过宽限期的对象时
// 一次批量回查都不发：没有候选就不必问库，也应返回零而不是错误。
func TestQuarantineOrphansByPageSkipsWhenNothingStale(t *testing.T) {
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	mem := NewMemory()
	agingObjects(t, mem, "attachments/u1/", 30, now.Add(-time.Minute))
	calls := 0
	moved, err := QuarantineOrphansByPage(t.Context(), mem, "attachments/",
		func(context.Context, []string) (map[string]bool, error) {
			calls++
			return nil, nil
		}, now.Add(-time.Hour), now, nil, 7)
	if err != nil || moved != 0 {
		t.Fatalf("没有过期对象时应返回零: moved=%d err=%v", moved, err)
	}
	if calls != 0 {
		t.Fatalf("没有过期对象时不应批量回查，调用了 %d 次", calls)
	}
}

// TestQuarantineOrphansByPageDefaultsPageSize 核对不传页大小时按 1000 分页。
func TestQuarantineOrphansByPageDefaultsPageSize(t *testing.T) {
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	mem := NewMemory()
	agingObjects(t, mem, "attachments/u1/", 5, now.Add(-time.Minute))
	store := &faultStore{Memory: mem}
	if _, err := QuarantineOrphansByPage(t.Context(), store, "attachments/", liveChecker(nil),
		now.Add(-time.Hour), now, discardLog(), 0); err != nil {
		t.Fatalf("对账: %v", err)
	}
	if store.listPageCalls != 1 || store.lastLimit != 1000 {
		t.Fatalf("默认页大小应为 1000，实际调用 %d 次、页大小 %d", store.listPageCalls, store.lastLimit)
	}
}

// TestQuarantineOrphansByPageReturnsPagingError 核对分页列举失败时在移动任何对象
// 之前返回错误。
func TestQuarantineOrphansByPageReturnsPagingError(t *testing.T) {
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	listErr := errors.New("list objects failed")
	mem := NewMemory()
	agingObjects(t, mem, "attachments/u1/", 25, now.Add(-3*time.Hour))
	store := &faultStore{Memory: mem, listPageErr: listErr}
	if _, err := QuarantineOrphansByPage(t.Context(), store, "attachments/", liveChecker(nil),
		now.Add(-time.Hour), now, discardLog(), 10); !errors.Is(err, listErr) {
		t.Fatalf("分页列举失败应原样返回: %v", err)
	}
	if _, err := mem.Stat(t.Context(), "attachments/u1/000"); err != nil {
		t.Fatalf("列举失败时不应移动对象: %v", err)
	}
}

// TestQuarantineOrphansByPageSkipsVanishedObject 核对分页版的竞态处理：盘点结果里
// 的对象已经被删掉时复制返回 ErrNotFound，跳过它继续处理其余孤儿。
func TestQuarantineOrphansByPageSkipsVanishedObject(t *testing.T) {
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	old := now.Add(-3 * time.Hour)
	live := map[string]bool{}
	mem := NewMemory()
	seedLive(t, mem, live, old, 50)
	vanished := "attachments/vanished"
	stale := "attachments/orphan-old"
	seedObjects(t, mem, old, stale)
	listed, err := mem.List(t.Context(), "attachments/")
	if err != nil {
		t.Fatalf("List: %v", err)
	}
	store := &faultStore{
		Memory:      mem,
		listedPages: [][]Object{append(listed, Object{Key: vanished, ModTime: old})},
		copyErr:     map[string]error{vanished: ErrNotFound},
	}
	moved, err := QuarantineOrphansByPage(t.Context(), store, "attachments/", liveChecker(live),
		now.Add(-time.Hour), now, discardLog(), 1000)
	if err != nil || moved != 1 {
		t.Fatalf("跳过失效对象之后应移动另一个: moved=%d err=%v", moved, err)
	}
	if _, err := mem.Stat(t.Context(), QuarantineKey("2026-12-21", stale)); err != nil {
		t.Fatalf("另一个孤儿应已移入隔离区: %v", err)
	}
}

// TestQuarantineOrphansByPageReportsRemoveError 核对删除失败时返回已有条数与错误，
// 隔离区的副本留下来给人核对。
func TestQuarantineOrphansByPageReportsRemoveError(t *testing.T) {
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	old := now.Add(-3 * time.Hour)
	live := map[string]bool{}
	mem := NewMemory()
	seedLive(t, mem, live, old, 30)
	stale := "attachments/orphan-old"
	seedObjects(t, mem, old, stale)
	removeErr := errors.New("delete rejected")
	store := &faultStore{Memory: mem, removeErr: map[string]error{stale: removeErr}}
	moved, err := QuarantineOrphansByPage(t.Context(), store, "attachments/", liveChecker(live),
		now.Add(-time.Hour), now, nil, 1000)
	if !errors.Is(err, removeErr) || moved != 0 {
		t.Fatalf("删除失败应返回原错误: moved=%d err=%v", moved, err)
	}
	if _, err := mem.Stat(t.Context(), QuarantineKey("2026-12-21", stale)); err != nil {
		t.Fatalf("删除失败时隔离副本应保留: %v", err)
	}
}

// TestQuarantineOrphansByPageReportsCopyError 核对复制失败的第三个分支：不是
// “对象已不存在”的存储故障直接上抛，本轮中止。
func TestQuarantineOrphansByPageReportsCopyError(t *testing.T) {
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	old := now.Add(-3 * time.Hour)
	live := map[string]bool{}
	mem := NewMemory()
	seedLive(t, mem, live, old, 30)
	stale := "attachments/orphan-old"
	seedObjects(t, mem, old, stale)
	copyErr := errors.New("quarantine write rejected")
	store := &faultStore{Memory: mem, copyErr: map[string]error{stale: copyErr}}
	if _, err := QuarantineOrphansByPage(t.Context(), store, "attachments/", liveChecker(live),
		now.Add(-time.Hour), now, discardLog(), 1000); !errors.Is(err, copyErr) {
		t.Fatalf("复制失败应原样返回: %v", err)
	}
	if _, err := mem.Stat(t.Context(), stale); err != nil {
		t.Fatalf("复制失败时原对象应保留: %v", err)
	}
}

func TestQuarantineRechecksLiveIndexAndObjectVersion(t *testing.T) {
	for _, mode := range []string{"registered", "replaced", "check failed"} {
		t.Run(mode, func(t *testing.T) {
			ctx := t.Context()
			now := time.Now().UTC()
			old := now.Add(-2 * time.Hour)
			const key = "attachments/orphan"
			mem := NewMemory()
			live := map[string]bool{}
			seedLive(t, mem, live, old, 30)
			seedObjects(t, mem, old, key)
			failure := errors.New("live check failed")
			calls := 0
			check := func(ctx context.Context, keys []string) (map[string]bool, error) {
				calls++
				if calls == 2 {
					switch mode {
					case "registered":
						live[key] = true
					case "replaced":
						seedObjects(t, mem, now, key)
					case "check failed":
						return nil, failure
					}
				}
				return liveChecker(live)(ctx, keys)
			}
			moved, err := QuarantineOrphansByPage(ctx, mem, "attachments/", check, now.Add(-time.Hour), now, nil, 100)
			if moved != 0 || calls != 2 || errors.Is(err, failure) != (mode == "check failed") {
				t.Fatalf("moved=%d checks=%d err=%v", moved, calls, err)
			}
			if _, err := mem.Stat(ctx, key); err != nil {
				t.Fatal(err)
			}
			if _, err := mem.Stat(ctx, QuarantineKey(now.Format("2006-01-02"), key)); !errors.Is(err, ErrNotFound) {
				t.Fatal("unexpected copy")
			}
		})
	}
}
