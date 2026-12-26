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
	// 单实例内与整账号清理共用前缀锁，防止清理删掉刚上传、尚未登记的对象。
	unlock, err := objectstore.LockKey(ctx, objectstore.BackupPrefix(userID))
	if err != nil {
		return err
	}
	defer unlock()
	if err := s.objects.Put(ctx, objectstore.BackupKey(userID, m.ID), data, objectstore.Info{
		Size:        m.Size,
		ContentType: "application/zip",
	}); err != nil {
		return err
	}
	// 按账号串行登记和裁剪，失败时整笔元数据回滚。提交结果不明时保留
	// 新对象供对账复核，避免误删实际已提交的备份。
	var stale []string
	var committing bool
	err = pgx.BeginFunc(ctx, s.pool, func(tx pgx.Tx) error {
		q := s.q.WithTx(tx)
		if _, err := q.LockUser(ctx, userID); err != nil {
			return err
		}
		if err := q.InsertBackup(ctx, db.InsertBackupParams{
			ID: m.ID, UserID: userID, Sha256: m.SHA256, Size: m.Size,
			SchemaVersion: int32(m.SchemaVersion), DeviceName: m.DeviceName, CreatedAt: createdAt,
		}); err != nil {
			return err
		}
		var trimErr error
		stale, trimErr = q.TrimBackups(ctx, db.TrimBackupsParams{UserID: userID, Keep: int32(keep)})
		committing = trimErr == nil
		return trimErr
	})
	if err != nil {
		if committing {
			return err
		}
		stale = []string{m.ID}
	}
	if len(stale) == 0 {
		return err
	}
	cleanupCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 10*time.Second)
	defer cancel()
	for _, id := range stale {
		if rmErr := s.objects.Remove(cleanupCtx, objectstore.BackupKey(userID, id)); rmErr != nil {
			s.log.Warn("backup object cleanup deferred to reconciliation", slog.String("error", rmErr.Error()))
		}
	}
	return err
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
	meta, err := s.Meta(ctx, userID, id)
	if err != nil {
		return backup.Meta{}, nil, err
	}
	rc, info, err := s.objects.Open(ctx, objectstore.BackupKey(userID, id))
	rc, err = checkedBackupReader(meta.Size, rc, info, err)
	return meta, rc, err
}

// 整包和区间读取都返回原件总长。先与快照记录核对，再允许处理器发出成功响应头。
func checkedBackupReader(size int64, rc io.ReadCloser, info objectstore.Info, err error) (io.ReadCloser, error) {
	if err == nil && info.Size == size {
		return rc, nil
	}
	if rc != nil {
		_ = rc.Close()
	}
	if errors.Is(err, objectstore.ErrNotFound) {
		return nil, backup.ErrNotFound
	}
	if err == nil {
		err = errors.New("pg: 备份对象大小与记录不符")
	}
	return nil, err
}

// Meta returns snapshot metadata without opening the object bytes.
func (s *Store) Meta(ctx context.Context, userID, id string) (backup.Meta, error) {
	row, err := s.q.BackupByID(ctx, db.BackupByIDParams{UserID: userID, ID: id})
	if errors.Is(err, pgx.ErrNoRows) {
		return backup.Meta{}, backup.ErrNotFound
	}
	if err != nil {
		return backup.Meta{}, err
	}
	return backup.Meta{
		ID:            row.ID,
		SHA256:        row.Sha256,
		Size:          row.Size,
		SchemaVersion: int(row.SchemaVersion),
		DeviceName:    row.DeviceName,
		CreatedAt:     row.CreatedAt.Time,
	}, nil
}

func (s *Store) PrepareRange(ctx context.Context, userID, id string) (backup.Meta, backup.RangeReader, error) {
	rr, ok := s.objects.(objectstore.RangeReader)
	if !ok {
		return backup.Meta{}, nil, nil
	}
	meta, err := s.Meta(ctx, userID, id)
	if err != nil {
		return backup.Meta{}, nil, err
	}
	key := objectstore.BackupKey(userID, meta.ID)
	open := func(start, end int64) (io.ReadCloser, error) {
		var rc io.ReadCloser
		var info objectstore.Info
		var err error
		if start == 0 && end < 0 {
			rc, info, err = s.objects.Open(ctx, key)
		} else {
			rc, info, err = rr.OpenRange(ctx, key, start, end)
		}
		return checkedBackupReader(meta.Size, rc, info, err)
	}
	return meta, open, nil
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

// DeleteAll 与单条删除一样先撤下元数据，避免对象清理中断后仍列出失效的备份。
// 前缀清理覆盖该账号的全部对象，重试时即使已没有元数据也能删除遗留字节。
func (s *Store) DeleteAll(ctx context.Context, userID string) error {
	prefix := objectstore.BackupPrefix(userID)
	unlock, err := objectstore.LockKey(ctx, prefix)
	if err != nil {
		return err
	}
	defer unlock()
	if err := s.q.DeleteBackups(ctx, userID); err != nil {
		return err
	}
	return s.objects.RemovePrefix(ctx, prefix)
}
