package pg

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/store/db"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

var _ syncsvc.Store = (*Store)(nil)

// 推送、重建、清除、登记设备与回收附件共用账号锁。新账号在第一次写入时建行，
// 持锁期间只能用当前事务读取的世代、游标和用量判断写入是否仍然有效。
func lockSyncAccount(ctx context.Context, q *db.Queries, userID string) (db.LockSyncAccountRow, error) {
	if err := q.EnsureSyncAccount(ctx, userID); err != nil {
		return db.LockSyncAccountRow{}, err
	}
	return q.LockSyncAccount(ctx, userID)
}

func (s *Store) State(ctx context.Context, userID string) (syncsvc.State, error) {
	row, err := s.q.SyncAccount(ctx, userID)
	if errors.Is(err, pgx.ErrNoRows) {
		return syncsvc.State{Head: 0, Generation: 1}, nil
	}
	if err != nil {
		return syncsvc.State{}, err
	}
	return syncsvc.State{
		Head:       row.Head,
		Generation: int64(row.Generation),
		UpdatedAt:  row.UpdatedAt.Time,
	}, nil
}

func (s *Store) Push(ctx context.Context, userID string, clientGen int64, rows []syncsvc.RowInput, deviceID string) (syncsvc.PushResult, error) {
	return s.pushWithLimit(ctx, userID, clientGen, rows, deviceID, syncsvc.MaxAccountBytes)
}

func (s *Store) pushWithLimit(ctx context.Context, userID string, clientGen int64, rows []syncsvc.RowInput, deviceID string, limit int64) (syncsvc.PushResult, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return syncsvc.PushResult{}, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)

	locked, err := lockSyncAccount(ctx, q, userID)
	if err != nil {
		return syncsvc.PushResult{}, err
	}
	if clientGen != int64(locked.Generation) {
		return syncsvc.PushResult{
			Head:       locked.Head,
			Generation: int64(locked.Generation),
		}, syncsvc.ErrGenerationMismatch
	}

	versions, err := loadSyncVersions(ctx, q, userID, rows)
	if err != nil {
		return syncsvc.PushResult{}, err
	}
	head := locked.Head
	results := make([]syncsvc.PushRowResult, len(rows))
	writes := make([]db.UpsertSyncRowParams, 0, len(rows))
	for i, in := range rows {
		key := syncKey{in.TableName, in.RowID}
		ts := syncsvc.EffectiveTimestamp(in.UpdatedAt, in.DeletedAt)
		current, found := versions[key]
		results[i] = syncsvc.PushRowResult{TableName: in.TableName, RowID: in.RowID, ServerSeq: current.seq}
		if found && !ts.After(current.at) {
			continue
		}
		head++
		write, err := syncWrite(userID, head, in)
		if err != nil {
			return syncsvc.PushResult{}, err
		}
		writes = append(writes, write)
		// 同一批可以多次修改同一行，后续比较和回执都以最近一次胜出的版本为准。
		current.at, current.seq = ts, head
		versions[key] = current
		results[i].Applied = true
		results[i].ServerSeq = head
	}
	if len(writes) > 0 {
		delta, err := writeSyncBatch(ctx, q, writes, versions)
		if err != nil {
			return syncsvc.PushResult{}, err
		}
		used := locked.UsedBytes + delta
		if used > limit {
			return syncsvc.PushResult{Head: locked.Head, Generation: int64(locked.Generation)}, syncsvc.ErrStorageFull
		}
		if err := checkSyncAttachments(ctx, q, userID, locked.Head+1, head); err != nil {
			return syncsvc.PushResult{}, err
		}
		if err := q.SetSyncAccountHead(ctx, db.SetSyncAccountHeadParams{
			UsedBytes: used,
			UserID:    userID,
			Head:      head,
		}); err != nil {
			return syncsvc.PushResult{}, err
		}
	}
	if deviceID != "" {
		if err := q.TouchSyncDevice(ctx, db.TouchSyncDeviceParams{
			UserID:        userID,
			DeviceID:      deviceID,
			SyncedSeq:     0,
			Head:          head,
			SchemaVersion: syncsvc.ClientSchemaVersion,
		}); err != nil {
			return syncsvc.PushResult{}, err
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return syncsvc.PushResult{}, err
	}
	return syncsvc.PushResult{
		Head:       head,
		Generation: int64(locked.Generation),
		Results:    results,
	}, nil
}

type syncKey struct {
	table api.SyncTable
	id    string
}
type syncVersion struct {
	at    time.Time
	seq   int64
	bytes int64
}

func loadSyncVersions(ctx context.Context, q *db.Queries, userID string, rows []syncsvc.RowInput) (map[syncKey]syncVersion, error) {
	versions := make(map[syncKey]syncVersion, len(rows))
	if len(rows) == 0 {
		return versions, nil
	}
	keys := make([]db.GetSyncRowForUpdateParams, len(rows))
	for i, in := range rows {
		keys[i] = db.GetSyncRowForUpdateParams{UserID: userID, TableName: string(in.TableName), RowID: in.RowID}
	}
	batch := q.GetSyncRowForUpdate(ctx, keys)
	var firstErr error
	batch.QueryRow(func(i int, row db.GetSyncRowForUpdateRow, err error) {
		if err != nil {
			if firstErr == nil && !errors.Is(err, pgx.ErrNoRows) {
				firstErr = err
			}
			return
		}
		var deleted *time.Time
		if row.DeletedAt.Valid {
			deleted = &row.DeletedAt.Time
		}
		versions[syncKey{rows[i].TableName, rows[i].RowID}] = syncVersion{syncsvc.EffectiveTimestamp(row.UpdatedAt.Time, deleted), row.ServerSeq, row.RowBytes}
	})
	return versions, errors.Join(firstErr, batch.Close())
}

func syncWrite(userID string, seq int64, in syncsvc.RowInput) (db.UpsertSyncRowParams, error) {
	updated, err := pgTime(in.UpdatedAt)
	if err != nil {
		return db.UpsertSyncRowParams{}, err
	}
	write := db.UpsertSyncRowParams{UserID: userID, TableName: string(in.TableName), RowID: in.RowID, ServerSeq: seq, UpdatedAt: updated}
	if in.DeletedAt != nil {
		write.DeletedAt, err = pgTime(*in.DeletedAt)
	} else {
		write.Payload = in.Payload
	}
	return write, err
}

// 按数据库生成的字节数逐次替换旧值。同批多次胜出的行只计最终版本，重基线已去重且从零累计。
func writeSyncBatch(ctx context.Context, q *db.Queries, writes []db.UpsertSyncRowParams, versions map[syncKey]syncVersion) (int64, error) {
	batch := q.UpsertSyncRow(ctx, writes)
	var delta int64
	var firstErr error
	batch.QueryRow(func(i int, size int64, err error) {
		if err != nil {
			if firstErr == nil {
				firstErr = err
			}
			return
		}
		delta += size
		if versions != nil {
			key := syncKey{api.SyncTable(writes[i].TableName), writes[i].RowID}
			v := versions[key]
			delta -= v.bytes
			v.bytes = size
			versions[key] = v
		}
	})
	err := errors.Join(firstErr, batch.Close())
	var pgErr *pgconn.PgError
	if errors.As(err, &pgErr) && pgErr.ConstraintName == "sync_row_payload_bytes_check" {
		return 0, syncsvc.ErrPushTooLarge
	}
	return delta, err
}

// 客户端查重后、写入前，未引用的旧原件可能已被回收。这里与回收共用账号锁，
// 只核对本次写入的引用，避免缺件的历史记录阻止其他行同步。
func checkSyncAttachments(ctx context.Context, q *db.Queries, userID string, first, last int64) error {
	if first > last {
		return nil
	}
	missing, err := q.HasUnreadySyncAttachment(ctx, db.HasUnreadySyncAttachmentParams{
		UserID: userID, FirstSeq: first, LastSeq: last,
	})
	if err != nil {
		return err
	}
	if missing {
		return syncsvc.ErrAttachmentNotReady
	}
	return nil
}

func (s *Store) PullPage(ctx context.Context, userID string, afterSeq, clientGen int64, limit int, maxBytes int64) (syncsvc.PullPage, error) {
	tx, err := s.pool.BeginTx(ctx, pgx.TxOptions{
		IsoLevel:   pgx.RepeatableRead,
		AccessMode: pgx.ReadOnly,
	})
	if err != nil {
		return syncsvc.PullPage{}, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)

	acc, err := q.SyncAccount(ctx, userID)
	if errors.Is(err, pgx.ErrNoRows) {
		if clientGen > 1 {
			return syncsvc.PullPage{Head: 0, Generation: 1}, syncsvc.ErrGenerationMismatch
		}
		return syncsvc.PullPage{Head: 0, Generation: 1, Rows: []syncsvc.Row{}}, nil
	}
	if err != nil {
		return syncsvc.PullPage{}, err
	}
	gen := int64(acc.Generation)
	if clientGen > gen {
		return syncsvc.PullPage{Head: acc.Head, Generation: gen}, syncsvc.ErrGenerationMismatch
	}
	resetRequired := clientGen > 0 && clientGen < gen
	effectiveAfter := afterSeq
	if resetRequired {
		effectiveAfter = 0
	}

	if maxBytes <= 0 {
		maxBytes = syncsvc.MaxPullBytes
	}
	dbRows, err := q.SyncRowsAfterBounded(ctx, db.SyncRowsAfterBoundedParams{
		UserID:    userID,
		AfterSeq:  effectiveAfter,
		PageLimit: int32(limit + 1),
		MaxBytes:  maxBytes,
	})
	if err != nil {
		return syncsvc.PullPage{}, err
	}
	hasMore := false
	if len(dbRows) > limit {
		dbRows = dbRows[:limit]
		hasMore = true
	}

	out := make([]syncsvc.Row, 0, len(dbRows))
	for _, r := range dbRows {
		row := syncsvc.Row{
			TableName: api.SyncTable(r.TableName),
			RowID:     r.RowID,
			ServerSeq: r.ServerSeq,
			UpdatedAt: r.UpdatedAt.Time,
		}
		if r.DeletedAt.Valid {
			d := r.DeletedAt.Time
			row.DeletedAt = &d
		}
		if len(r.Payload) > 0 {
			row.Payload = json.RawMessage(r.Payload)
		}
		out = append(out, row)
	}
	if !hasMore {
		lastSeq := effectiveAfter
		if len(out) > 0 {
			lastSeq = out[len(out)-1].ServerSeq
		}
		hasMore, err = q.HasMoreSyncRowsAfter(ctx, db.HasMoreSyncRowsAfterParams{
			UserID: userID, AfterSeq: lastSeq,
		})
		if err != nil {
			return syncsvc.PullPage{}, err
		}
		if hasMore && len(out) == 0 && limit > 0 {
			return syncsvc.PullPage{Head: acc.Head, Generation: gen}, syncsvc.ErrPullTooLarge
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return syncsvc.PullPage{}, err
	}
	return syncsvc.PullPage{
		Head:          acc.Head,
		Generation:    gen,
		ResetRequired: resetRequired,
		HasMore:       hasMore,
		Rows:          out,
	}, nil
}

func (s *Store) PruneInactiveSyncDevices(ctx context.Context) error {
	return s.q.PruneInactiveSyncDevices(ctx)
}

func (s *Store) Reset(ctx context.Context, userID string) error {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)

	if _, err := lockSyncAccount(ctx, q, userID); err != nil {
		return err
	}
	if err := q.DeleteRebaselineSessionsByUser(ctx, userID); err != nil {
		return err
	}
	if err := q.DeleteSyncRowsByUser(ctx, userID); err != nil {
		return err
	}
	if err := q.DeleteSyncDevices(ctx, userID); err != nil {
		return err
	}
	if _, err := q.RebaselineSyncAccount(ctx, db.RebaselineSyncAccountParams{
		UserID: userID,
		Head:   0,
	}); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

func (s *Store) UnreferencedAttachmentsBefore(ctx context.Context, before time.Time, limit int) ([]syncsvc.OrphanedAttachment, error) {
	at, err := pgTime(before)
	if err != nil {
		return nil, err
	}
	rows, err := s.q.UnreferencedAttachmentsBefore(ctx, db.UnreferencedAttachmentsBeforeParams{
		Before:   at,
		RowLimit: int32(limit),
	})
	if err != nil {
		return nil, err
	}
	out := make([]syncsvc.OrphanedAttachment, 0, len(rows))
	for _, row := range rows {
		out = append(out, syncsvc.OrphanedAttachment{UserID: row.UserID, SHA256: row.Sha256})
	}
	return out, nil
}

// 回收期间持有账号和附件行锁。对象删除与数据库提交的总等待预算
// 低于默认的数据库锁等待时间（10 秒），避免影响同账号的推送或重传。
const (
	reclaimObjectRemoveTimeout = 5 * time.Second
	reclaimCommitTimeout       = 2 * time.Second
)

func (s *Store) ReclaimUnreferencedAttachment(ctx context.Context, userID, sha string, before time.Time) error {
	unlock, err := objectstore.LockKey(ctx, objectstore.AttachmentKey(userID, sha))
	if err != nil {
		return err
	}
	defer unlock()
	at, err := pgTime(before)
	if err != nil {
		return err
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)

	if _, err := lockSyncAccount(ctx, q, userID); err != nil {
		return err
	}
	claim, err := q.ReclaimableAttachment(ctx, db.ReclaimableAttachmentParams{
		UserID: userID,
		Sha256: sha,
		Before: at,
	})
	if errors.Is(err, pgx.ErrNoRows) {
		return tx.Commit(ctx)
	}
	if err != nil {
		return err
	}
	// 在事务内先按代次删除索引。只有这一步成功后才删除原件，原件删除失败则回滚。
	deleted, err := q.DeleteAttachmentByGeneration(ctx, db.DeleteAttachmentByGenerationParams{
		UserID:     userID,
		Sha256:     sha,
		Generation: claim.Generation,
	})
	if err != nil {
		return err
	}
	if deleted != 1 {
		return fmt.Errorf("pg: 回收附件 %s 时预期删除 1 行，实际 %d 行", sha, deleted)
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	removeCtx, cancel := context.WithTimeout(ctx, reclaimObjectRemoveTimeout)
	err = s.objects.Remove(removeCtx, objectstore.AttachmentKey(userID, sha))
	cancel()
	if err != nil {
		return err
	}
	// 对象已删除，停服时仍须完成本次提交，否则查重和后续推送会误用已不存在的原件。
	commitCtx, cancelCommit := context.WithTimeout(context.WithoutCancel(ctx), reclaimCommitTimeout)
	defer cancelCommit()
	return tx.Commit(commitCtx)
}

func (s *Store) TouchDevice(ctx context.Context, userID, deviceID string, position, generation int64, schemaVersion int) error {
	// 一次快照确认无需写入。其余情况仍在账号锁内按最新游标和设备数重新判断。
	current, err := s.q.SyncDeviceCurrent(ctx, db.SyncDeviceCurrentParams{
		UserID: userID, DeviceID: deviceID, SyncedSeq: position, SchemaVersion: int32(schemaVersion),
	})
	if err != nil || current {
		return err
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)

	locked, err := lockSyncAccount(ctx, q, userID)
	if err != nil {
		return err
	}
	// 读取状态或拉取分页之后可能发生重建或清除，旧快照不能覆盖新世代的设备记录。
	// 单独查询名册不读取同步快照，传入的世代与位置均为零。
	if generation != 0 && generation != int64(locked.Generation) {
		return nil
	}
	if err := q.TouchSyncDevice(ctx, db.TouchSyncDeviceParams{
		UserID:        userID,
		DeviceID:      deviceID,
		SyncedSeq:     position,
		Head:          locked.Head,
		SchemaVersion: int32(schemaVersion),
	}); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

func (s *Store) Devices(ctx context.Context, userID string, limit int) ([]syncsvc.Device, error) {
	rows, err := s.q.ListSyncDevices(ctx, db.ListSyncDevicesParams{
		UserID:   userID,
		RowLimit: int32(limit),
	})
	if err != nil {
		return nil, err
	}
	out := make([]syncsvc.Device, 0, len(rows))
	for _, row := range rows {
		out = append(out, syncsvc.Device{
			DeviceID:      row.DeviceID,
			Alias:         row.Alias,
			SyncedSeq:     row.SyncedSeq,
			SchemaVersion: int(row.SchemaVersion),
			LastSeen:      row.LastSeen.Time,
		})
	}
	return out, nil
}

func (s *Store) RenameDevice(ctx context.Context, userID, deviceID, alias string) (syncsvc.Device, error) {
	row, err := s.q.RenameSyncDevice(ctx, db.RenameSyncDeviceParams{
		UserID:   userID,
		DeviceID: deviceID,
		Alias:    alias,
	})
	if errors.Is(err, pgx.ErrNoRows) {
		return syncsvc.Device{}, syncsvc.ErrDeviceNotFound
	}
	if err != nil {
		return syncsvc.Device{}, err
	}
	return syncsvc.Device{
		DeviceID:      row.DeviceID,
		Alias:         row.Alias,
		SyncedSeq:     row.SyncedSeq,
		SchemaVersion: int(row.SchemaVersion),
		LastSeen:      row.LastSeen.Time,
	}, nil
}
