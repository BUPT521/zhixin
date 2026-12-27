package server

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net/http"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/backup"
	"github.com/BUPT521/zhixin/server/internal/blobs"
	"github.com/BUPT521/zhixin/server/internal/cloudpurge"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

// 备份和附件使用同一个上传管理器、临时空间预算及每日传输额度。
type fileServices struct {
	backups     *backup.Service
	attachments *blobs.Service
	uploads     *blobs.UploadManager
	handler     *blobs.Handler
	limits      transferConfig
}

func (a *assembly) files(setup bool) (*fileServices, error) {
	cfg, st := a.cfg, a.stores
	backups := backup.NewService(st.Backups, st.Objects, cfg.MaxBackupBytes, cfg.BackupsKept, ClientSchemaVersion)
	backups.SetReconcileInterval(cfg.BackupReconcileInterval)
	backups.SetReconcileEnabled(cfg.ReconcileEnabled)
	backups.SetLogger(a.log)
	backups.SetMetrics(st.Metrics)
	attachments := blobs.NewService(st.Blobs, cfg.MaxAttachmentBytes).
		SetAccountBytes(cfg.MaxAccountAttachmentBytes).
		SetObjectStore(st.Objects).
		SetReconcileInterval(cfg.BackupReconcileInterval).
		SetReconcileEnabled(cfg.ReconcileEnabled).
		SetMetrics(st.Metrics)

	// 两个前缀对账前都要核对账号和建库标记，防止误用空库时移动原件。
	if checker, ok := st.Auth.(interface {
		HasAnyUser(context.Context) (bool, error)
	}); ok {
		backups.SetAccountChecker(checker.HasAnyUser)
		attachments.SetAccountChecker(checker.HasAnyUser)
	}
	if marker, ok := st.Auth.(interface {
		HasInstallMarker(context.Context) (bool, error)
	}); ok {
		backups.SetInstallMarkerChecker(marker.HasInstallMarker)
		attachments.SetInstallMarkerChecker(marker.HasInstallMarker)
	}

	limits := transferConfig{
		stats:      newTransferStats(),
		upload:     dailyTransferLimit{"upload", cfg.TransferUploadBytes, cfg.TransferUploadGlobalBytes},
		download:   dailyTransferLimit{"download", cfg.TransferDownloadBytes, cfg.TransferDownloadGlobalBytes},
		PerAccount: cfg.TransferPerAccount, PerIP: cfg.TransferPerIP, Global: cfg.TransferGlobal, RateLimitKeys: cfg.RateLimitKeys,
	}
	uploads := blobs.NewUploadManager(st.Blobs, attachments, cfg.UploadTempBudgetBytes, a.log)
	uploads.SetBackups(backups)
	handler := blobs.NewHandler(st.Blobs, attachments, a.log)
	handler.SetTransferObserver(limits.stats.recordEvent)
	handler.SetUploads(uploads)
	if presigner, ok := st.Blobs.(blobs.Presigner); ok && cfg.S3.PublicEndpoint != "" {
		handler.SetDirectDownload(presigner, limits.download.direct(st.Transfers))
	}
	if cfg.S3.DirectUpload {
		signer, ok := st.Objects.(objectstore.UploadSigner)
		if !ok {
			return nil, errors.New("direct upload requires object store signing support")
		}
		uploads.SetDirectUpload(signer, limits.upload.direct(st.Transfers))
	}
	if !setup {
		// 票据恢复不持有文件句柄，先完成它再打开续传文件。
		if err := handler.RestoreTickets(cfg.UploadSessionDir); err != nil {
			return nil, fmt.Errorf("restore download tickets: %w", err)
		}
		if err := uploads.Restore(cfg.UploadSessionDir); err != nil {
			return nil, fmt.Errorf("restore upload sessions: %w", err)
		}
	}
	return &fileServices{backups: backups, attachments: attachments, uploads: uploads, handler: handler, limits: limits}, nil
}

// 清空云端、用户注销和管理员注销都先终止对应账号的续传与票据。
// 若暂存数据清理失败，保留持久数据，允许重试。
func (f *fileServices) purgeTransfers(userID string) error {
	if err := f.uploads.PurgeUser(userID); err != nil {
		return err
	}
	f.handler.PurgeTickets(userID)
	return nil
}

func (f *fileServices) accountDeleter(next auth.AccountDeleter) auth.AccountDeleter {
	return func(ctx context.Context, userID string) error {
		if err := f.purgeTransfers(userID); err != nil {
			return err
		}
		if next == nil {
			return nil
		}
		return next(ctx, userID)
	}
}

func (f *fileServices) purgeHandler(st Stores, syncService *syncsvc.Service, log *slog.Logger) http.HandlerFunc {
	service := cloudpurge.New(st.Backups, syncService, st.Blobs, st.Objects)
	handler := cloudpurge.NewHandler(service, log)
	return func(w http.ResponseWriter, r *http.Request) {
		userID := auth.MustPrincipal(r.Context()).UserID
		if err := f.purgeTransfers(userID); err != nil {
			httpx.WriteInternal(w, r, log, err)
			return
		}
		handler.Purge(w, r)
	}
}
