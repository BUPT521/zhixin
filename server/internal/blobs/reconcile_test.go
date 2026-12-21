package blobs

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

// reconcileStore 是附件索引的桩：对象对账只读取它给出的已知键。
type reconcileStore struct {
	Store
	keys []string
	err  error
}

func (r reconcileStore) ListAllKeys(context.Context) ([]string, error) {
	return r.keys, r.err
}

func (r reconcileStore) HasAnyKeys(context.Context) (bool, error) {
	if r.err != nil {
		return false, r.err
	}
	return len(r.keys) > 0, nil
}

func (r reconcileStore) FilterLiveKeys(_ context.Context, keys []string) (map[string]bool, error) {
	if r.err != nil {
		return nil, r.err
	}
	live := make(map[string]bool, len(r.keys))
	for _, key := range r.keys {
		live[key] = true
	}
	found := make(map[string]bool)
	for _, key := range keys {
		if live[key] {
			found[key] = true
		}
	}
	return found, nil
}

// TestReconcileAttachments 核对附件前缀的差集：attachment 表里仍登记的对象保留，
// 没有行且超过宽限期的对象在比例上限内移入隔离区，宽限期内的保留。
func TestReconcileAttachments(t *testing.T) {
	ctx := context.Background()
	objects := objectstore.NewMemory()
	liveKeys := make([]string, 0, 20)
	for i := range 20 {
		liveKeys = append(liveKeys, objectstore.AttachmentKey("u1", fmt.Sprintf("%064x", i+1)))
	}
	staleKey := objectstore.AttachmentKey("u1", strings.Repeat("b", 64))
	freshKey := objectstore.AttachmentKey("u2", strings.Repeat("c", 64))
	svc := NewService(reconcileStore{keys: liveKeys}, 1<<20).SetObjectStore(objects)
	fixed := time.Date(2026, 11, 20, 12, 0, 0, 0, time.UTC)
	svc.now = func() time.Time { return fixed }

	for _, key := range liveKeys {
		if err := objects.PutAt(ctx, key, strings.NewReader("live"),
			objectstore.Info{Size: 4}, fixed.Add(-2*objectstore.ReconcileGrace)); err != nil {
			t.Fatalf("put %s: %v", key, err)
		}
	}
	for _, item := range []struct {
		key  string
		at   time.Time
		body string
	}{
		{staleKey, fixed.Add(-2 * objectstore.ReconcileGrace), "old!"},
		{freshKey, fixed.Add(-time.Minute), "new!"},
	} {
		if err := objects.PutAt(ctx, item.key, strings.NewReader(item.body),
			objectstore.Info{Size: int64(len(item.body))}, item.at); err != nil {
			t.Fatalf("put %s: %v", item.key, err)
		}
	}

	removed, err := svc.Reconcile(ctx)
	if err != nil {
		t.Fatalf("reconcile: %v", err)
	}
	if removed != 1 {
		t.Fatalf("只应移动一个没有索引的旧附件，处理了 %d 个", removed)
	}
	if _, err := objects.Stat(ctx, staleKey); !errors.Is(err, objectstore.ErrNotFound) {
		t.Fatalf("超过宽限期的遗留附件应从原前缀移走，得到 %v", err)
	}
	if _, err := objects.Stat(ctx, objectstore.QuarantineKey("2026-11-20", staleKey)); err != nil {
		t.Fatalf("遗留附件应先移入隔离区: %v", err)
	}
	if _, err := objects.Stat(ctx, liveKeys[0]); err != nil {
		t.Fatalf("仍登记的附件不能删: %v", err)
	}
	if _, err := objects.Stat(ctx, freshKey); err != nil {
		t.Fatalf("宽限期内的附件不能删: %v", err)
	}
}

// TestReconcileStopsOnAttachmentIndexError 核对附件索引读取失败时对账直接返回
// 错误：已知键拿到之后才开始删对象，不会先删掉一部分再停在半路。
func TestReconcileStopsOnAttachmentIndexError(t *testing.T) {
	ctx := context.Background()
	objects := objectstore.NewMemory()
	svc := NewService(reconcileStore{err: errors.New("附件索引不可用")}, 1<<20).SetObjectStore(objects)
	fixed := time.Date(2026, 11, 20, 12, 0, 0, 0, time.UTC)
	svc.now = func() time.Time { return fixed }

	staleKey := objectstore.AttachmentKey("u2", strings.Repeat("a", 64))
	if err := objects.PutAt(ctx, staleKey, strings.NewReader("old"),
		objectstore.Info{Size: 3}, fixed.Add(-2*objectstore.ReconcileGrace)); err != nil {
		t.Fatalf("put stale object: %v", err)
	}
	if _, err := svc.Reconcile(ctx); err == nil {
		t.Fatal("附件索引读取失败时应返回错误")
	}
	if _, err := objects.Stat(ctx, staleKey); err != nil {
		t.Fatalf("索引读取失败时不应删除任何对象: %v", err)
	}
}

// TestReconcileSkipsEmptyDatabase 守住 Z10 第一项：账号表与附件索引都为空时，
// 对账跳过且不移动对象存储里的任何旧对象。
func TestReconcileSkipsEmptyDatabase(t *testing.T) {
	ctx := context.Background()
	objects := objectstore.NewMemory()
	svc := NewService(reconcileStore{}, 1<<20).SetObjectStore(objects).
		SetAccountChecker(func(context.Context) (bool, error) { return false, nil })
	fixed := time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)
	svc.now = func() time.Time { return fixed }

	staleKey := objectstore.AttachmentKey("u1", strings.Repeat("a", 64))
	if err := objects.PutAt(ctx, staleKey, strings.NewReader("old"),
		objectstore.Info{Size: 3}, fixed.Add(-2*objectstore.ReconcileGrace)); err != nil {
		t.Fatalf("put stale: %v", err)
	}
	handled, err := svc.Reconcile(ctx)
	if err != nil || handled != 0 {
		t.Fatalf("空库对账应跳过，得到 handled=%d err=%v", handled, err)
	}
	if _, err := objects.Stat(ctx, staleKey); err != nil {
		t.Fatalf("空库跳过时不能删除或移动既有对象: %v", err)
	}
}

// TestReconcileDisabledSkipsRun 守住 Z10 第四项：开关关闭时 Reconcile 不移动也
// 不删除任何对象。
func TestReconcileDisabledSkipsRun(t *testing.T) {
	ctx := context.Background()
	objects := objectstore.NewMemory()
	svc := NewService(reconcileStore{}, 1<<20).SetObjectStore(objects).
		SetAccountChecker(func(context.Context) (bool, error) { return true, nil }).
		SetReconcileEnabled(false)
	fixed := time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)
	svc.now = func() time.Time { return fixed }

	staleKey := objectstore.AttachmentKey("u1", strings.Repeat("a", 64))
	if err := objects.PutAt(ctx, staleKey, strings.NewReader("old"),
		objectstore.Info{Size: 3}, fixed.Add(-2*objectstore.ReconcileGrace)); err != nil {
		t.Fatalf("put stale: %v", err)
	}
	if handled, err := svc.Reconcile(ctx); err != nil || handled != 0 {
		t.Fatalf("开关关闭时不应处理任何对象: handled=%d err=%v", handled, err)
	}
	if _, err := objects.Stat(ctx, staleKey); err != nil {
		t.Fatalf("开关关闭时既有对象不应被移动或删除: %v", err)
	}
}
