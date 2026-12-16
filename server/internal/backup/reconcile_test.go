package backup

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"log/slog"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

// fakeAttachmentKeys 是附件索引的桩：对账只读取它给出的已知键。
type fakeAttachmentKeys struct {
	keys []string
	err  error
}

func (f fakeAttachmentKeys) ListAllKeys(context.Context) ([]string, error) {
	return f.keys, f.err
}

// TestReconcileRemovesOnlyStaleOrphans 核对对账的三条边界：元数据在、对象也在
// 时不动；对象没有元数据且超过宽限期时移入隔离区；对象没有元数据但刚写入时保留，
// 避免删掉一次正在进行中的上传。
func TestReconcileRemovesOnlyStaleOrphans(t *testing.T) {
	ctx := context.Background()
	users := make([]string, 20)
	for i := range users {
		users[i] = fmt.Sprintf("u-%02d", i)
	}
	store := OpenTestStore(t, users...)
	objects := store.Objects
	svc := NewService(store, objects, fakeAttachmentKeys{}, 1<<20, 20, 27)
	fixed := time.Date(2026, 11, 20, 12, 0, 0, 0, time.UTC)
	svc.now = func() time.Time { return fixed }

	// 写入 20 份有效备份，使 1 个孤儿对象落在 5% 比例上限之内。
	var liveKey string
	for i, userID := range users {
		meta, err := svc.Upload(ctx, userID, fmt.Sprintf("sha-%02d", i), 27, "", 4, strings.NewReader("zip1"))
		if err != nil {
			t.Fatalf("upload %d: %v", i, err)
		}
		key := objectstore.BackupKey(userID, meta.ID)

		if i == 0 {
			liveKey = key
		}
	}

	// 对象在、元数据没有且够旧：移入隔离区。
	staleKey := objectstore.BackupKey("u2", strings.Repeat("a", 32))
	if err := objects.PutAt(ctx, staleKey, strings.NewReader("old"),
		objectstore.Info{Size: 3}, fixed.Add(-2*ReconcileGrace)); err != nil {
		t.Fatalf("put stale object: %v", err)
	}

	// 对象在、元数据没有但刚写入：保留。
	freshKey := objectstore.BackupKey("u3", strings.Repeat("b", 32))
	if err := objects.PutAt(ctx, freshKey, strings.NewReader("new"),
		objectstore.Info{Size: 3}, fixed.Add(-time.Minute)); err != nil {
		t.Fatalf("put fresh object: %v", err)
	}

	removed, err := svc.Reconcile(ctx)
	if err != nil {
		t.Fatalf("reconcile: %v", err)
	}
	if removed != 1 {
		t.Fatalf("只应移入隔离区一个遗留对象，处理了 %d 个", removed)
	}
	if _, err := objects.Stat(ctx, staleKey); !errors.Is(err, objectstore.ErrNotFound) {
		t.Fatalf("超过宽限期的遗留对象应从原前缀移走，得到 %v", err)
	}
	if _, err := objects.Stat(ctx, objectstore.QuarantineKey("2026-11-20", staleKey)); err != nil {
		t.Fatalf("遗留对象应先移入隔离区: %v", err)
	}
	if _, err := objects.Stat(ctx, liveKey); err != nil {
		t.Fatalf("有元数据的对象不能删: %v", err)
	}
	if _, err := objects.Stat(ctx, freshKey); err != nil {
		t.Fatalf("宽限期内的对象不能删: %v", err)
	}
	// 对账只动对象存储，元数据原样保留。
	if list, err := svc.List(ctx, "u-00"); err != nil || len(list) != 1 {
		t.Fatalf("元数据不应变化: %+v, %v", list, err)
	}
}

// TestReconcileAttachments 核对附件前缀也走同一套差集：attachment 表里仍登记
// 的对象保留，没有行且超过宽限期的对象在比例上限内移入隔离区，宽限期内的保留。
func TestReconcileAttachments(t *testing.T) {
	ctx := context.Background()
	objects := objectstore.NewMemory()
	liveKeys := make([]string, 0, 20)
	for i := range 20 {
		liveKeys = append(liveKeys, objectstore.AttachmentKey("u1", fmt.Sprintf("%064x", i+1)))
	}
	staleKey := objectstore.AttachmentKey("u1", strings.Repeat("b", 64))
	freshKey := objectstore.AttachmentKey("u2", strings.Repeat("c", 64))
	svc := NewService(OpenTestStore(t, "u1", "u2"), objects, fakeAttachmentKeys{keys: liveKeys}, 1<<20, 2, 27)
	fixed := time.Date(2026, 11, 20, 12, 0, 0, 0, time.UTC)
	svc.now = func() time.Time { return fixed }

	for _, key := range liveKeys {
		if err := objects.PutAt(ctx, key, strings.NewReader("live"),
			objectstore.Info{Size: 4}, fixed.Add(-2*ReconcileGrace)); err != nil {
			t.Fatalf("put %s: %v", key, err)
		}
	}
	for _, item := range []struct {
		key  string
		at   time.Time
		body string
	}{
		{staleKey, fixed.Add(-2 * ReconcileGrace), "old!"},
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
// 错误：两份已知键都拿到之后才开始删对象，不会先删掉一部分再停在半路。
func TestReconcileStopsOnAttachmentIndexError(t *testing.T) {
	ctx := context.Background()
	objects := objectstore.NewMemory()
	svc := NewService(OpenTestStore(t, "u1", "u2"), objects, fakeAttachmentKeys{err: errors.New("附件索引不可用")}, 1<<20, 2, 27)
	fixed := time.Date(2026, 11, 20, 12, 0, 0, 0, time.UTC)
	svc.now = func() time.Time { return fixed }

	staleKey := objectstore.BackupKey("u2", strings.Repeat("a", 32))
	if err := objects.PutAt(ctx, staleKey, strings.NewReader("old"),
		objectstore.Info{Size: 3}, fixed.Add(-2*ReconcileGrace)); err != nil {
		t.Fatalf("put stale object: %v", err)
	}
	if _, err := svc.Reconcile(ctx); err == nil {
		t.Fatal("附件索引读取失败时应返回错误")
	}
	if _, err := objects.Stat(ctx, staleKey); err != nil {
		t.Fatalf("索引读取失败时不应删除任何对象: %v", err)
	}
}

// TestPostgresStoreListAllKeys 核对每条元数据能生成与对象存储一致的键，
// 对账拿它求差集。
func TestPostgresStoreListAllKeys(t *testing.T) {
	ctx := context.Background()
	store := OpenTestStore(t, "u1", "u2")
	for _, item := range []struct{ userID, id string }{{"u1", "b1"}, {"u2", "b2"}} {
		meta := Meta{ID: item.id, Size: 3, CreatedAt: time.Now().UTC()}
		if err := store.Put(ctx, item.userID, meta, bytes.NewReader([]byte("zip")), 2); err != nil {
			t.Fatalf("put %s/%s: %v", item.userID, item.id, err)
		}
	}

	keys, err := store.ListAllKeys(ctx)
	if err != nil {
		t.Fatalf("list all keys: %v", err)
	}
	got := make(map[string]bool, len(keys))
	for _, key := range keys {
		got[key] = true
	}
	for _, want := range []string{objectstore.BackupKey("u1", "b1"), objectstore.BackupKey("u2", "b2")} {
		if !got[want] {
			t.Fatalf("ListAllKeys 缺少 %q，得到 %v", want, keys)
		}
	}
	if len(keys) != 2 {
		t.Fatalf("ListAllKeys 应返回 2 个键，得到 %v", keys)
	}
}

// TestReconcileSkipsEmptyDatabase 守住 Z10 第一项：库里没有任何账号与索引行时，
// 对账跳过且不移动或删除对象存储里已有的任何旧对象。
func TestReconcileSkipsEmptyDatabase(t *testing.T) {
	ctx := context.Background()
	objects := objectstore.NewMemory()
	fixed := time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)
	svc := NewService(OpenTestStore(t, "u1", "u2"), objects, fakeAttachmentKeys{}, 1<<20, 2, 34)
	svc.now = func() time.Time { return fixed }
	svc.SetAccountChecker(func(context.Context) (bool, error) { return false, nil })

	staleKey := objectstore.BackupKey("u1", strings.Repeat("a", 32))
	if err := objects.PutAt(ctx, staleKey, strings.NewReader("old"), objectstore.Info{Size: 3}, fixed.Add(-2*ReconcileGrace)); err != nil {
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

// TestReconcileStopsWhenExceedingCapOrPercent 守住 Z10 第二项：待隔离对象超过
// 列出对象的 5% 时，只记日志等人工确认，不移动任何对象；超过 100 个同样拦下。
func TestReconcileStopsWhenExceedingCapOrPercent(t *testing.T) {
	ctx := context.Background()
	objects := objectstore.NewMemory()
	fixed := time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)
	var logs bytes.Buffer
	svc := NewService(OpenTestStore(t, "u1", "u2"), objects, fakeAttachmentKeys{}, 1<<20, 2, 34)
	svc.now = func() time.Time { return fixed }
	svc.SetAccountChecker(func(context.Context) (bool, error) { return true, nil })
	svc.SetLogger(slog.New(slog.NewTextHandler(&logs, nil)))

	// 10 个对象里 2 个孤儿（20% > 5%），应全部保留并写警告日志。
	for i := range 2 {
		key := objectstore.BackupKey("u1", fmt.Sprintf("%032x", i+1))
		if err := objects.PutAt(ctx, key, strings.NewReader("old"), objectstore.Info{Size: 3}, fixed.Add(-2*ReconcileGrace)); err != nil {
			t.Fatalf("put orphan: %v", err)
		}
	}
	liveKeys := make([]string, 0, 8)
	store := OpenTestStore(t, "u1", "u2")
	for i := range 8 {
		id := fmt.Sprintf("%032x", i+10)
		if err := store.Put(ctx, "u1", Meta{ID: id, Size: 3, CreatedAt: fixed}, strings.NewReader("zip"), 10); err != nil {
			t.Fatalf("seed meta: %v", err)
		}
		key := objectstore.BackupKey("u1", id)
		liveKeys = append(liveKeys, key)
		if err := objects.PutAt(ctx, key, strings.NewReader("zip"), objectstore.Info{Size: 3}, fixed.Add(-2*ReconcileGrace)); err != nil {
			t.Fatalf("put live: %v", err)
		}
	}
	svc.store = store

	handled, err := svc.Reconcile(ctx)
	if err != nil || handled != 0 {
		t.Fatalf("超过 5%% 应拦截，得到 handled=%d err=%v", handled, err)
	}
	if !strings.Contains(logs.String(), "exceeded cap") {
		t.Fatalf("超限应记录结构化警告日志: %s", logs.String())
	}
	if _, err := objects.Stat(ctx, objectstore.BackupKey("u1", fmt.Sprintf("%032x", 1))); err != nil {
		t.Fatalf("超限拦截时孤儿对象应保持在原位: %v", err)
	}
	_ = liveKeys
}

// TestReconcilePurgesExpiredQuarantineAfterSevenDays 守住 Z10 第三项：移入隔离区
// 不满 7 天时保留，满 7 天之后顺带删除。
func TestReconcilePurgesExpiredQuarantineAfterSevenDays(t *testing.T) {
	ctx := context.Background()
	objects := objectstore.NewMemory()
	day0 := time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)
	svc := NewService(OpenTestStore(t, "u1", "u2"), objects, fakeAttachmentKeys{}, 1<<20, 2, 34)
	svc.SetAccountChecker(func(context.Context) (bool, error) { return true, nil })

	qKey := objectstore.QuarantineKey("2026-12-01", objectstore.BackupKey("u1", strings.Repeat("a", 32)))
	if err := objects.PutAt(ctx, qKey, strings.NewReader("old"), objectstore.Info{Size: 3}, day0); err != nil {
		t.Fatalf("seed quarantine: %v", err)
	}

	// 第 6 天不删。
	svc.now = func() time.Time { return day0.Add(6 * 24 * time.Hour) }
	if handled, err := svc.Reconcile(ctx); err != nil || handled != 0 {
		t.Fatalf("未满 7 天不应删除隔离对象: handled=%d err=%v", handled, err)
	}
	if _, err := objects.Stat(ctx, qKey); err != nil {
		t.Fatalf("未满 7 天隔离对象应仍在: %v", err)
	}

	// 满 7 天（2026-12-09 00:00Z 起）删除。
	svc.now = func() time.Time { return day0.Add(8 * 24 * time.Hour) }
	handled, err := svc.Reconcile(ctx)
	if err != nil || handled != 1 {
		t.Fatalf("满 7 天应删除 1 个隔离对象: handled=%d err=%v", handled, err)
	}
	if _, err := objects.Stat(ctx, qKey); !errors.Is(err, objectstore.ErrNotFound) {
		t.Fatalf("满 7 天隔离对象应已删除，得到 %v", err)
	}
}

// TestReconcileDisabledSkipsStartupAndManualRun 守住 Z10 第四项：开关关闭时，
// ReconcileLoop 的启动那一次与手动 Reconcile 都不移动也不删除任何对象。
func TestReconcileDisabledSkipsStartupAndManualRun(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	objects := objectstore.NewMemory()
	fixed := time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)
	svc := NewService(OpenTestStore(t, "u1", "u2"), objects, fakeAttachmentKeys{}, 1<<20, 2, 34)
	svc.now = func() time.Time { return fixed }
	svc.SetAccountChecker(func(context.Context) (bool, error) { return true, nil })
	svc.SetReconcileEnabled(false)

	staleKey := objectstore.BackupKey("u1", strings.Repeat("a", 32))
	if err := objects.PutAt(ctx, staleKey, strings.NewReader("old"), objectstore.Info{Size: 3}, fixed.Add(-2*ReconcileGrace)); err != nil {
		t.Fatalf("put stale: %v", err)
	}

	svc.ReconcileLoop(ctx, slog.New(slog.NewTextHandler(&bytes.Buffer{}, nil)))
	if handled, err := svc.Reconcile(ctx); err != nil || handled != 0 {
		t.Fatalf("开关关闭时不应处理任何对象: handled=%d err=%v", handled, err)
	}
	if _, err := objects.Stat(ctx, staleKey); err != nil {
		t.Fatalf("开关关闭时既有对象不应被移动或删除: %v", err)
	}
}

// TestReconcileRequiresInstallMarker 守住 Z10 的建库标记检查：即使账号表非空，
// 建库标记缺失时也跳过对象存储对账。
func TestReconcileRequiresInstallMarker(t *testing.T) {
	ctx := context.Background()
	objects := objectstore.NewMemory()
	fixed := time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)
	svc := NewService(OpenTestStore(t, "u1", "u2"), objects, fakeAttachmentKeys{}, 1<<20, 2, 35)
	svc.now = func() time.Time { return fixed }
	svc.SetAccountChecker(func(context.Context) (bool, error) { return true, nil })
	svc.SetInstallMarkerChecker(func(context.Context) (bool, error) { return false, nil })

	staleKey := objectstore.BackupKey("u1", strings.Repeat("a", 32))
	if err := objects.PutAt(ctx, staleKey, strings.NewReader("old"), objectstore.Info{Size: 3}, fixed.Add(-2*ReconcileGrace)); err != nil {
		t.Fatalf("put stale: %v", err)
	}
	if handled, err := svc.Reconcile(ctx); err != nil || handled != 0 {
		t.Fatalf("建库标记缺失时不应处理任何对象: handled=%d err=%v", handled, err)
	}
	if _, err := objects.Stat(ctx, staleKey); err != nil {
		t.Fatalf("建库标记缺失时不应移动对象: %v", err)
	}
}
