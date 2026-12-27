package server

import (
	"context"
	"sync"
	"time"

	"github.com/BUPT521/zhixin/server/internal/periodic"
)

func (a *assembly) startFileJobs(ctx context.Context, jobs *sync.WaitGroup, files *fileServices) {
	log, ledger := a.log, a.stores.Transfers
	jobs.Go(func() { files.uploads.SweepLoop(ctx) })
	jobs.Go(func() { files.backups.ReconcileLoop(ctx, log) })
	jobs.Go(func() { files.attachments.ReconcileLoop(ctx, log) })

	// 传输计数清理独立于对象对账。每项检查独立调度，避免对象存储阻塞账本清理。
	check := func(name string, timeout time.Duration, run func(context.Context) error) {
		jobs.Go(func() {
			periodic.Run(ctx, 6*time.Hour, func() {
				runCtx, cancel := context.WithTimeout(ctx, timeout)
				defer cancel()
				if err := run(runCtx); err != nil && ctx.Err() == nil {
					log.Error(name, "error", err)
				}
			})
		})
	}
	check("prune transfer counters", time.Minute, func(ctx context.Context) error {
		return ledger.PruneTransfers(ctx, time.Now().UTC().AddDate(0, 0, -1))
	})

	if !a.cfg.ReconcileEnabled {
		return
	}
	if sampler, ok := a.stores.Backups.(interface{ CheckObjectSample(context.Context) error }); ok {
		check("object integrity check", 5*time.Minute, sampler.CheckObjectSample)
	}
	check("prune attachment rows without bytes", 5*time.Minute, func(ctx context.Context) error {
		_, err := files.attachments.PruneMissingRows(ctx, log)
		return err
	})
}

// 停服时先等待周期任务和已受理的发信，调用方才能关闭数据库。
// 超时后可以继续等待，同一次停服只启动一条等待协程。
func waitForShutdown(jobs *sync.WaitGroup, waitForMail func()) func(context.Context) error {
	var once sync.Once
	done := make(chan struct{})
	return func(ctx context.Context) error {
		once.Do(func() {
			go func() {
				jobs.Wait()
				waitForMail()
				close(done)
			}()
		})
		select {
		case <-done:
			return nil
		case <-ctx.Done():
			return ctx.Err()
		}
	}
}
