package blobs

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"log/slog"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/metrics"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

// loopStore 记录 HasAnyKeys 的调用，并可以让它失败：对账循环用例据此确认第一轮
// 已经开始，以及构造“对账报错只写日志”的分支。
type loopStore struct {
	reconcileStore
	calls chan struct{}
	fail  error
}

func (s *loopStore) HasAnyKeys(ctx context.Context) (bool, error) {
	if s.calls != nil {
		select {
		case s.calls <- struct{}{}:
		default:
		}
	}
	if s.fail != nil {
		return false, s.fail
	}
	return s.reconcileStore.HasAnyKeys(ctx)
}

// TestReconcileLoopDisabledReturnsBeforeAnyRun 守住 Z10 第四项：开关关闭时连启动
// 那一次都不跑，也不移动任何对象。
func TestReconcileLoopDisabledReturnsBeforeAnyRun(t *testing.T) {
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	objects := objectstore.NewMemory()
	stale := objectstore.AttachmentKey("u1", strings.Repeat("a", 64))
	if err := objects.PutAt(t.Context(), stale, strings.NewReader("old"),
		objectstore.Info{Size: 3}, now.Add(-2*objectstore.ReconcileGrace)); err != nil {
		t.Fatalf("写对象: %v", err)
	}
	var buf bytes.Buffer
	log := slog.New(slog.NewTextHandler(&buf, nil))
	svc := NewService(&loopStore{}, 1<<20).SetObjectStore(objects).SetReconcileEnabled(false)
	svc.now = func() time.Time { return now }

	svc.ReconcileLoop(t.Context(), log)
	if !strings.Contains(buf.String(), "attachment reconcile disabled") {
		t.Fatalf("关闭时应写一条日志说明不跑: %s", buf.String())
	}
	if _, err := objects.Stat(t.Context(), stale); err != nil {
		t.Fatalf("关闭时不应移动对象: %v", err)
	}
}

// TestReconcileLoopRunsOnceWhenIntervalIsZero 核对周期为 0 时只在启动时跑一次：
// 遗留对象移入隔离区之后循环立即返回，不等下一个周期。
func TestReconcileLoopRunsOnceWhenIntervalIsZero(t *testing.T) {
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	objects := objectstore.NewMemory()
	live := objectstore.AttachmentKey("u1", strings.Repeat("a", 64))
	stale := objectstore.AttachmentKey("u1", strings.Repeat("b", 64))
	// 比例上限是 5%，一个孤儿要配够基数才落在上限之内。
	at := now.Add(-2 * objectstore.ReconcileGrace)
	liveKeys := []string{live}
	for i := 0; i < 30; i++ {
		liveKeys = append(liveKeys, objectstore.AttachmentKey("u1", fmt.Sprintf("%064x", i+1)))
	}
	for _, key := range append(append([]string(nil), liveKeys...), stale) {
		if err := objects.PutAt(t.Context(), key, strings.NewReader("old"), objectstore.Info{Size: 3}, at); err != nil {
			t.Fatalf("写对象 %q: %v", key, err)
		}
	}
	svc := NewService(&loopStore{reconcileStore: reconcileStore{keys: liveKeys}}, 1<<20).
		SetObjectStore(objects).SetReconcileInterval(0)
	svc.now = func() time.Time { return now }
	if svc.reconcileInterval != 0 {
		t.Fatalf("周期应设为 0，实际 %v", svc.reconcileInterval)
	}

	svc.ReconcileLoop(t.Context(), pruneLogger())
	if _, err := objects.Stat(t.Context(), stale); !errors.Is(err, objectstore.ErrNotFound) {
		t.Fatalf("启动那一轮应把遗留对象移走: %v", err)
	}
	if _, err := objects.Stat(t.Context(), objectstore.QuarantineKey("2026-12-21", stale)); err != nil {
		t.Fatalf("遗留对象应先移入隔离区: %v", err)
	}
	if _, err := objects.Stat(t.Context(), live); err != nil {
		t.Fatalf("仍登记的对象不能删: %v", err)
	}
}

// TestReconcileLoopLogsRunError 核对单轮对账失败只写日志，不让循环退出：维护任务
// 不能因为一次库故障停到下一次重启。
func TestReconcileLoopLogsRunError(t *testing.T) {
	var buf bytes.Buffer
	log := slog.New(slog.NewTextHandler(&buf, nil))
	indexErr := errors.New("attachment index unavailable")
	svc := NewService(&loopStore{fail: indexErr}, 1<<20)
	svc.SetObjectStore(objectstore.NewMemory())

	svc.ReconcileLoop(t.Context(), log)
	if !strings.Contains(buf.String(), "reconcile orphan attachment objects") || !strings.Contains(buf.String(), indexErr.Error()) {
		t.Fatalf("失败时应写一条带原因的错误日志: %s", buf.String())
	}
}

// TestReconcileLoopStopsWhenContextCanceled 核对有周期时循环在上下文取消后返回，
// 启动那一轮照常先跑。
func TestReconcileLoopStopsWhenContextCanceled(t *testing.T) {
	store := &loopStore{calls: make(chan struct{}, 1)}
	svc := NewService(store, 1<<20).SetObjectStore(objectstore.NewMemory()).
		SetReconcileInterval(time.Hour).
		SetAccountChecker(func(context.Context) (bool, error) { return true, nil })
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	done := make(chan struct{})
	go func() {
		defer close(done)
		svc.ReconcileLoop(ctx, pruneLogger())
	}()
	select {
	case <-store.calls:
	case <-time.After(5 * time.Second):
		t.Fatal("启动那一轮对账没有开始")
	}
	cancel()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("上下文取消后 ReconcileLoop 应返回")
	}
}

// TestServiceReconcileSetters 核对对账选项的 setter：每个都返回同一个服务便于链式
// 装配，并把值写到对应字段；没有日志出口时回落到默认出口。
func TestServiceReconcileSetters(t *testing.T) {
	log := pruneLogger()
	svc := NewService(&faultyBlobStore{}, 8)
	if got := svc.MaxBytes(); got != 8 {
		t.Fatalf("MaxBytes = %d，期望 8", got)
	}
	if got := svc.SetReconcileInterval(90 * time.Minute); got != svc || svc.reconcileInterval != 90*time.Minute {
		t.Fatalf("SetReconcileInterval 没写进字段: %v", svc.reconcileInterval)
	}
	if got := svc.SetLogger(log); got != svc || svc.log != log {
		t.Fatalf("SetLogger 没写进字段")
	}
	svc.log = nil
	if svc.logger() == nil {
		t.Fatal("没有日志出口时应回落到默认出口")
	}
	reg := metrics.New(metrics.BuildInfo{})
	if got := svc.SetMetrics(reg); got != svc || svc.metrics != reg {
		t.Fatal("SetMetrics 没写进字段")
	}
	if got := svc.SetMetrics(nil); got != svc || svc.metrics != nil {
		t.Fatal("SetMetrics(nil) 应清掉指标出口")
	}
	if got := svc.SetReconcileEnabled(false); got != svc || svc.reconcileEnabled {
		t.Fatalf("SetReconcileEnabled(false) 没生效")
	}
	if got := svc.SetAccountChecker(func(context.Context) (bool, error) { return true, nil }); got != svc || svc.hasAccounts == nil {
		t.Fatalf("SetAccountChecker 没写进字段")
	}
	if got := svc.SetInstallMarkerChecker(nil); got != svc || svc.hasInstallMarker != nil {
		t.Fatalf("SetInstallMarkerChecker(nil) 应清掉检查")
	}
	if got := svc.SetObjectStore(nil); got != svc || svc.objects != nil {
		t.Fatalf("SetObjectStore(nil) 应清掉对象存储")
	}
}
