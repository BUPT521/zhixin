package pg

import (
	"context"
	"errors"
	"fmt"
	"io"
	"time"

	"github.com/jackc/pgx/v5"
	"golang.org/x/sync/errgroup"

	"github.com/BUPT521/zhixin/server/internal/blobs"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/store/db"
)

// BlobStore 是 blobs.Store 的 PostgreSQL 实现，与 Store 共用连接池与对象存储。
//
// 单独一个类型而不是把方法挂在 Store 上，有两个原因。第一，Store 的
// DeleteUser 是 auth.Store 的语义（删账号行，附件靠外键级联），与 blobs.Store
// 的 DeleteUser（清附件字节与索引、保留账号）同名不同义。第二，备份的 Open
// 返回 (backup.Meta, io.ReadCloser, error)，附件的 Open 返回
// (io.ReadCloser, int64, error)，签名在同一个类型上无法共存。
type BlobStore struct {
	store *Store
}

// NewBlobStore 建立附件存储；它不访问网络，连通性由 Store 的 Ping 负责。
func NewBlobStore(store *Store) *BlobStore { return &BlobStore{store: store} }

// 装配处按这三个接口取用：Store 是附件读写与配额，RowPruner 是“索引行在而对象
// 缺失”的每日维护，ReservationStore 提供带代次的预留与条件回滚。
var (
	_ blobs.Store            = (*BlobStore)(nil)
	_ blobs.RowPruner        = (*BlobStore)(nil)
	_ blobs.ReservationStore = (*BlobStore)(nil)
	_ blobs.Presigner        = (*BlobStore)(nil)
)

// Stat 返回附件字节数。存在与否以对象存储为准；索引行由 Reserve 在上传时
// 一并写入，配额按索引求和。
func (b *BlobStore) Stat(ctx context.Context, userID, sha string) (int64, error) {
	info, err := b.store.objects.Stat(ctx, objectstore.AttachmentKey(userID, sha))
	if err != nil {
		return 0, mapObjectErr(err)
	}
	return info.Size, nil
}

// ExistsBatch 对已确认的对象只查询索引。写入对象后、确认索引前中断时，
// 首次查重按正式键核实并补记，不会将只有预留记录的附件当成已上传。
func (b *BlobStore) ExistsBatch(ctx context.Context, userID string, shas []string) ([]string, error) {
	if len(shas) == 0 {
		return []string{}, nil
	}
	rows, err := b.store.q.ExistingAttachments(ctx, db.ExistingAttachmentsParams{
		UserID: userID,
		Shas:   shas,
	})
	if err != nil {
		return nil, err
	}
	group, ctx := errgroup.WithContext(ctx)
	group.SetLimit(4)
	for i, row := range rows {
		if row.Ready {
			continue
		}
		group.Go(func() error {
			size, err := b.Stat(ctx, userID, row.Sha256)
			if errors.Is(err, blobs.ErrNotFound) {
				return nil
			}
			if err != nil || size != row.Size {
				return err
			}
			if err := b.markReady(ctx, userID, row.Sha256, size); err != nil {
				return err
			}
			rows[i].Ready = true
			return nil
		})
	}
	if err := group.Wait(); err != nil {
		return nil, err
	}
	found := make([]string, 0, len(rows))
	for _, row := range rows {
		if row.Ready {
			found = append(found, row.Sha256)
		}
	}
	return found, nil
}

func (b *BlobStore) Open(ctx context.Context, userID, sha string) (io.ReadCloser, int64, error) {
	rc, info, err := b.store.objects.Open(ctx, objectstore.AttachmentKey(userID, sha))
	if err != nil {
		return nil, 0, mapObjectErr(err)
	}
	return rc, info.Size, nil
}

// OpenRange reads an inclusive byte range [start, end] (end < 0 reads to EOF).
func (b *BlobStore) OpenRange(ctx context.Context, userID, sha string, start, end int64) (io.ReadCloser, int64, error) {
	rr, ok := b.store.objects.(objectstore.RangeReader)
	if !ok {
		return nil, 0, blobs.ErrNotFound
	}
	rc, info, err := rr.OpenRange(ctx, objectstore.AttachmentKey(userID, sha), start, end)
	if err != nil {
		return nil, 0, mapObjectErr(err)
	}
	return rc, info.Size, nil
}

// PresignGet 在本地签发附件的短时直连下载地址；底层对象存储不支持或未启用直连时返回 ok=false。
func (b *BlobStore) PresignGet(ctx context.Context, userID, sha string) (string, string, bool, error) {
	presigner, ok := b.store.objects.(objectstore.Presigner)
	if !ok {
		return "", "", false, nil
	}
	// OSS 不允许签名地址覆盖 Content-Type，保留对象写入时的响应类型。
	return presigner.PresignGet(ctx, objectstore.AttachmentKey(userID, sha), "")
}

// Save 完成对象写入后再确认索引，失败时由调用方回滚预留。
func (b *BlobStore) Save(ctx context.Context, userID, sha string, size int64, data io.Reader) error {
	if err := b.store.objects.Put(ctx, objectstore.AttachmentKey(userID, sha), data, objectstore.Info{
		Size:        size,
		ContentType: "application/octet-stream",
	}); err != nil {
		return err
	}
	return b.markReady(ctx, userID, sha, size)
}

func (b *BlobStore) markReady(ctx context.Context, userID, sha string, size int64) error {
	n, err := b.store.q.MarkAttachmentReady(ctx, db.MarkAttachmentReadyParams{UserID: userID, Sha256: sha, Size: size})
	if err == nil && n == 0 {
		return errors.New("pg: 附件预留已失效")
	}
	return err
}

// SaveVerifiedCopy 只接受服务端已经校验的私有副本，上传凭证不能改写此键。
func (b *BlobStore) SaveVerifiedCopy(ctx context.Context, userID, sha string, size int64, source string) error {
	if err := b.store.objects.Copy(ctx, source, objectstore.AttachmentKey(userID, sha)); err != nil {
		return err
	}
	return b.markReady(ctx, userID, sha, size)
}

// Reserve 在一个事务里锁住账号行，再求和与写入索引。
//
// 锁账号行是并发的关键：同一账号的两次上传在这里排队，后一个看到的已用量包含
// 前一个刚预留的字节，所以两个请求不会各自按旧的总量通过检查。同一 sha 已有
// 索引行时不重复计数，直接返回当前已用量。
func (b *BlobStore) Reserve(ctx context.Context, userID, sha string, size, limit int64) (int64, error) {
	used, _, err := b.ReserveWithGeneration(ctx, userID, sha, size, limit)
	return used, err
}

// ReserveWithGeneration 在一个事务里锁住账号行，新建或续期附件索引行，并返回
// 最新已用量与本次预留对应的单调递增代次。
func (b *BlobStore) ReserveWithGeneration(ctx context.Context, userID, sha string, size, limit int64) (int64, int64, error) {
	tx, err := b.store.pool.Begin(ctx)
	if err != nil {
		return 0, 0, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := b.store.q.WithTx(tx)

	if _, err := q.LockUser(ctx, userID); err != nil {
		if errors.Is(err, pgx.ErrNoRows) {
			return 0, 0, fmt.Errorf("pg: 账号 %s 不存在，无法预留附件配额", userID)
		}
		return 0, 0, err
	}

	gen, err := q.RenewAttachment(ctx, db.RenewAttachmentParams{UserID: userID, Sha256: sha})
	if err == nil {
		used, err := q.SumAttachmentBytes(ctx, userID)
		if err != nil {
			return 0, 0, err
		}
		if err := tx.Commit(ctx); err != nil {
			return 0, 0, err
		}
		return used, gen, nil
	}
	if !errors.Is(err, pgx.ErrNoRows) {
		return 0, 0, err
	}

	used, err := q.SumAttachmentBytes(ctx, userID)
	if err != nil {
		return 0, 0, err
	}
	if limit > 0 && used+size > limit {
		// 不提交：事务回滚，索引与已用量都没有变化。
		return used, 0, &blobs.StorageFullError{Used: used, Limit: limit}
	}
	gen, err = q.InsertAttachment(ctx, db.InsertAttachmentParams{
		UserID: userID,
		Sha256: sha,
		Size:   size,
	})
	if err != nil {
		return 0, 0, err
	}
	if err := tx.Commit(ctx); err != nil {
		return 0, 0, err
	}
	return used + size, gen, nil
}

// Release 撤销一次未携带代次的预留。字节已经在对象存储里时不删索引行；字节
// 确实不存在时在锁住账号行后删除索引行。并发上传路径应使用 ReserveWithGeneration
// 与 ReleaseGeneration。
func (b *BlobStore) Release(ctx context.Context, userID, sha string, _ int64) error {
	if _, err := b.store.objects.Stat(ctx, objectstore.AttachmentKey(userID, sha)); err == nil {
		return nil
	} else if !errors.Is(err, objectstore.ErrNotFound) {
		return err
	}
	tx, err := b.store.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := b.store.q.WithTx(tx)
	if _, err := q.LockUser(ctx, userID); err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return err
	}
	if _, err := q.DeleteAttachment(ctx, db.DeleteAttachmentParams{UserID: userID, Sha256: sha}); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

// ReleaseGeneration 撤销指定代次的预留。对象字节已存在或并发重传已推进代次时
// 保留索引行；只有在字节确实不存在且代次匹配时才删除。
func (b *BlobStore) ReleaseGeneration(ctx context.Context, userID, sha string, gen int64) error {
	if gen <= 0 {
		return fmt.Errorf("pg: 无效的附件预留代次 %d", gen)
	}
	if _, err := b.store.objects.Stat(ctx, objectstore.AttachmentKey(userID, sha)); err == nil {
		return nil
	} else if !errors.Is(err, objectstore.ErrNotFound) {
		return err
	}
	_, err := b.store.q.DeleteAttachmentByGeneration(ctx, db.DeleteAttachmentByGenerationParams{
		UserID:     userID,
		Sha256:     sha,
		Generation: gen,
	})
	return err
}

// Used 返回账号已用的附件总字节数；空账号是 0。
func (b *BlobStore) Used(ctx context.Context, userID string) (int64, error) {
	return b.store.q.SumAttachmentBytes(ctx, userID)
}

// ListAllKeys 返回全部附件索引行对应的对象键，供排查与测试使用；后台对账改用
// HasAnyKeys 与 FilterLiveKeys 分页按批核对，见 ADR-0037。
func (b *BlobStore) ListAllKeys(ctx context.Context) ([]string, error) {
	rows, err := b.store.q.ListAllAttachments(ctx)
	if err != nil {
		return nil, err
	}
	out := make([]string, 0, len(rows))
	for _, row := range rows {
		out = append(out, objectstore.AttachmentKey(row.UserID, row.Sha256))
	}
	return out, nil
}

// HasAnyKeys 报告 attachment 表是否至少存在一行，供后台对账在空库保护时使用。
func (b *BlobStore) HasAnyKeys(ctx context.Context) (bool, error) {
	return b.store.q.HasAnyAttachment(ctx)
}

// FilterLiveKeys 按页批量回查 attachment 主键 (user_id, sha256)，返回给定对象键中
// 仍存在对应索引行的集合；格式不符的键不发起查询且视为不存在。
func (b *BlobStore) FilterLiveKeys(ctx context.Context, keys []string) (map[string]bool, error) {
	out := make(map[string]bool)
	if len(keys) == 0 {
		return out, nil
	}
	userIDs := make([]string, 0, len(keys))
	shas := make([]string, 0, len(keys))
	for _, key := range keys {
		userID, sha, ok := objectstore.ParseAttachmentKey(key)
		if !ok {
			continue
		}
		userIDs = append(userIDs, userID)
		shas = append(shas, sha)
	}
	if len(userIDs) == 0 {
		return out, nil
	}
	rows, err := b.store.q.ExistingAttachmentsBatch(ctx, db.ExistingAttachmentsBatchParams{
		UserIds: userIDs,
		Shas:    shas,
	})
	if err != nil {
		return nil, err
	}
	for _, row := range rows {
		out[objectstore.AttachmentKey(row.UserID, row.Sha256)] = true
	}
	return out, nil
}

// DeleteUser 清掉账号的附件索引与对象存储里的字节，账号行本身不动。先删索引再
// 按前缀清字节：两步都幂等，中断之后重试即可收敛；任一步失败都原样返回。
func (b *BlobStore) DeleteUser(ctx context.Context, userID string) error {
	if err := b.store.q.DeleteAttachments(ctx, userID); err != nil {
		return err
	}
	if err := b.store.objects.RemovePrefix(ctx, objectstore.AttachmentPrefix(userID)); err != nil {
		return err
	}
	return b.store.objects.RemovePrefix(ctx, objectstore.UserUploadStagingPrefix(userID))
}

func mapObjectErr(err error) error {
	if errors.Is(err, objectstore.ErrNotFound) {
		return blobs.ErrNotFound
	}
	return err
}

// StaleAttachmentRows 领取上次核对或预留早于 before 的附件索引行，最多 limit 条，供每日
// 维护核对“索引行在、对象存储里没有字节”的行（blobs.Service.PruneMissingRows）。
func (b *BlobStore) StaleAttachmentRows(ctx context.Context, before time.Time, limit int) ([]blobs.AttachmentRow, error) {
	at, err := pgTime(before)
	if err != nil {
		return nil, err
	}
	rows, err := b.store.q.StaleAttachmentRows(ctx, db.StaleAttachmentRowsParams{
		Before:   at,
		RowLimit: int32(limit),
	})
	if err != nil {
		return nil, err
	}
	out := make([]blobs.AttachmentRow, 0, len(rows))
	for _, row := range rows {
		out = append(out, blobs.AttachmentRow{UserID: row.UserID, SHA256: row.Sha256, ProbeAt: row.ProbeAt.Time})
	}
	return out, nil
}

// DropAttachmentRow 在并发重传或其他实例已接手核对时保留索引。
func (b *BlobStore) DropAttachmentRow(ctx context.Context, row blobs.AttachmentRow) (bool, error) {
	at, err := pgTime(row.ProbeAt)
	if err != nil {
		return false, err
	}
	n, err := b.store.q.DropProbedAttachment(ctx, db.DropProbedAttachmentParams{UserID: row.UserID, Sha256: row.SHA256, ProbeAt: at})
	return n > 0, err
}
