package objectstore

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"log/slog"
	"strings"
	"testing"
	"time"
)

// seedObjects 往内存存储里写入一批对象，统一给同一个写入时间。
func seedObjects(t *testing.T, store *Memory, at time.Time, keys ...string) {
	t.Helper()
	for _, key := range keys {
		if err := store.PutAt(t.Context(), key, strings.NewReader("old"), Info{Size: 3}, at); err != nil {
			t.Fatalf("写对象 %q: %v", key, err)
		}
	}
}

// seedLive 写入 n 个仍登记的对象并记进 live：比例为 5% 时，几个孤儿要配够基数
// 才落在上限之内。
func seedLive(t *testing.T, store *Memory, live map[string]bool, at time.Time, n int) {
	t.Helper()
	for i := 0; i < n; i++ {
		key := fmt.Sprintf("attachments/live-%03d", i)
		live[key] = true
		seedObjects(t, store, at, key)
	}
}

func discardLog() *slog.Logger { return slog.New(slog.NewTextHandler(discardWriter{}, nil)) }

// TestQuarantineOrphansMovesStaleUnlistedObjects 核对非分页版对账的取舍：不在 live
// 里、写入时间早于 cutoff 的对象移入 quarantine/<日期>/<原键>；仍登记的对象、
// 宽限期内的对象与没有写入时间的对象都不动。
func TestQuarantineOrphansMovesStaleUnlistedObjects(t *testing.T) {
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	old := now.Add(-3 * time.Hour)
	live := map[string]bool{}
	mem := NewMemory()
	seedLive(t, mem, live, old, 30)
	stale := "attachments/orphan-old"
	fresh := "attachments/orphan-new"
	if err := mem.PutAt(t.Context(), stale, strings.NewReader("old"), Info{Size: 3}, old); err != nil {
		t.Fatalf("写孤儿对象: %v", err)
	}
	if err := mem.PutAt(t.Context(), fresh, strings.NewReader("new"), Info{Size: 3}, now.Add(-time.Minute)); err != nil {
		t.Fatalf("写宽限期内对象: %v", err)
	}
	listed, err := mem.List(t.Context(), "attachments/")
	if err != nil {
		t.Fatalf("List: %v", err)
	}
	noTime := "attachments/no-mod-time"
	if err := mem.PutAt(t.Context(), noTime, strings.NewReader("old"), Info{Size: 3}, old); err != nil {
		t.Fatalf("写没有写入时间的对象: %v", err)
	}
	store := &faultStore{Memory: mem, listed: append(listed, Object{Key: noTime})}

	moved, err := QuarantineOrphans(t.Context(), store, "attachments/", live, now.Add(-time.Hour), now, discardLog())
	if err != nil || moved != 1 {
		t.Fatalf("应只移动一个孤儿对象: moved=%d err=%v", moved, err)
	}
	if _, err := mem.Stat(t.Context(), stale); !errors.Is(err, ErrNotFound) {
		t.Fatalf("孤儿对象应从原前缀移走: %v", err)
	}
	quarantined := QuarantineKey("2026-12-21", stale)
	rc, info, err := mem.Open(t.Context(), quarantined)
	if err != nil || info.Size != 3 {
		t.Fatalf("隔离对象 %q = %+v, %v", quarantined, info, err)
	}
	_ = rc.Close()
	for _, key := range []string{fresh, noTime} {
		if _, err := mem.Stat(t.Context(), key); err != nil {
			t.Fatalf("对象 %q 不应被移动: %v", key, err)
		}
	}
}

// TestQuarantineOrphansCapsCountAndPercent 核对两道上限：单次孤儿数超过 100 个、
// 或者超过列出对象的 5% 时，一个对象都不移动，只写日志等人工确认。
func TestQuarantineOrphansCapsCountAndPercent(t *testing.T) {
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	cutoff := now.Add(-time.Hour)
	old := now.Add(-3 * time.Hour)

	t.Run("count_cap", func(t *testing.T) {
		var buf bytes.Buffer
		log := slog.New(slog.NewJSONHandler(&buf, nil))
		mem := NewMemory()
		live := map[string]bool{}
		seedLive(t, mem, live, old, 2000)
		const orphans = ReconcileMaxObjects + 1
		for i := 0; i < orphans; i++ {
			seedObjects(t, mem, old, fmt.Sprintf("attachments/orphan-%03d", i))
		}
		moved, err := QuarantineOrphans(t.Context(), mem, "attachments/", live, cutoff, now, log)
		if err != nil || moved != 0 {
			t.Fatalf("超过数量上限时不应移动: moved=%d err=%v", moved, err)
		}
		if !strings.Contains(buf.String(), "exceeded cap") || !strings.Contains(buf.String(), fmt.Sprintf(`"orphans":%d`, orphans)) {
			t.Fatalf("日志应记下超限与孤儿数: %s", buf.String())
		}
	})

	t.Run("percent_cap", func(t *testing.T) {
		var buf bytes.Buffer
		log := slog.New(slog.NewJSONHandler(&buf, nil))
		mem := NewMemory()
		live := map[string]bool{}
		seedLive(t, mem, live, old, 9)
		orphan := "attachments/orphan-only"
		seedObjects(t, mem, old, orphan)
		moved, err := QuarantineOrphans(t.Context(), mem, "attachments/", live, cutoff, now, log)
		if err != nil || moved != 0 {
			t.Fatalf("超过比例上限时不应移动: moved=%d err=%v", moved, err)
		}
		if !strings.Contains(buf.String(), `"listed":10`) {
			t.Fatalf("日志应记下列出对象数: %s", buf.String())
		}
		if _, err := mem.Stat(t.Context(), orphan); err != nil {
			t.Fatalf("超限时对象应留在原处: %v", err)
		}
	})
}

// TestQuarantineOrphansSkipsVanishedObject 核对列目录之后对象被别处删掉的竞态：
// 复制返回 ErrNotFound 时跳过这个键，其余孤儿照常移入隔离区。
func TestQuarantineOrphansSkipsVanishedObject(t *testing.T) {
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	old := now.Add(-3 * time.Hour)
	live := map[string]bool{}
	mem := NewMemory()
	seedLive(t, mem, live, old, 50)
	stale := "attachments/orphan-old"
	seedObjects(t, mem, old, stale)
	listed, err := mem.List(t.Context(), "attachments/")
	if err != nil {
		t.Fatalf("List: %v", err)
	}
	vanished := "attachments/vanished"
	store := &faultStore{
		Memory:  mem,
		listed:  append(listed, Object{Key: vanished, ModTime: old}),
		copyErr: map[string]error{vanished: ErrNotFound},
	}

	moved, err := QuarantineOrphans(t.Context(), store, "attachments/", live, now.Add(-time.Hour), now, discardLog())
	if err != nil || moved != 1 {
		t.Fatalf("跳过失效对象之后应移动另一个: moved=%d err=%v", moved, err)
	}
	if _, err := mem.Stat(t.Context(), QuarantineKey("2026-12-21", stale)); err != nil {
		t.Fatalf("另一个孤儿应已移入隔离区: %v", err)
	}
}

// TestQuarantineOrphansReturnsStoreErrors 核对存储故障原样上抛：列目录失败时不动
// 任何对象，复制或删除失败时返回已经处理的条数与错误，由调用方决定是否重试。
func TestQuarantineOrphansReturnsStoreErrors(t *testing.T) {
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	cutoff := now.Add(-time.Hour)
	old := now.Add(-3 * time.Hour)
	stale := "attachments/orphan-old"

	t.Run("list_error", func(t *testing.T) {
		listErr := errors.New("bucket unreachable")
		store := &faultStore{Memory: NewMemory(), listErr: listErr}
		if _, err := QuarantineOrphans(t.Context(), store, "attachments/", nil, cutoff, now, discardLog()); !errors.Is(err, listErr) {
			t.Fatalf("列目录失败应原样返回: %v", err)
		}
	})

	t.Run("copy_error", func(t *testing.T) {
		copyErr := errors.New("write rejected")
		live := map[string]bool{}
		mem := NewMemory()
		seedLive(t, mem, live, old, 30)
		seedObjects(t, mem, old, stale)
		store := &faultStore{Memory: mem, copyErr: map[string]error{stale: copyErr}}
		moved, err := QuarantineOrphans(t.Context(), store, "attachments/", live, cutoff, now, discardLog())
		if !errors.Is(err, copyErr) || moved != 0 {
			t.Fatalf("复制失败应返回原错误且不计数: moved=%d err=%v", moved, err)
		}
		if _, err := mem.Stat(t.Context(), stale); err != nil {
			t.Fatalf("复制失败时原对象应保留: %v", err)
		}
	})

	t.Run("remove_error", func(t *testing.T) {
		removeErr := errors.New("delete rejected")
		live := map[string]bool{}
		mem := NewMemory()
		seedLive(t, mem, live, old, 30)
		seedObjects(t, mem, old, stale)
		store := &faultStore{Memory: mem, removeErr: map[string]error{stale: removeErr}}
		if _, err := QuarantineOrphans(t.Context(), store, "attachments/", live, cutoff, now, discardLog()); !errors.Is(err, removeErr) {
			t.Fatalf("删除失败应原样返回: %v", err)
		}
	})
}

// TestQuarantineOrphansAcceptsNilLogger 核对没有日志出口时回落到默认出口，并且
// 前缀下没有对象时直接返回零、不写日志。
func TestQuarantineOrphansAcceptsNilLogger(t *testing.T) {
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	store := NewMemory()
	if err := store.PutAt(t.Context(), "backups/u1/b1.zip", strings.NewReader("zip"), Info{Size: 3}, now.Add(-time.Hour)); err != nil {
		t.Fatalf("写对象: %v", err)
	}
	moved, err := QuarantineOrphans(context.Background(), store, "attachments/", nil, now.Add(-time.Hour), now, nil)
	if err != nil || moved != 0 {
		t.Fatalf("前缀下没有对象时应返回零: moved=%d err=%v", moved, err)
	}
}
