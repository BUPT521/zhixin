package blobs

import (
	"context"
	"log/slog"
	"time"

	"github.com/BUPT521/zhixin/server/internal/metrics"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/periodic"
)

const (
	reconcilePageSize   = 1000
	reconcileRunTimeout = 10 * time.Minute
)

// SetObjectStore 注入附件字节所在的对象存储。对账只处理 objectstore.AttachmentObjectPrefix
// 下的对象，备份前缀由 backup 包自己负责。
func (s *Service) SetObjectStore(objects objectstore.Store) *Service {
	s.objects = objects
	return s
}

// SetReconcileInterval 设置附件遗留对象对账的周期，与配置项
// ZHIXIN_BACKUP_RECONCILE_INTERVAL 共用同一个值；设成 0 时只在启动时跑一次。
func (s *Service) SetReconcileInterval(d time.Duration) *Service {
	s.reconcileInterval = d
	return s
}

// SetReconcileEnabled 设置后台对账开关（含启动那一次），默认开启（Z10）。
func (s *Service) SetReconcileEnabled(on bool) *Service {
	s.reconcileEnabled = on
	return s
}

// SetAccountChecker 注入账号非空检查，避免空库或连错库时误移对象存储（Z10）。
func (s *Service) SetAccountChecker(fn func(context.Context) (bool, error)) *Service {
	s.hasAccounts = fn
	return s
}

// SetLogger 注入结构化日志出口，对账跳过、超限或隔离移动都会写日志。
func (s *Service) SetLogger(log *slog.Logger) *Service {
	if log != nil {
		s.log = log
	}
	return s
}

// SetMetrics 注入业务指标注册表；传 nil 时不导出指标。
func (s *Service) SetMetrics(m *metrics.Registry) *Service {
	s.metrics = m
	return s
}

func (s *Service) logger() *slog.Logger {
	if s.log != nil {
		return s.log
	}
	return slog.Default()
}

// Reconcile 清理 attachments/ 下没有索引行的遗留对象，返回本轮移入隔离区与清理
// 到期隔离对象的总数。
//
// 附件与备份共用同一个对象存储桶，但两类数据各属一个包：这里只列、只隔离、只
// 清理 attachments/ 前缀，backups/ 由 backup 包的对账负责。为防止空库、错库或
// 误配置导致整前缀删除（Z10）：
//  1. 开关关闭或没有注入对象存储时直接返回；
//  2. 账号表与 attachment 表均为空时跳过并记日志；
//  3. 超过宽限期的遗留对象先移到 quarantine/<日期>/<原键>，单次每前缀最多 100 个
//     且不超过列出对象的 5%，超出时只记日志等人工确认；
//  4. 隔离区满 7 天的附件对象在本轮顺带删除并写结构化日志。
func (s *Service) Reconcile(ctx context.Context) (int, error) {
	if !s.reconcileEnabled || s.objects == nil {
		s.metrics.RecordReconcile("attachment", "skipped", 0, time.Time{})
		return 0, nil
	}
	log := s.logger()
	if s.hasInstallMarker != nil {
		ok, err := s.hasInstallMarker(ctx)
		if err != nil {
			s.metrics.RecordReconcile("attachment", "error", 0, time.Time{})
			return 0, err
		}
		if !ok {
			log.Warn("skipping attachment reconcile: install marker missing")
			s.metrics.RecordReconcile("attachment", "skipped", 0, time.Time{})
			return 0, nil
		}
	}
	keys, err := s.store.ListAllKeys(ctx)
	if err != nil {
		s.metrics.RecordReconcile("attachment", "error", 0, time.Time{})
		return 0, err
	}
	if len(keys) == 0 {
		hasAccounts := false
		if s.hasAccounts != nil {
			hasAccounts, err = s.hasAccounts(ctx)
			if err != nil {
				s.metrics.RecordReconcile("attachment", "error", 0, time.Time{})
				return 0, err
			}
		}
		if !hasAccounts {
			log.Warn("skipping attachment reconcile: database is empty")
			s.metrics.RecordReconcile("attachment", "skipped", 0, time.Time{})
			return 0, nil
		}
	}
	now := s.now().UTC()
	cutoff := now.Add(-objectstore.ReconcileGrace)
	live := make(map[string]bool, len(keys))
	for _, key := range keys {
		live[key] = true
	}
	handled, err := objectstore.QuarantineOrphansPaged(ctx, s.objects, objectstore.AttachmentObjectPrefix,
		func(key string) bool { return live[key] }, cutoff, now, log, reconcilePageSize)
	if err != nil {
		s.metrics.RecordReconcile("attachment", "error", handled, time.Time{})
		return handled, err
	}
	purged, err := objectstore.PurgeQuarantine(ctx, s.objects,
		[]string{objectstore.AttachmentObjectPrefix}, now, log)
	handled += purged
	if err != nil {
		s.metrics.RecordReconcile("attachment", "error", handled, time.Time{})
		return handled, err
	}
	s.metrics.RecordReconcile("attachment", "ok", handled, now)
	return handled, nil
}

// ReconcileLoop 在启动时对账一次，之后按间隔对账，直到 ctx 结束。间隔为 0 时
// 只跑启动那一次；ReconcileEnabled 为假时连启动那一次也不跑（Z10）。
func (s *Service) ReconcileLoop(ctx context.Context, log *slog.Logger) {
	if log != nil {
		s.SetLogger(log)
	}
	if !s.reconcileEnabled {
		s.logger().Info("attachment reconcile disabled")
		return
	}
	periodic.Run(ctx, s.reconcileInterval, func() {
		runCtx, cancel := context.WithTimeout(ctx, reconcileRunTimeout)
		defer cancel()
		if _, err := s.Reconcile(runCtx); err != nil {
			s.logger().Error("reconcile orphan attachment objects", slog.String("error", err.Error()))
		}
	})
}
