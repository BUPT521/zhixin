package backup

import (
	"bytes"
	"context"
	"errors"
	"log/slog"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/metrics"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

// keyStore 只实现 Reconcile 需要的那一个查询：其余方法由调用方通过嵌入的 Store
// 提供，用例按需覆盖。计数在周期对账用例里用来观察循环是否真的重跑。
type keyStore struct {
	Store
	hasKeys bool
	hasErr  error
	calls   atomic.Int64
}

func (s *keyStore) HasAnyKeys(context.Context) (bool, error) {
	s.calls.Add(1)
	return s.hasKeys, s.hasErr
}

// failingObjects 让指定前缀的列目录失败，用来核对对账在对象存储报错时的返回路径。
type failingObjects struct {
	*objectstore.Memory
	failPrefix string
	err        error
}

func (o failingObjects) ListPage(ctx context.Context, prefix, after string, limit int) ([]objectstore.Object, error) {
	if prefix == o.failPrefix {
		return nil, o.err
	}
	return o.Memory.ListPage(ctx, prefix, after, limit)
}

// TestReconcileReportsDependencyFailures 守住 Z10 的三道前置检查：建库标记、备份
// 元数据与账号表的查询失败都要原样上抛并计一次 error，而不是当作“没有对象”继续
// 往下走。
func TestReconcileReportsDependencyFailures(t *testing.T) {
	down := errors.New("checker unavailable")
	tests := []struct {
		name  string
		setup func(*Service)
	}{
		{
			name: "install marker",
			setup: func(s *Service) {
				s.SetInstallMarkerChecker(func(context.Context) (bool, error) { return false, down })
			},
		},
		{
			name: "backup metadata",
			setup: func(s *Service) {
				s.store = &keyStore{hasErr: down}
			},
		},
		{
			name: "account table",
			setup: func(s *Service) {
				s.store = &keyStore{hasKeys: false}
				s.SetAccountChecker(func(context.Context) (bool, error) { return false, down })
			},
		},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			reg := metrics.New(metrics.BuildInfo{})
			svc := NewService(&keyStore{hasKeys: true}, objectstore.NewMemory(), 1<<20, 2, 34, 34)
			svc.SetMetrics(reg)
			svc.now = func() time.Time { return time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC) }
			tc.setup(svc)

			handled, err := svc.Reconcile(t.Context())
			if !errors.Is(err, down) || handled != 0 {
				t.Fatalf("依赖查询失败应原样上抛: handled=%d err=%v", handled, err)
			}
			var out bytes.Buffer
			if err := reg.WritePrometheus(&out); err != nil {
				t.Fatalf("metrics: %v", err)
			}
			if !strings.Contains(out.String(), `zhixin_reconcile_runs_total{outcome="error",scope="backup"} 1`) {
				t.Fatalf("失败应计一次 error：%s", out.String())
			}
		})
	}
}

// TestReconcileReportsObjectStoreFailures 守住两个对象存储步骤的失败：扫描遗留
// 对象失败时直接返回；隔离区清理失败时把已经处理的数量一起返回，调用方据此判断
// 这一轮做成了多少。两者都不动已有的有效对象。
func TestReconcileReportsObjectStoreFailures(t *testing.T) {
	down := errors.New("object store unavailable")
	fixed := time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)
	tests := []struct {
		name   string
		prefix string
	}{
		{name: "scan backup prefix", prefix: objectstore.BackupObjectPrefix},
		{name: "purge quarantine", prefix: objectstore.QuarantinePrefix},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			objects := objectstore.NewMemory()
			svc := NewService(&keyStore{hasKeys: true}, failingObjects{Memory: objects, failPrefix: tc.prefix, err: down}, 1<<20, 2, 34, 34)
			svc.now = func() time.Time { return fixed }
			svc.SetLogger(slog.New(slog.NewTextHandler(&bytes.Buffer{}, nil)))
			svc.SetAccountChecker(func(context.Context) (bool, error) { return true, nil })

			handled, err := svc.Reconcile(t.Context())
			if !errors.Is(err, down) || handled != 0 {
				t.Fatalf("%s 失败应原样上抛: handled=%d err=%v", tc.name, handled, err)
			}
		})
	}
}

// TestReconcileLoopRepeatsUntilContextEnds 守住周期对账：设置间隔之后启动时先跑一次，
// 之后按间隔重跑，上下文结束后退出；关闭时连启动那一次也不跑由既有用例覆盖。
func TestReconcileLoopRepeatsUntilContextEnds(t *testing.T) {
	store := &keyStore{hasKeys: true}
	svc := NewService(store, objectstore.NewMemory(), 1<<20, 2, 34, 34)
	svc.SetReconcileInterval(5 * time.Millisecond)
	svc.SetAccountChecker(func(context.Context) (bool, error) { return true, nil })
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	done := make(chan struct{})
	go func() {
		svc.ReconcileLoop(ctx, slog.New(slog.NewTextHandler(&bytes.Buffer{}, nil)))
		close(done)
	}()
	deadline := time.Now().Add(2 * time.Second)
	for store.calls.Load() < 3 {
		if time.Now().After(deadline) {
			t.Fatalf("周期对账只跑了 %d 次", store.calls.Load())
		}
		time.Sleep(time.Millisecond)
	}
	cancel()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("上下文结束后对账循环没有退出")
	}
	if got := store.calls.Load(); got < 3 {
		t.Fatalf("对账应重复执行，实际 %d 次", got)
	}
}

// TestReconcileLoopLogsFailureOfStartupRun 守住启动那一次的失败：ReconcileLoop 不返回
// 错误，失败必须写进结构化日志等下一轮；间隔为 0 时只跑这一次。
func TestReconcileLoopLogsFailureOfStartupRun(t *testing.T) {
	var logs bytes.Buffer
	svc := NewService(&keyStore{hasKeys: true}, objectstore.NewMemory(), 1<<20, 2, 34, 34)
	svc.SetInstallMarkerChecker(func(context.Context) (bool, error) {
		return false, errors.New("install marker unavailable")
	})
	svc.ReconcileLoop(t.Context(), slog.New(slog.NewTextHandler(&logs, nil)))
	if !strings.Contains(logs.String(), "reconcile orphan objects") ||
		!strings.Contains(logs.String(), "install marker unavailable") {
		t.Fatalf("启动对账失败应写日志，得到 %s", logs.String())
	}
}

// TestReconcileRecordsSuccessMetricsAndDefaultLogger 守住成功一轮的指标与默认日志：
// 没有注入 logger 时用进程默认出口，成功轮次记录 ok、处理数量与最近成功时刻，
// 供 /metrics 与告警使用。
func TestReconcileRecordsSuccessMetricsAndDefaultLogger(t *testing.T) {
	reg := metrics.New(metrics.BuildInfo{})
	svc := NewService(&keyStore{hasKeys: true}, objectstore.NewMemory(), 1<<20, 2, 34, 34)
	svc.SetMetrics(reg)
	// 注入 nil 之外的路径：构造时就带默认 logger 的服务不再设置，这里直接清空
	// 验证兜底分支。
	svc.log = nil
	fixed := time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)
	svc.now = func() time.Time { return fixed }
	svc.SetAccountChecker(func(context.Context) (bool, error) { return true, nil })

	handled, err := svc.Reconcile(t.Context())
	if err != nil || handled != 0 {
		t.Fatalf("空对象存储的一轮应成功: handled=%d err=%v", handled, err)
	}
	var out bytes.Buffer
	if err := reg.WritePrometheus(&out); err != nil {
		t.Fatalf("metrics: %v", err)
	}
	for _, want := range []string{
		`zhixin_reconcile_runs_total{outcome="ok",scope="backup"} 1`,
		`zhixin_reconcile_last_success_timestamp_seconds{scope="backup"} `,
	} {
		if !strings.Contains(out.String(), want) {
			t.Fatalf("指标缺少 %q：%s", want, out.String())
		}
	}
}
