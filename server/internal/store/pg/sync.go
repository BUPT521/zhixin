package pg

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/store/db"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

var _ syncsvc.Store = (*Store)(nil)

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

	if err := q.EnsureSyncAccount(ctx, userID); err != nil {
		return syncsvc.PushResult{}, err
	}
	locked, err := q.LockSyncAccount(ctx, userID)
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

func writeBaseline(ctx context.Context, q *db.Queries, userID string, rows []syncsvc.RowInput, limit int64) (int64, error) {
	var used int64
	const batchSize = 500
	writes := make([]db.UpsertSyncRowParams, 0, min(batchSize, len(rows)))
	for i, in := range rows {
		write, err := syncWrite(userID, int64(i+1), in)
		if err != nil {
			return 0, err
		}
		writes = append(writes, write)
		if len(writes) == batchSize || i == len(rows)-1 {
			n, err := writeSyncBatch(ctx, q, writes, nil)
			if err != nil {
				return 0, err
			}
			used += n
			if used > limit {
				return 0, syncsvc.ErrStorageFull
			}
			writes = writes[:0]
		}
	}
	return used, checkSyncAttachments(ctx, q, userID, 1, int64(len(rows)))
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

func (s *Store) Rebaseline(ctx context.Context, userID string, expected syncsvc.State, rows []syncsvc.RowInput, deviceID string) (syncsvc.RebaselineResult, error) {
	return s.rebaselineWithLimit(ctx, userID, expected, rows, deviceID, syncsvc.MaxAccountBytes)
}

// dedupeRebaselineRows 在重基线批内按主键 (table_name, row_id) 执行 LWW 去重：
// 取有效时间戳较新者，时间戳相同时墓碑优先，避免批内旧行覆盖新行或产生空洞序号。
func dedupeRebaselineRows(rows []syncsvc.RowInput) []syncsvc.RowInput {
	if len(rows) <= 1 {
		return rows
	}
	indexByKey := make(map[syncKey]int, len(rows))
	out := make([]syncsvc.RowInput, 0, len(rows))
	for _, in := range rows {
		key := syncKey{in.TableName, in.RowID}
		idx, exists := indexByKey[key]
		if !exists {
			indexByKey[key] = len(out)
			out = append(out, in)
			continue
		}
		prev := out[idx]
		prevTS := syncsvc.EffectiveTimestamp(prev.UpdatedAt, prev.DeletedAt)
		curTS := syncsvc.EffectiveTimestamp(in.UpdatedAt, in.DeletedAt)
		if curTS.After(prevTS) || (curTS.Equal(prevTS) && in.DeletedAt != nil && prev.DeletedAt == nil) {
			out[idx] = in
		}
	}
	return out
}

func (s *Store) rebaselineWithLimit(ctx context.Context, userID string, expected syncsvc.State, rows []syncsvc.RowInput, deviceID string, limit int64) (syncsvc.RebaselineResult, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)

	if err := q.EnsureSyncAccount(ctx, userID); err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	locked, err := q.LockSyncAccount(ctx, userID)
	if err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	if int64(locked.Generation) != expected.Generation || locked.Head != expected.Head {
		return syncsvc.RebaselineResult{}, syncsvc.ErrBaselineChanged
	}

	if err := q.DeleteSyncRowsByUser(ctx, userID); err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	deduped := dedupeRebaselineRows(rows)
	head := int64(len(deduped))
	used, err := writeBaseline(ctx, q, userID, deduped, limit)
	if err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	updatedAcc, err := q.RebaselineSyncAccount(ctx, db.RebaselineSyncAccountParams{
		UsedBytes: used,
		UserID:    userID,
		Head:      head,
	})
	if err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	if err := q.ResetSyncDevicesOnRebaseline(ctx, db.ResetSyncDevicesOnRebaselineParams{
		UserID:   userID,
		DeviceID: deviceID,
		Head:     head,
	}); err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	if deviceID != "" {
		if err := q.TouchSyncDevice(ctx, db.TouchSyncDeviceParams{
			UserID:        userID,
			DeviceID:      deviceID,
			SyncedSeq:     head,
			Head:          head,
			SchemaVersion: syncsvc.ClientSchemaVersion,
		}); err != nil {
			return syncsvc.RebaselineResult{}, err
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	return syncsvc.RebaselineResult{
		Head:       updatedAcc.Head,
		Generation: int64(updatedAcc.Generation),
	}, nil
}

// RebaselineStart 在账号锁内核对世代与头游标，一致时建立带过期时间的暂存会话。
func (s *Store) RebaselineStart(ctx context.Context, userID string, expected syncsvc.State, expiresAt time.Time) (syncsvc.RebaselineSession, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return syncsvc.RebaselineSession{}, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)

	if err := q.EnsureSyncAccount(ctx, userID); err != nil {
		return syncsvc.RebaselineSession{}, err
	}
	locked, err := q.LockSyncAccount(ctx, userID)
	if err != nil {
		return syncsvc.RebaselineSession{}, err
	}
	session := syncsvc.RebaselineSession{
		Generation: int64(locked.Generation),
		Head:       locked.Head,
	}
	if session.Generation != expected.Generation || session.Head != expected.Head {
		return session, syncsvc.ErrGenerationMismatch
	}
	expires, err := pgTime(expiresAt)
	if err != nil {
		return syncsvc.RebaselineSession{}, err
	}
	// 每个账号最多两个暂存会话，每个会话最多 32 MiB。先删过期会话，
	// 避免每日清理之前重复占用同一份暂存空间。
	cutoff, err := pgTime(expiresAt.Add(-syncsvc.RebaselineSessionTTL))
	if err != nil {
		return syncsvc.RebaselineSession{}, err
	}
	if err := q.ClearExpiredRebaselineForUser(ctx, db.ClearExpiredRebaselineForUserParams{UserID: userID, Cutoff: cutoff}); err != nil {
		return syncsvc.RebaselineSession{}, err
	}
	count, err := q.CountRebaselineSessions(ctx, userID)
	if err != nil {
		return syncsvc.RebaselineSession{}, err
	}
	if count >= 2 {
		return syncsvc.RebaselineSession{}, syncsvc.ErrStorageFull
	}
	created, err := q.CreateRebaselineSession(ctx, db.CreateRebaselineSessionParams{
		UserID:             userID,
		ExpectedGeneration: expected.Generation,
		ExpectedHead:       expected.Head,
		ExpiresAt:          expires,
	})
	if err != nil {
		return syncsvc.RebaselineSession{}, err
	}
	if err := tx.Commit(ctx); err != nil {
		return syncsvc.RebaselineSession{}, err
	}
	session.SessionID = uuidText(created.SessionID)
	session.ExpiresAt = created.ExpiresAt.Time
	return session, nil
}

// RebaselineChunk 锁住会话行后按到达顺序追加暂存行；累计超限时回滚本块。
func (s *Store) RebaselineChunk(ctx context.Context, userID, sessionID string, rows []syncsvc.RowInput, now time.Time) (syncsvc.RebaselineChunk, error) {
	id, err := pgUUID(sessionID)
	if err != nil {
		return syncsvc.RebaselineChunk{}, syncsvc.ErrRebaselineSessionNotFound
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return syncsvc.RebaselineChunk{}, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)

	session, err := q.GetRebaselineSessionForUpdate(ctx, db.GetRebaselineSessionForUpdateParams{
		UserID:    userID,
		SessionID: id,
	})
	if errors.Is(err, pgx.ErrNoRows) {
		return syncsvc.RebaselineChunk{}, syncsvc.ErrRebaselineSessionNotFound
	}
	if err != nil {
		return syncsvc.RebaselineChunk{}, err
	}
	if !session.ExpiresAt.Time.After(now) {
		return syncsvc.RebaselineChunk{}, syncsvc.ErrRebaselineSessionExpired
	}
	lastPosition, err := q.RebaselineLastPosition(ctx, db.RebaselineLastPositionParams{
		UserID:    userID,
		SessionID: id,
	})
	if err != nil {
		return syncsvc.RebaselineChunk{}, err
	}
	if lastPosition+int64(len(rows)) > syncsvc.MaxRebaselineRows {
		return syncsvc.RebaselineChunk{}, syncsvc.ErrRebaselineTooLarge
	}
	writes := make([]db.InsertRebaselineStagingRowsParams, len(rows))
	for i, in := range rows {
		updated, err := pgTime(in.UpdatedAt)
		if err != nil {
			return syncsvc.RebaselineChunk{}, err
		}
		write := db.InsertRebaselineStagingRowsParams{
			UserID:    userID,
			SessionID: id,
			Position:  lastPosition + int64(i) + 1,
			TableName: string(in.TableName),
			RowID:     in.RowID,
			UpdatedAt: updated,
		}
		if in.DeletedAt != nil {
			write.DeletedAt, err = pgTime(*in.DeletedAt)
		} else {
			write.Payload = in.Payload
		}
		if err != nil {
			return syncsvc.RebaselineChunk{}, err
		}
		writes[i] = write
	}
	if err := q.InsertRebaselineStagingRows(ctx, writes).Close(); err != nil {
		return syncsvc.RebaselineChunk{}, err
	}
	stats, err := q.RebaselineStagingStats(ctx, db.RebaselineStagingStatsParams{
		UserID:    userID,
		SessionID: id,
	})
	if err != nil {
		return syncsvc.RebaselineChunk{}, err
	}
	if stats.RowCount > syncsvc.MaxRebaselineRows || stats.Bytes > syncsvc.MaxRebaselineBytes {
		return syncsvc.RebaselineChunk{}, syncsvc.ErrRebaselineTooLarge
	}
	if stats.MaxPayloadBytes > syncsvc.MaxRowBytes {
		return syncsvc.RebaselineChunk{}, syncsvc.ErrRebaselineChunkTooLarge
	}
	if err := tx.Commit(ctx); err != nil {
		return syncsvc.RebaselineChunk{}, err
	}
	return syncsvc.RebaselineChunk{ReceivedRows: stats.RowCount, ReceivedBytes: stats.Bytes}, nil
}

// RebaselineCommit 在单个事务内核对会话开始时的世代与头游标，然后按暂存顺序替换
// 账号基线。暂存行读回 Go 之后复用单步重建的批内 LWW 去重规则。
func (s *Store) RebaselineCommit(ctx context.Context, userID, sessionID, deviceID string, now time.Time) (syncsvc.RebaselineResult, error) {
	id, err := pgUUID(sessionID)
	if err != nil {
		return syncsvc.RebaselineResult{}, syncsvc.ErrRebaselineSessionNotFound
	}
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)

	if err := q.EnsureSyncAccount(ctx, userID); err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	locked, err := q.LockSyncAccount(ctx, userID)
	if err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	session, err := q.GetRebaselineSessionForUpdate(ctx, db.GetRebaselineSessionForUpdateParams{
		UserID:    userID,
		SessionID: id,
	})
	if errors.Is(err, pgx.ErrNoRows) {
		return syncsvc.RebaselineResult{}, syncsvc.ErrRebaselineSessionNotFound
	}
	if err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	if !session.ExpiresAt.Time.After(now) {
		return syncsvc.RebaselineResult{}, syncsvc.ErrRebaselineSessionExpired
	}
	if int64(locked.Generation) != session.ExpectedGeneration || locked.Head != session.ExpectedHead {
		return syncsvc.RebaselineResult{}, syncsvc.ErrBaselineChanged
	}
	stats, err := q.RebaselineStagingStats(ctx, db.RebaselineStagingStatsParams{
		UserID:    userID,
		SessionID: id,
	})
	if err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	// 空库重建须通过单步接口明确提交 rows=[]，不能用尚未收到分块的会话覆盖原库。
	if stats.RowCount == 0 {
		return syncsvc.RebaselineResult{}, syncsvc.ErrInvalid
	}
	if stats.RowCount > syncsvc.MaxRebaselineRows || stats.Bytes > syncsvc.MaxRebaselineBytes || stats.MaxPayloadBytes > syncsvc.MaxRowBytes {
		return syncsvc.RebaselineResult{}, syncsvc.ErrRebaselineTooLarge
	}
	staged, err := q.ListRebaselineStagingRows(ctx, db.ListRebaselineStagingRowsParams{
		UserID:    userID,
		SessionID: id,
	})
	if err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	rows := make([]syncsvc.RowInput, len(staged))
	for i, row := range staged {
		in := syncsvc.RowInput{
			TableName: api.SyncTable(row.TableName),
			RowID:     row.RowID,
			UpdatedAt: row.UpdatedAt.Time,
			Payload:   row.Payload,
		}
		if row.DeletedAt.Valid {
			deleted := row.DeletedAt.Time
			in.DeletedAt = &deleted
			in.Payload = nil
		}
		rows[i] = in
	}
	deduped := dedupeRebaselineRows(rows)

	if err := q.DeleteSyncRowsByUser(ctx, userID); err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	head := int64(len(deduped))
	used, err := writeBaseline(ctx, q, userID, deduped, syncsvc.MaxAccountBytes)
	if err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	updatedAcc, err := q.RebaselineSyncAccount(ctx, db.RebaselineSyncAccountParams{
		UsedBytes: used,
		UserID:    userID,
		Head:      head,
	})
	if err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	if err := q.ResetSyncDevicesOnRebaseline(ctx, db.ResetSyncDevicesOnRebaselineParams{
		UserID:   userID,
		DeviceID: deviceID,
		Head:     head,
	}); err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	if deviceID != "" {
		if err := q.TouchSyncDevice(ctx, db.TouchSyncDeviceParams{
			UserID:        userID,
			DeviceID:      deviceID,
			SyncedSeq:     head,
			Head:          head,
			SchemaVersion: syncsvc.ClientSchemaVersion,
		}); err != nil {
			return syncsvc.RebaselineResult{}, err
		}
	}
	if err := q.DeleteRebaselineSession(ctx, db.DeleteRebaselineSessionParams{
		UserID:    userID,
		SessionID: id,
	}); err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	if err := tx.Commit(ctx); err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	return syncsvc.RebaselineResult{
		Head:       updatedAcc.Head,
		Generation: int64(updatedAcc.Generation),
	}, nil
}

// DeleteExpiredRebaselineSessions 删除过期会话，暂存行随之级联删除。
func (s *Store) DeleteExpiredRebaselineSessions(ctx context.Context, now time.Time) (int64, error) {
	at, err := pgTime(now)
	if err != nil {
		return 0, err
	}
	return s.q.DeleteExpiredRebaselineSessions(ctx, at)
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

	if err := q.EnsureSyncAccount(ctx, userID); err != nil {
		return err
	}
	if _, err := q.LockSyncAccount(ctx, userID); err != nil {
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

// reclaimObjectRemoveTimeout 控制在持有 sync_account 与 attachment 行锁期间删除
// 对象字节的最长等待时间：保持在默认 ZHIXIN_DB_LOCK_TIMEOUT（10s）以内，避免对象存储
// 抖动时导致同账号并发推送或重传等锁超时；超时后保留索引行，等待下一轮回收重试。
const reclaimObjectRemoveTimeout = 5 * time.Second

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

	if err := q.EnsureSyncAccount(ctx, userID); err != nil {
		return err
	}
	if _, err := q.LockSyncAccount(ctx, userID); err != nil {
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
	// 持 sync_account 行锁与 attachment FOR UPDATE 行锁期间限定对象删除超时，
	// 避免对象存储卡顿长期阻塞同一账号的同步推送与同哈希重传。
	removeCtx, cancel := context.WithTimeout(ctx, reclaimObjectRemoveTimeout)
	err = s.objects.Remove(removeCtx, objectstore.AttachmentKey(userID, sha))
	cancel()
	if err != nil {
		return err
	}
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
	return tx.Commit(ctx)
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

	if err := q.EnsureSyncAccount(ctx, userID); err != nil {
		return err
	}
	locked, err := q.LockSyncAccount(ctx, userID)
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

// pgUUID 把 API 层的 UUID 文本转成 PostgreSQL 参数；格式不合法时由调用方按会话不存在处理。
func pgUUID(id string) (pgtype.UUID, error) {
	var out pgtype.UUID
	if err := out.Scan(strings.TrimSpace(id)); err != nil {
		return pgtype.UUID{}, err
	}
	return out, nil
}

// uuidText 把 PostgreSQL 的 UUID 参数格式化成小写标准形式。
func uuidText(id pgtype.UUID) string {
	if !id.Valid {
		return ""
	}
	b := id.Bytes
	return fmt.Sprintf("%08x-%04x-%04x-%04x-%012x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:16])
}
