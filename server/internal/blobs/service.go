package blobs

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"time"

	"github.com/BUPT521/zhixin/server/internal/metrics"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

const releaseTimeout = 5 * time.Second

// 清理“索引行在、对象存储里没有字节”的附件行时用到的边界。
const (
	// pruneRowGrace 是索引行要超过多久才核对对象：上传在两步写之间的那一小段
	// 窗口里，索引行先于字节出现是正常的。
	pruneRowGrace = time.Hour
	// pruneRowBatch 是每轮检查的行数上限。
	pruneRowBatch = 100
	// pruneRowMinSample 是允许自动删除的最小样本：行数太少时按比例判断会失真，
	// 只记日志留给人核对。
	pruneRowMinSample = 20
	// pruneRowMaxMissingShare 是允许删除的缺失比例上限（5%）：超过说明对象存储
	// 指错了桶或者库连错了，本轮一行都不删。
	pruneRowMaxMissingShare = 20
)

// Service owns the attachment rules that are not HTTP-level: the per-account
// total limit and account scoping. The handler deals with HTTP, the content hash
// and the single-object size limit (checked while spooling); the store keeps
// bytes and the quota index.
type Service struct {
	store        Store
	maxBytes     int64
	accountBytes int64
	// hasInstallMarker 核对库里的建库标记，避免在错连的库上删行；没有注入时
	// 不做这项核对。
	hasInstallMarker func(context.Context) (bool, error)
	// objects 是附件字节所在的对象存储，后台对账用它列出 attachments/ 下的对象；
	// 没有注入时跳过对象对账。
	objects objectstore.Store
	// reconcileInterval 是附件遗留对象对账的周期；0 表示只在启动时跑一次。
	reconcileInterval time.Duration
	// reconcileEnabled 控制对账是否启用（含启动时那一次）。
	reconcileEnabled bool
	// hasAccounts 判断库里是否至少存在一个账号，用于防止空库误删对象存储（Z10）。
	hasAccounts func(context.Context) (bool, error)
	now         func() time.Time
	log         *slog.Logger
	metrics     *metrics.Registry
}

// NewService 组装附件服务。maxBytes 管单个附件；账号总量上限用
// SetAccountBytes 设置，对应 ZHIXIN_MAX_ACCOUNT_ATTACHMENT_BYTES。
func NewService(store Store, maxBytes int64) *Service {
	return &Service{
		store:            store,
		maxBytes:         maxBytes,
		reconcileEnabled: true,
		now:              time.Now,
		log:              slog.Default(),
	}
}

// SetInstallMarkerChecker 注入建库标记检查，避免在未写入标记的空库或错库上删行。
func (s *Service) SetInstallMarkerChecker(fn func(context.Context) (bool, error)) *Service {
	s.hasInstallMarker = fn
	return s
}

// SetAccountBytes 设置一个账号全部附件的总量上限；limit 小于等于 0 表示不设
// 上限。单独一个 setter 而不是构造参数，是为了让装配顺序不影响已有调用方：
// server.New 必须调用它，否则账号总量不受限制。
func (s *Service) SetAccountBytes(limit int64) *Service {
	s.accountBytes = limit
	return s
}

func (s *Service) MaxBytes() int64 { return s.maxBytes }

// Put stores one attachment after the caller has verified the content hash and
// the single-object size limit (SpoolVerified enforces it before the body is
// handed over).
//
// 顺序是先预留配额再写字节：并发上传按预留后的总量判断，后到的一个拿到
// 413 storage_full，而不是两个都按旧的已用量通过检查、一起把账号写超。保存
// 失败时回滚预留，配额与索引不会留下一次没写成功的上传。
func (s *Service) Put(ctx context.Context, userID, sha string, size int64, data io.Reader) error {
	return s.commit(ctx, userID, sha, size, func() error {
		return s.store.Save(ctx, userID, sha, size, data)
	})
}

func (s *Service) commit(ctx context.Context, userID, sha string, size int64, save func() error) error {
	unlock, err := objectstore.LockKey(ctx, objectstore.AttachmentKey(userID, sha))
	if err != nil {
		return err
	}
	defer unlock()
	if rs, ok := s.store.(ReservationStore); ok {
		_, gen, err := rs.ReserveWithGeneration(ctx, userID, sha, size, s.accountBytes)
		if err != nil {
			return err
		}
		if err := save(); err != nil {
			// 客户端断开时请求上下文已取消，回滚预留必须脱离请求生命周期并设独立超时，
			// 按本次预留代次条件删除，避免并发重传已推进代次时误删新预留的索引行。
			releaseCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), releaseTimeout)
			defer cancel()
			if releaseErr := rs.ReleaseGeneration(releaseCtx, userID, sha, gen); releaseErr != nil {
				return errors.Join(err, fmt.Errorf("blobs: 回滚附件配额失败: %w", releaseErr))
			}
			return err
		}
		return nil
	}
	if _, err := s.store.Reserve(ctx, userID, sha, size, s.accountBytes); err != nil {
		return err
	}
	if err := save(); err != nil {
		// 客户端断开时请求上下文已取消，回滚预留必须脱离请求生命周期并设独立超时，
		// 避免 Stat/DeleteAttachment 被取消导致索引行与配额永久残留。
		releaseCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), releaseTimeout)
		defer cancel()
		if releaseErr := s.store.Release(releaseCtx, userID, sha, size); releaseErr != nil {
			// 回滚也失败时把两个错误一起上报：调用方看到 500，日志里能看出
			// 配额可能多算了一点，由下一次上传或清理收敛。
			return errors.Join(err, fmt.Errorf("blobs: 回滚附件配额失败: %w", releaseErr))
		}
		return err
	}
	return nil
}

// PruneMissingRows 删除“索引行在、对象存储里没有字节”的附件行，返回删除的条数。
//
// 写入顺序是先预留索引行再写字节：进程在两步之间退出，或者回滚时查对象也失败，
// 会留下这种行。未确认的索引不会阻止客户端补传，但仍占配额，这里核对并释放。
//
// 防误删：对象存储回的不是“确定没有”而是暂时性错误时一行都不动，下一轮再试；
// 错连的库或指错的桶会让绝大部分行都没有字节，所以本轮检查的行数少于
// pruneRowMinSample、或者缺失比例超过 5% 时只记日志、等人核对。
func (s *Service) PruneMissingRows(ctx context.Context, log *slog.Logger) (int, error) {
	pruner, ok := s.store.(RowPruner)
	if !ok {
		return 0, nil
	}
	if err := ctx.Err(); err != nil {
		return 0, err
	}
	if log == nil {
		log = slog.Default()
	}
	if s.hasInstallMarker != nil {
		present, err := s.hasInstallMarker(ctx)
		if err != nil {
			return 0, err
		}
		if !present {
			log.Warn("skipping attachment row prune: install marker missing")
			return 0, nil
		}
	}
	now := s.now
	if now == nil {
		now = time.Now
	}
	before := now().UTC().Add(-pruneRowGrace)
	rows, err := pruner.StaleAttachmentRows(ctx, before, pruneRowBatch)
	if err != nil {
		return 0, err
	}
	missing := make([]AttachmentRow, 0, len(rows))
	for _, row := range rows {
		if err := ctx.Err(); err != nil {
			return 0, err
		}
		_, err := s.store.Stat(ctx, row.UserID, row.SHA256)
		switch {
		case err == nil:
		case errors.Is(err, ErrNotFound):
			missing = append(missing, row)
		default:
			// 对象存储暂时不可用：这一轮不判断，也不删任何行。
			return 0, err
		}
	}
	if err := ctx.Err(); err != nil {
		return 0, err
	}
	if len(missing) == 0 {
		return 0, nil
	}
	if len(rows) < pruneRowMinSample || len(missing)*pruneRowMaxMissingShare > len(rows) {
		log.Warn("skipping attachment row prune: too many rows without bytes",
			slog.Int("checked", len(rows)), slog.Int("missing", len(missing)))
		return 0, nil
	}
	dropped := 0
	for _, row := range missing {
		if err := ctx.Err(); err != nil {
			return dropped, err
		}
		deleted, err := pruner.DropAttachmentRow(ctx, row)
		if err != nil {
			if cancelErr := ctx.Err(); cancelErr != nil {
				return dropped, cancelErr
			}
			log.Error("drop attachment row",
				slog.String("user_id", row.UserID), slog.String("sha256", row.SHA256),
				slog.String("error", err.Error()))
			continue
		}
		if deleted {
			dropped++
		}
	}
	if dropped > 0 {
		log.Info("pruned attachment rows without bytes", slog.Int("rows", dropped))
	}
	return dropped, ctx.Err()
}
