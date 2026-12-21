package pg

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/BUPT521/zhixin/server/internal/backup"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/store/db"
)

// Put 先落字节再写元数据；写完按 keep 裁掉更旧的备份并删掉它们的字节。
//
// 顺序是有意的：元数据在字节之后写，进程在中间退出时只会留下没有元数据的孤儿
// 对象，不会出现“列表里有、下载失败”的记录。
func (s *Store) Put(ctx context.Context, userID string, m backup.Meta, data io.Reader, keep int) error {
	if keep < 1 {
		return backup.ErrKeep
	}
	// 时间在写字节之前校验：零值直接报错，不留没有元数据的孤儿对象。
	createdAt, err := pgTime(m.CreatedAt)
	if err != nil {
		return err
	}
	if err := s.objects.Put(ctx, objectstore.BackupKey(userID, m.ID), data, objectstore.Info{
		Size:        m.Size,
		ContentType: "application/zip",
	}); err != nil {
		return err
	}
	if err := s.q.InsertBackup(ctx, db.InsertBackupParams{
		ID:            m.ID,
		UserID:        userID,
		Sha256:        m.SHA256,
		Size:          m.Size,
		SchemaVersion: int32(m.SchemaVersion),
		DeviceName:    m.DeviceName,
		CreatedAt:     createdAt,
	}); err != nil {
		// 元数据写入失败时脱离已取消的请求 ctx 清理孤儿字节，避免客户端断连留下残留对象。
		cleanupCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 10*time.Second)
		defer cancel()
		if rmErr := s.objects.Remove(cleanupCtx, objectstore.BackupKey(userID, m.ID)); rmErr != nil {
			s.log.Warn("remove orphan backup object after metadata insert failure",
				slog.String("user_id", userID), slog.String("backup_id", m.ID), slog.String("error", rmErr.Error()))
		}
		return err
	}
	stale, err := s.q.TrimBackups(ctx, db.TrimBackupsParams{
		UserID: userID,
		Keep:   int32(keep),
	})
	if err != nil {
		// 新备份已提交，保留裁剪失败不应返回 500 诱导客户端重传。
		s.log.Warn("trim old backups after upload",
			slog.String("user_id", userID), slog.String("backup_id", m.ID), slog.String("error", err.Error()))
		return nil
	}
	for _, id := range stale {
		if rmErr := s.objects.Remove(ctx, objectstore.BackupKey(userID, id)); rmErr != nil {
			s.log.Warn("remove trimmed backup object",
				slog.String("user_id", userID), slog.String("backup_id", id), slog.String("error", rmErr.Error()))
		}
	}
	return nil
}

// List 按从新到旧返回元数据。
func (s *Store) List(ctx context.Context, userID string) ([]backup.Meta, error) {
	rows, err := s.q.ListBackups(ctx, userID)
	if err != nil {
		return nil, err
	}
	out := make([]backup.Meta, 0, len(rows))
	for _, row := range rows {
		out = append(out, backup.Meta{
			ID:            row.ID,
			SHA256:        row.Sha256,
			Size:          row.Size,
			SchemaVersion: int(row.SchemaVersion),
			DeviceName:    row.DeviceName,
			CreatedAt:     row.CreatedAt.Time,
		})
	}
	return out, nil
}

// ListAllKeys 返回全部备份元数据对应的对象键，供排查与测试使用；后台对账改用
// HasAnyKeys 与 FilterLiveKeys 分页按批核对，见 ADR-0037。
func (s *Store) ListAllKeys(ctx context.Context) ([]string, error) {
	rows, err := s.q.ListAllBackups(ctx)
	if err != nil {
		return nil, err
	}
	out := make([]string, 0, len(rows))
	for _, row := range rows {
		out = append(out, objectstore.BackupKey(row.UserID, row.ID))
	}
	return out, nil
}

// HasAnyKeys 报告 backup 表是否至少存在一行，供后台对账在空库保护时使用。
func (s *Store) HasAnyKeys(ctx context.Context) (bool, error) {
	return s.q.HasAnyBackup(ctx)
}

// FilterLiveKeys 按页批量回查 backup 主键，返回给定对象键中仍存在对应元数据行的
// 集合；同时核对 user_id 与 id，避免跨账号同 id 的假阳性。
func (s *Store) FilterLiveKeys(ctx context.Context, keys []string) (map[string]bool, error) {
	out := make(map[string]bool)
	if len(keys) == 0 {
		return out, nil
	}
	ids := make([]string, 0, len(keys))
	seen := make(map[string]struct{}, len(keys))
	wanted := make(map[string]struct{}, len(keys))
	for _, key := range keys {
		userID, id, ok := objectstore.ParseBackupKey(key)
		if !ok {
			continue
		}
		wanted[objectstore.BackupKey(userID, id)] = struct{}{}
		if _, dup := seen[id]; !dup {
			seen[id] = struct{}{}
			ids = append(ids, id)
		}
	}
	if len(ids) == 0 {
		return out, nil
	}
	rows, err := s.q.ExistingBackupsByID(ctx, ids)
	if err != nil {
		return nil, err
	}
	for _, row := range rows {
		key := objectstore.BackupKey(row.UserID, row.ID)
		if _, ok := wanted[key]; ok {
			out[key] = true
		}
	}
	return out, nil
}

// Open 返回元数据与字节流。
func (s *Store) Open(ctx context.Context, userID, id string) (backup.Meta, io.ReadCloser, error) {
	row, err := s.q.BackupByID(ctx, db.BackupByIDParams{UserID: userID, ID: id})
	if errors.Is(err, pgx.ErrNoRows) {
		return backup.Meta{}, nil, backup.ErrNotFound
	}
	if err != nil {
		return backup.Meta{}, nil, err
	}
	rc, _, err := s.objects.Open(ctx, objectstore.BackupKey(userID, id))
	if err != nil {
		return backup.Meta{}, nil, err
	}
	return backup.Meta{
		ID:            row.ID,
		SHA256:        row.Sha256,
		Size:          row.Size,
		SchemaVersion: int(row.SchemaVersion),
		DeviceName:    row.DeviceName,
		CreatedAt:     row.CreatedAt.Time,
	}, rc, nil
}

// Delete 删掉当前账号的一份备份：先按 (user_id, id) 删元数据，删到一行才删除
// 对象键。
//
// 顺序有意与 Put 相反：先确认这行属于该账号，再去碰对象存储。0 行直接返回
// ErrNotFound，不按 id 拼键删字节——客户端猜出来的 id（哪怕形状像
// ../u2/<id>）也就没有机会删到别的账号。删元数据成功而删字节失败时，这次的
// 调用返回错误，遗留的对象由 DeleteAll 的前缀清理兜住。
func (s *Store) Delete(ctx context.Context, userID, id string) error {
	deleted, err := s.q.DeleteBackup(ctx, db.DeleteBackupParams{UserID: userID, ID: id})
	if err != nil {
		return err
	}
	if deleted == 0 {
		return backup.ErrNotFound
	}
	return s.objects.Remove(ctx, objectstore.BackupKey(userID, id))
}

// DeleteAll 清空一个账号的全部备份：先按账号列出备份、逐个删除对象键，再删
// 数据库行，最后按 backups/<账号>/ 前缀再清一次遗留对象。
//
// 前两步沿用 Delete 的键规则（键由 userID 与备份 id 拼出），第三步的前缀同样
// 带上账号，所以只清这个账号的目录，别的账号不受影响。最后一步兜住“元数据已
// 删、字节还在”的孤儿对象：Delete 删完元数据之后删字节失败、或 Put 写完字节
// 还没写元数据就退出，重试 DeleteAll 时会在这里收敛。
func (s *Store) DeleteAll(ctx context.Context, userID string) error {
	rows, err := s.q.ListBackups(ctx, userID)
	if err != nil {
		return err
	}
	for _, row := range rows {
		if err := s.objects.Remove(ctx, objectstore.BackupKey(userID, row.ID)); err != nil {
			return err
		}
	}
	if err := s.q.DeleteBackups(ctx, userID); err != nil {
		return err
	}
	return s.objects.RemovePrefix(ctx, objectstore.BackupPrefix(userID))
}
