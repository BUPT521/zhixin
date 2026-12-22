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

// brokenPurgeStore 只让隔离区前缀的分页列举失败，用来核对对账在清理阶段出错时
// 的返回值。
type brokenPurgeStore struct {
	*objectstore.Memory
}

func (s brokenPurgeStore) ListPage(ctx context.Context, prefix, after string, limit int) ([]objectstore.Object, error) {
	if prefix == objectstore.QuarantinePrefix {
		return nil, errors.New("quarantine listing failed")
	}
	return s.Memory.ListPage(ctx, prefix, after, limit)
}

// TestReconcileSkipsWithoutObjectStore 核对没有注入对象存储时直接跳过：开发环境
// 只配数据库时后台任务不能因为缺少对象存储报错。
func TestReconcileSkipsWithoutObjectStore(t *testing.T) {
	svc := NewService(reconcileStore{}, 1<<20)
	handled, err := svc.Reconcile(t.Context())
	if err != nil || handled != 0 {
		t.Fatalf("没有对象存储时应跳过: handled=%d err=%v", handled, err)
	}
}

// TestReconcileRequiresInstallMarker 守住 Z10 第三项：库里没有建库标记时跳过，
// 标记检查本身出错时返回错误，两种情况都不动对象存储里的旧对象。
func TestReconcileRequiresInstallMarker(t *testing.T) {
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	objects := objectstore.NewMemory()
	stale := objectstore.AttachmentKey("u1", strings.Repeat("a", 64))
	if err := objects.PutAt(t.Context(), stale, strings.NewReader("old"),
		objectstore.Info{Size: 3}, now.Add(-2*objectstore.ReconcileGrace)); err != nil {
		t.Fatalf("写对象: %v", err)
	}

	t.Run("marker_missing", func(t *testing.T) {
		svc := NewService(reconcileStore{}, 1<<20).SetObjectStore(objects).
			SetAccountChecker(func(context.Context) (bool, error) { return true, nil }).
			SetInstallMarkerChecker(func(context.Context) (bool, error) { return false, nil })
		svc.now = func() time.Time { return now }
		handled, err := svc.Reconcile(t.Context())
		if err != nil || handled != 0 {
			t.Fatalf("没有建库标记时应跳过: handled=%d err=%v", handled, err)
		}
		if _, err := objects.Stat(t.Context(), stale); err != nil {
			t.Fatalf("跳过时不应移动对象: %v", err)
		}
	})

	t.Run("marker_error", func(t *testing.T) {
		markerErr := errors.New("install marker table unavailable")
		svc := NewService(reconcileStore{}, 1<<20).SetObjectStore(objects).
			SetInstallMarkerChecker(func(context.Context) (bool, error) { return false, markerErr })
		svc.now = func() time.Time { return now }
		if _, err := svc.Reconcile(t.Context()); !errors.Is(err, markerErr) {
			t.Fatalf("标记检查失败应原样返回: %v", err)
		}
	})
}

// TestReconcileReportsAccountCheckerError 核对账号非空检查出错时返回错误：查不出
// 有没有账号就不继续，免得空库误删。
func TestReconcileReportsAccountCheckerError(t *testing.T) {
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	checkErr := errors.New("account table unavailable")
	svc := NewService(reconcileStore{}, 1<<20).
		SetObjectStore(objectstore.NewMemory()).
		SetAccountChecker(func(context.Context) (bool, error) { return false, checkErr })
	svc.now = func() time.Time { return now }
	if _, err := svc.Reconcile(t.Context()); !errors.Is(err, checkErr) {
		t.Fatalf("账号检查失败应原样返回: %v", err)
	}
}

// TestReconcileCountsQuarantinedBeforePurgeFailure 核对清理阶段出错时的返回值：
// 本轮已经移入隔离区的对象照样计数，错误一起返回，运维据此知道这一轮只做了一半。
func TestReconcileCountsQuarantinedBeforePurgeFailure(t *testing.T) {
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	at := now.Add(-2 * objectstore.ReconcileGrace)
	mem := objectstore.NewMemory()
	liveKeys := make([]string, 0, 30)
	for i := 0; i < 30; i++ {
		key := objectstore.AttachmentKey("u1", fmt.Sprintf("%064x", i+1))
		liveKeys = append(liveKeys, key)
		if err := mem.PutAt(t.Context(), key, strings.NewReader("live"), objectstore.Info{Size: 4}, at); err != nil {
			t.Fatalf("写对象: %v", err)
		}
	}
	stale := objectstore.AttachmentKey("u1", strings.Repeat("b", 64))
	if err := mem.PutAt(t.Context(), stale, strings.NewReader("old"), objectstore.Info{Size: 3}, at); err != nil {
		t.Fatalf("写孤儿对象: %v", err)
	}

	svc := NewService(reconcileStore{keys: liveKeys}, 1<<20).
		SetObjectStore(brokenPurgeStore{Memory: mem})
	svc.now = func() time.Time { return now }
	handled, err := svc.Reconcile(t.Context())
	if err == nil || !strings.Contains(err.Error(), "quarantine listing failed") {
		t.Fatalf("清理失败应返回原错误: %v", err)
	}
	if handled != 1 {
		t.Fatalf("已经移入隔离区的对象应计入，handled=%d", handled)
	}
	if _, err := mem.Stat(t.Context(), objectstore.QuarantineKey("2026-12-21", stale)); err != nil {
		t.Fatalf("孤儿对象应已移入隔离区: %v", err)
	}
}

// failingLiveStore 让批量回查索引行失败，核对“隔离阶段出错就返回、不进入清理
// 阶段”的分支。
type failingLiveStore struct {
	reconcileStore
	liveErr error
}

func (s failingLiveStore) HasAnyKeys(context.Context) (bool, error) { return true, nil }

func (s failingLiveStore) FilterLiveKeys(context.Context, []string) (map[string]bool, error) {
	return nil, s.liveErr
}

// TestReconcileStopsWhenLiveCheckFails 核对批量回查索引行失败时对账返回错误，本轮
// 一个对象都不移动：库不可用时不能凭猜测搬对象。
func TestReconcileStopsWhenLiveCheckFails(t *testing.T) {
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	at := now.Add(-2 * objectstore.ReconcileGrace)
	objects := objectstore.NewMemory()
	liveKeys := make([]string, 0, 30)
	for i := 0; i < 30; i++ {
		key := objectstore.AttachmentKey("u1", fmt.Sprintf("%064x", i+1))
		liveKeys = append(liveKeys, key)
		if err := objects.PutAt(t.Context(), key, strings.NewReader("live"), objectstore.Info{Size: 4}, at); err != nil {
			t.Fatalf("写对象: %v", err)
		}
	}
	stale := objectstore.AttachmentKey("u1", strings.Repeat("b", 64))
	if err := objects.PutAt(t.Context(), stale, strings.NewReader("old"), objectstore.Info{Size: 3}, at); err != nil {
		t.Fatalf("写孤儿对象: %v", err)
	}
	liveErr := errors.New("attachment index unavailable")
	svc := NewService(failingLiveStore{reconcileStore: reconcileStore{keys: liveKeys}, liveErr: liveErr}, 1<<20).
		SetObjectStore(objects)
	svc.now = func() time.Time { return now }

	handled, err := svc.Reconcile(t.Context())
	if !errors.Is(err, liveErr) || handled != 0 {
		t.Fatalf("回查失败应返回错误且不移动对象: handled=%d err=%v", handled, err)
	}
	if _, err := objects.Stat(t.Context(), stale); err != nil {
		t.Fatalf("回查失败时对象应留在原处: %v", err)
	}
}
