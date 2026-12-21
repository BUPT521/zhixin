package backup

import (
	"context"
	"log/slog"
	"time"

	"github.com/BUPT521/zhixin/server/internal/metrics"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/periodic"
)

// ReconcileGrace 是遗留对象要超过多久才会被对账处理；定义在 objectstore 里，
// 附件对账用同一个值，这里只给本包的测试与说明留一个引用。
const ReconcileGrace = objectstore.ReconcileGrace

const (
	reconcilePageSize   = 1000
	reconcileRunTimeout = 10 * time.Minute
)

// SetReconcileInterval 设置后台对账的周期，与配置项
// ZHIXIN_BACKUP_RECONCILE_INTERVAL 对应；设成 0 时只在启动时跑一次。
// 装配处读完配置调用一次。
func (s *Service) SetReconcileInterval(d time.Duration) { s.reconcileInterval = d }

// SetReconcileEnabled 设置后台对账开关（含启动那一次），默认开启（Z10）。
func (s *Service) SetReconcileEnabled(on bool) { s.reconcileEnabled = on }

// SetAccountChecker 注入账号非空检查，避免空库或连错库时误移对象存储（Z10）。
func (s *Service) SetAccountChecker(fn func(context.Context) (bool, error)) { s.hasAccounts = fn }

// SetInstallMarkerChecker 注入建库标记检查，避免对账在未写入标记的空库或错库上删除对象（Z10）。
func (s *Service) SetInstallMarkerChecker(fn func(context.Context) (bool, error)) {
	s.hasInstallMarker = fn
}

// SetLogger 注入结构化日志出口，对账跳过、超限或隔离移动都会写日志。
func (s *Service) SetLogger(log *slog.Logger) {
	if log != nil {
		s.log = log
	}
}

// SetMetrics 注入业务指标注册表；传 nil 时不导出指标。
func (s *Service) SetMetrics(m *metrics.Registry) { s.metrics = m }

func (s *Service) logger() *slog.Logger {
	if s.log != nil {
		return s.log
	}
	return slog.Default()
}

// Reconcile 清理 backups/ 下没有元数据的遗留对象，返回本轮移入隔离区与清理到期
// 隔离对象的总数。附件前缀的遗留对象由 blobs 包的对账负责，备份包只管备份。
//
// 为防止空库、错库或误配置导致整桶删除（Z10）：
//  1. 开关关闭时直接返回；
//  2. 账号表、backup 表与 attachment 表均为空时跳过并记日志；
//  3. 超过宽限期的遗留对象先移到 quarantine/<日期>/<原键>，单次每前缀最多 100 个且
//     不超过列出对象的 5%，超出时只记日志等人工确认；
//  4. 隔离区满 7 天的对象在本轮顺带删除并写结构化日志。
func (s *Service) Reconcile(ctx context.Context) (int, error) {
	if !s.reconcileEnabled {
		s.metrics.RecordReconcile("backup", "skipped", 0, time.Time{})
		return 0, nil
	}
	log := s.logger()
	if s.hasInstallMarker != nil {
		ok, err := s.hasInstallMarker(ctx)
		if err != nil {
			s.metrics.RecordReconcile("backup", "error", 0, time.Time{})
			return 0, err
		}
		if !ok {
			log.Warn("skipping object reconcile: install marker missing", slog.String("scope", "backup"))
			s.metrics.RecordReconcile("backup", "skipped", 0, time.Time{})
			return 0, nil
		}
	}
	backupKeys, err := s.store.ListAllKeys(ctx)
	if err != nil {
		s.metrics.RecordReconcile("backup", "error", 0, time.Time{})
		return 0, err
	}
	if len(backupKeys) == 0 {
		hasAccounts := false
		if s.hasAccounts != nil {
			hasAccounts, err = s.hasAccounts(ctx)
			if err != nil {
				s.metrics.RecordReconcile("backup", "error", 0, time.Time{})
				return 0, err
			}
		}
		if !hasAccounts {
			log.Warn("skipping object reconcile: database is empty", slog.String("scope", "backup"))
			s.metrics.RecordReconcile("backup", "skipped", 0, time.Time{})
			return 0, nil
		}
	}
	now := s.now().UTC()
	cutoff := now.Add(-ReconcileGrace)
	live := make(map[string]bool, len(backupKeys))
	for _, key := range backupKeys {
		live[key] = true
	}
	handled, err := objectstore.QuarantineOrphansPaged(ctx, s.objects, objectstore.BackupObjectPrefix,
		func(key string) bool { return live[key] }, cutoff, now, log, reconcilePageSize)
	if err != nil {
		s.metrics.RecordReconcile("backup", "error", handled, time.Time{})
		return handled, err
	}
	purged, err := objectstore.PurgeQuarantine(ctx, s.objects,
		[]string{objectstore.BackupObjectPrefix}, now, log)
	handled += purged
	if err != nil {
		s.metrics.RecordReconcile("backup", "error", handled, time.Time{})
		return handled, err
	}
	s.metrics.RecordReconcile("backup", "ok", handled, now)
	return handled, nil
}

// ReconcileLoop 在启动时对账一次，之后按间隔对账，直到 ctx 结束。间隔为 0 时
// 只跑启动那一次；ReconcileEnabled 为假时连启动那一次也不跑（Z10）。
func (s *Service) ReconcileLoop(ctx context.Context, log *slog.Logger) {
	if log != nil {
		s.SetLogger(log)
	}
	if !s.reconcileEnabled {
		s.logger().Info("object reconcile disabled", slog.String("scope", "backup"))
		return
	}
	periodic.Run(ctx, s.reconcileInterval, func() { s.reconcileOnce(ctx, s.logger()) })
}

// reconcileOnce 跑一次对账；移动与清理日志已在底层记录，这里只记失败并等下一次重试。
func (s *Service) reconcileOnce(ctx context.Context, log *slog.Logger) {
	runCtx, cancel := context.WithTimeout(ctx, reconcileRunTimeout)
	defer cancel()
	if _, err := s.Reconcile(runCtx); err != nil {
		log.Error("reconcile orphan objects", slog.String("error", err.Error()))
	}
}
