package syncsvc

import (
	"context"
	"errors"
	"log/slog"
	"strings"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/periodic"
)

// Service 承担 Sync v2 同步校验、分页上限、重基线以及未引用附件定期清理。
type Service struct {
	store               Store
	events              eventHub
	syncProtocolVersion int
	clientSchemaVersion int
	maxPullBytes        int64
	attachmentGrace     time.Duration
	now                 func() time.Time
	log                 *slog.Logger
}

func NewService(store Store, syncProtocolVersion, clientSchemaVersion int) *Service {
	return &Service{
		store:               store,
		syncProtocolVersion: syncProtocolVersion,
		clientSchemaVersion: clientSchemaVersion,
		maxPullBytes:        DefaultPullBytes,
		attachmentGrace:     DefaultAttachmentGrace,
		now:                 time.Now,
		log:                 slog.Default(),
	}
}

func (s *Service) SetMaxPullBytes(n int64) *Service {
	if n > 0 {
		s.maxPullBytes = min(max(n, int64(MaxRowBytes+512)), int64(MaxPullBytes))
	}
	return s
}

func (s *Service) SetAttachmentGrace(d time.Duration) *Service {
	if d > 0 {
		s.attachmentGrace = d
	}
	return s
}

func (s *Service) SetLogger(log *slog.Logger) *Service {
	if log != nil {
		s.log = log
	}
	return s
}

func (s *Service) SetClock(fn func() time.Time) *Service {
	if fn != nil {
		s.now = fn
	}
	return s
}

func (s *Service) SyncProtocolVersion() int { return s.syncProtocolVersion }
func (s *Service) ClientSchemaVersion() int { return s.clientSchemaVersion }
func (s *Service) CheckSchemaVersion(version int) error {
	if version <= 0 || version != s.clientSchemaVersion {
		return ErrSchemaMismatch
	}
	return nil
}

func (s *Service) State(ctx context.Context, userID string) (State, error) {
	return s.store.State(ctx, userID)
}

func (s *Service) Push(ctx context.Context, userID string, clientGen int64, rawRows []api.SyncRowInput, deviceID string) (PushResult, error) {
	if clientGen < 0 || len(rawRows) == 0 || len(rawRows) > MaxPushRows {
		return PushResult{}, ErrInvalid
	}
	rows, err := validateBatch(rawRows, MaxPushBytes, s.now())
	if err != nil {
		return PushResult{}, err
	}
	result, err := s.store.Push(ctx, userID, clientGen, rows, deviceID)
	if err == nil {
		for _, row := range result.Results {
			if row.Applied {
				s.events.notify(userID)
				break
			}
		}
	}
	return result, err
}

func (s *Service) Pull(ctx context.Context, userID string, afterSeq, clientGen *int64, limit *int) (PullPage, error) {
	pos := int64(0)
	if afterSeq != nil {
		pos = *afterSeq
	}
	gen := int64(0)
	if clientGen != nil {
		gen = *clientGen
	}
	pageSize := DefaultPull
	if limit != nil {
		pageSize = *limit
	}
	if pos < 0 || gen < 0 || pageSize < 1 || pageSize > MaxPull {
		return PullPage{}, ErrInvalid
	}
	return s.store.PullPage(ctx, userID, pos, gen, pageSize, s.maxPullBytes)
}

func (s *Service) Rebaseline(ctx context.Context, userID string, expected State, rawRows []api.SyncRowInput, deviceID string) (RebaselineResult, error) {
	if expected.Generation < 1 || expected.Head < 0 || rawRows == nil || len(rawRows) > MaxRebaselineRows {
		return RebaselineResult{}, ErrInvalid
	}
	rows, err := validateBatch(rawRows, MaxRebaselineBytes, s.now())
	if err != nil {
		return RebaselineResult{}, err
	}
	result, err := s.store.Rebaseline(ctx, userID, expected, rows, deviceID)
	if err == nil {
		s.events.notify(userID)
	}
	return result, err
}

// RebaselineStart 在账号锁内核对世代与头游标后建立暂存会话，有效期一小时。
func (s *Service) RebaselineStart(ctx context.Context, userID string, expected State) (RebaselineSession, error) {
	if expected.Generation < 1 || expected.Head < 0 {
		return RebaselineSession{}, ErrInvalid
	}
	session, err := s.store.RebaselineStart(ctx, userID, expected, s.now().UTC().Add(RebaselineSessionTTL))
	if err != nil {
		return session, err
	}
	session.MaxRows = MaxRebaselineRows
	session.MaxBytes = MaxRebaselineBytes
	return session, nil
}

// RebaselineChunk 校验单块大小后追加到暂存表；累计上限由存储层在同一事务内核对。
func (s *Service) RebaselineChunk(ctx context.Context, userID, sessionID string, rawRows []api.SyncRowInput) (RebaselineChunk, error) {
	if strings.TrimSpace(sessionID) == "" || len(rawRows) == 0 {
		return RebaselineChunk{}, ErrInvalid
	}
	if len(rawRows) > MaxRebaselineChunkRows {
		return RebaselineChunk{}, ErrRebaselineChunkTooLarge
	}
	now := s.now()
	rows, err := validateBatch(rawRows, MaxRebaselineChunkBytes, now)
	if errors.Is(err, ErrPushTooLarge) {
		return RebaselineChunk{}, ErrRebaselineChunkTooLarge
	}
	if err != nil {
		return RebaselineChunk{}, err
	}
	return s.store.RebaselineChunk(ctx, userID, sessionID, rows, now)
}

// RebaselineCommit 在单个事务内重新核对会话记下的世代与头游标，然后原子替换基线。
func (s *Service) RebaselineCommit(ctx context.Context, userID, sessionID, deviceID string) (RebaselineResult, error) {
	if strings.TrimSpace(sessionID) == "" {
		return RebaselineResult{}, ErrInvalid
	}
	result, err := s.store.RebaselineCommit(ctx, userID, sessionID, deviceID, s.now())
	if err == nil {
		s.events.notify(userID)
	}
	return result, err
}

// DeleteExpiredRebaselineSessions 清理过期的暂存会话，暂存行随外键级联删除。
func (s *Service) DeleteExpiredRebaselineSessions(ctx context.Context) (int64, error) {
	return s.store.DeleteExpiredRebaselineSessions(ctx, s.now().UTC())
}

func validateBatch(rawRows []api.SyncRowInput, maxBatchBytes int64, now time.Time) ([]RowInput, error) {
	rows := make([]RowInput, len(rawRows))
	var total int64
	for i, raw := range rawRows {
		parsed, err := validateRowInputAt(raw, now)
		if err != nil {
			return nil, err
		}
		total += rowInputBytes(raw, parsed)
		if total > maxBatchBytes {
			return nil, ErrPushTooLarge
		}
		rows[i] = parsed
	}
	return rows, nil
}

// rowInputBytes 直接按字段与 RFC3339Nano 时间戳长度计算单行输入字节数，避免为校验批体积重做 json.Marshal。
func rowInputBytes(raw api.SyncRowInput, parsed RowInput) int64 {
	const (
		baseOverhead    = int64(len(`{"row_id":"","table_name":"","updated_at":""}`))
		deletedOverhead = int64(len(`,"deleted_at":""`))
		payloadOverhead = int64(len(`,"payload":`))
	)
	var tsBuf [64]byte
	n := baseOverhead + int64(len(raw.RowId)) + int64(len(parsed.TableName))
	n += int64(len(raw.UpdatedAt.AppendFormat(tsBuf[:0], time.RFC3339Nano)))
	if raw.DeletedAt != nil {
		n += deletedOverhead + int64(len(raw.DeletedAt.AppendFormat(tsBuf[:0], time.RFC3339Nano)))
	}
	if parsed.Payload != nil {
		n += payloadOverhead + int64(len(parsed.Payload))
	} else if raw.Payload != nil {
		n += payloadOverhead + int64(len(*raw.Payload))
	}
	return n
}

func (s *Service) TouchDevice(ctx context.Context, userID, deviceID string, position, generation int64, schemaVersion int) error {
	deviceID, ok := ValidateDeviceID(&deviceID)
	if !ok {
		return ErrInvalid
	}
	if position < 0 {
		position = 0
	}
	if schemaVersion != s.clientSchemaVersion || generation < 0 || (position > 0 && generation == 0) {
		return ErrInvalid
	}
	return s.store.TouchDevice(ctx, userID, deviceID, position, generation, schemaVersion)
}

func (s *Service) Devices(ctx context.Context, userID string) ([]Device, error) {
	return s.store.Devices(ctx, userID, deviceListLimit)
}

func (s *Service) RenameDevice(ctx context.Context, userID, deviceID, alias string) (Device, error) {
	deviceID, ok := ValidateDeviceID(&deviceID)
	if !ok {
		return Device{}, ErrInvalid
	}
	cleaned, ok := ValidateAlias(alias)
	if !ok {
		return Device{}, ErrInvalid
	}
	return s.store.RenameDevice(ctx, userID, deviceID, cleaned)
}

func (s *Service) Reset(ctx context.Context, userID string) error {
	if err := s.store.Reset(ctx, userID); err != nil {
		return err
	}
	s.events.notify(userID)
	return nil
}

// ReclaimExpiredOrphans 跨账号分批回收创建时间超过宽限期且未在任何活跃 sync_row 中被引用的附件。
// 单轮最多扫描 maxBatches 批；遇到整批均无法回收或上下文结束时立即停止，避免空转。
func (s *Service) ReclaimExpiredOrphans(ctx context.Context) (int, error) {
	cutoff := s.now().UTC().Add(-s.attachmentGrace)
	const (
		batchLimit = 500
		maxBatches = 20
	)
	total := 0
	failed := make(map[string]bool)
	for range maxBatches {
		if err := ctx.Err(); err != nil {
			return total, err
		}
		items, err := s.store.UnreferencedAttachmentsBefore(ctx, cutoff, batchLimit)
		if err != nil {
			return total, err
		}
		if len(items) == 0 {
			break
		}
		batchReclaimed := 0
		for _, item := range items {
			if err := ctx.Err(); err != nil {
				return total, err
			}
			key := item.UserID + "\x00" + item.SHA256
			if failed[key] {
				continue
			}
			if err := s.store.ReclaimUnreferencedAttachment(ctx, item.UserID, item.SHA256, cutoff); err != nil {
				if canceled := ctx.Err(); canceled != nil {
					return total, canceled
				}
				failed[key] = true
				s.log.Warn("cannot reclaim unreferenced attachment",
					slog.String("user_id", item.UserID),
					slog.String("sha256", item.SHA256),
					slog.String("error", err.Error()),
				)
				continue
			}
			batchReclaimed++
			total++
		}
		if len(items) < batchLimit || batchReclaimed == 0 {
			break
		}
	}
	// 最后一项处理期间也可能取消，此时不会再进入下一轮检查。
	return total, ctx.Err()
}

// PruneLoop 每天清理超出宽限期的未引用云端附件与过期的重基线暂存会话。
func (s *Service) PruneLoop(ctx context.Context, log *slog.Logger) {
	prune := func() {
		if devices, ok := s.store.(interface{ PruneInactiveSyncDevices(context.Context) error }); ok {
			if err := devices.PruneInactiveSyncDevices(ctx); err != nil {
				log.Error("prune inactive devices", slog.String("error", err.Error()))
			}
		}
		if removed, err := s.DeleteExpiredRebaselineSessions(ctx); err != nil {
			log.Error("delete expired rebaseline sessions", slog.String("error", err.Error()))
		} else if removed > 0 {
			log.Info("deleted expired rebaseline sessions", slog.Int64("sessions", removed))
		}
		reclaimed, err := s.ReclaimExpiredOrphans(ctx)
		if err != nil {
			log.Error("reclaim expired sync attachments", slog.String("error", err.Error()))
		} else if reclaimed > 0 {
			log.Info("reclaimed expired sync attachments", slog.Int("attachments", reclaimed))
		}
	}
	periodic.Run(ctx, 24*time.Hour, prune)
}
