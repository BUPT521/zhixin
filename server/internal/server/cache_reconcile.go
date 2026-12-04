package server

import (
	"context"
	"log/slog"
	"time"

	"github.com/BUPT521/zhixin/server/internal/periodic"
)

// 嵌入池对账的两个周期：当天范围每小时一次，全量列举每周一次。全量列举会列出
// chunks/ 与 embeddings/ 下的全部对象，白天不做（ADR-0030 实施方案第 5 节）。
const (
	embeddingCacheReconcileInterval     = time.Hour
	embeddingCacheFullReconcileInterval = 7 * 24 * time.Hour
)

// embeddingCacheReconciler 是共享嵌入池自带的对账能力，由 PostgreSQL 实现提供；
// 进程内的内存实现不满足，装配处据此跳过。
type embeddingCacheReconciler interface {
	Reconcile(ctx context.Context, since time.Time) (int, error)
	ReconcileFull(ctx context.Context) (int, error)
}

// reconcileEmbeddingCacheHourly 核对最近两个周期内写入的条目：对象缺失的那一行
// 元数据与链接删掉，客户端下次刷新重新嵌入。
//
// 窗口按“现在往前两个周期”取，不按当天零点取：零点那条几乎为空，而当天最后
// 一条之后写入的条目会落在两次运行之间，按天取窗口时它们要等每周一次的全量对账
// 才被核对。多取一个周期让相邻两次运行重叠，代价只是重复核对少量条目。
func reconcileEmbeddingCacheHourly(ctx context.Context, cache embeddingCacheReconciler, log *slog.Logger) {
	periodic.Run(ctx, embeddingCacheReconcileInterval, func() {
		start := time.Now().Add(-2 * embeddingCacheReconcileInterval)
		removed, err := cache.Reconcile(ctx, start.UTC())
		logReconcile(log, removed, err, "reconcile embedding cache")
	})
}

// reconcileEmbeddingCacheWeekly 做全量对账：全部条目核对对象，再删除没有元数据的
// 孤儿对象。它从启动之后满七天开始，每七天一次，启动时不跑：进程重启不该在白天
// 触发一次全量列目录，当天的条目由每小时那一轮覆盖。
func reconcileEmbeddingCacheWeekly(ctx context.Context, cache embeddingCacheReconciler, log *slog.Logger) {
	ticker := time.NewTicker(embeddingCacheFullReconcileInterval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			removed, err := cache.ReconcileFull(ctx)
			logReconcile(log, removed, err, "reconcile embedding cache objects")
		}
	}
}

// logReconcile 把一次对账的结果写进日志：失败照常等下一轮，遗留对象不影响请求。
func logReconcile(log *slog.Logger, removed int, err error, message string) {
	if err != nil {
		log.Error(message, slog.String("error", err.Error()))
		return
	}
	if removed > 0 {
		log.Info(message, slog.Int("removed", removed))
	}
}
