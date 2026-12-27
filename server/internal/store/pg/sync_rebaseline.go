package pg

import (
	"context"
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/store/db"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

func (s *Store) Rebaseline(ctx context.Context, userID string, expected syncsvc.State, rows []syncsvc.RowInput, deviceID string) (syncsvc.RebaselineResult, error) {
	return s.rebaselineWithLimit(ctx, userID, expected, rows, deviceID, syncsvc.MaxAccountBytes)
}

func (s *Store) rebaselineWithLimit(ctx context.Context, userID string, expected syncsvc.State, rows []syncsvc.RowInput, deviceID string, limit int64) (syncsvc.RebaselineResult, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)

	locked, err := lockSyncAccount(ctx, q, userID)
	if err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	if !matchesBaseline(locked, expected) {
		return syncsvc.RebaselineResult{}, syncsvc.ErrBaselineChanged
	}

	result, err := replaceBaseline(ctx, q, userID, deviceID, dedupeRebaselineRows(rows), limit)
	if err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	if err := tx.Commit(ctx); err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	return result, nil
}

// 覆盖前同时核对世代和头游标。新基线可以与旧基线行数相同，普通推送则只推进游标。
func matchesBaseline(account db.LockSyncAccountRow, expected syncsvc.State) bool {
	return int64(account.Generation) == expected.Generation && account.Head == expected.Head
}

// 单步请求和暂存行都按首次出现的位置编号。重复主键取有效时间更晚的一行，
// 同时刻优先保留墓碑。分块提交读出暂存行后直接去重，省去另一份全量行切片。
type baselineRows struct {
	rows  []syncsvc.RowInput
	index map[syncKey]int
}

func newBaselineRows(size int) baselineRows {
	return baselineRows{
		rows:  make([]syncsvc.RowInput, 0, size),
		index: make(map[syncKey]int, size),
	}
}

func (b *baselineRows) add(in syncsvc.RowInput) {
	key := syncKey{in.TableName, in.RowID}
	idx, exists := b.index[key]
	if !exists {
		b.index[key] = len(b.rows)
		b.rows = append(b.rows, in)
		return
	}
	prev := b.rows[idx]
	prevTS := syncsvc.EffectiveTimestamp(prev.UpdatedAt, prev.DeletedAt)
	curTS := syncsvc.EffectiveTimestamp(in.UpdatedAt, in.DeletedAt)
	if curTS.After(prevTS) || (curTS.Equal(prevTS) && in.DeletedAt != nil && prev.DeletedAt == nil) {
		b.rows[idx] = in
	}
}

func dedupeRebaselineRows(rows []syncsvc.RowInput) []syncsvc.RowInput {
	if len(rows) <= 1 {
		return rows
	}
	b := newBaselineRows(len(rows))
	for _, row := range rows {
		b.add(row)
	}
	return b.rows
}

// 调用方已在同一事务中锁定账号、核对用户确认的位置并完成行去重。
// 原件、容量、设备位置和新世代须一同生效。分块重建还须在提交前删除暂存会话。
func replaceBaseline(ctx context.Context, q *db.Queries, userID, deviceID string, rows []syncsvc.RowInput, limit int64) (syncsvc.RebaselineResult, error) {
	if err := q.DeleteSyncRowsByUser(ctx, userID); err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	head := int64(len(rows))
	used, err := writeBaseline(ctx, q, userID, rows, limit)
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
	return syncsvc.RebaselineResult{
		Head:       updatedAcc.Head,
		Generation: int64(updatedAcc.Generation),
	}, nil
}

func writeBaseline(ctx context.Context, q *db.Queries, userID string, rows []syncsvc.RowInput, limit int64) (int64, error) {
	const batchSize = 500
	writes := make([]db.UpsertSyncRowParams, min(batchSize, len(rows)))
	var used, seq int64
	for batch := range slices.Chunk(rows, batchSize) {
		for i, row := range batch {
			seq++
			write, err := syncWrite(userID, seq, row)
			if err != nil {
				return 0, err
			}
			writes[i] = write
		}
		n, err := writeSyncBatch(ctx, q, writes[:len(batch)], nil)
		if err != nil {
			return 0, err
		}
		used += n
		if used > limit {
			return 0, syncsvc.ErrStorageFull
		}
	}
	return used, checkSyncAttachments(ctx, q, userID, 1, seq)
}

// RebaselineStart 在账号锁内核对世代与头游标，一致时建立带过期时间的暂存会话。
func (s *Store) RebaselineStart(ctx context.Context, userID string, expected syncsvc.State, expiresAt time.Time) (syncsvc.RebaselineSession, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return syncsvc.RebaselineSession{}, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)

	locked, err := lockSyncAccount(ctx, q, userID)
	if err != nil {
		return syncsvc.RebaselineSession{}, err
	}
	session := syncsvc.RebaselineSession{
		Generation: int64(locked.Generation),
		Head:       locked.Head,
	}
	if !matchesBaseline(locked, expected) {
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

// 追加暂存行和最终提交都要锁住同一个账号下的有效会话。
func lockRebaselineSession(ctx context.Context, q *db.Queries, userID string, id pgtype.UUID, now time.Time) (db.SyncRebaselineSession, error) {
	session, err := q.GetRebaselineSessionForUpdate(ctx, db.GetRebaselineSessionForUpdateParams{
		UserID: userID, SessionID: id,
	})
	if errors.Is(err, pgx.ErrNoRows) {
		return db.SyncRebaselineSession{}, syncsvc.ErrRebaselineSessionNotFound
	}
	if err != nil {
		return db.SyncRebaselineSession{}, err
	}
	if !session.ExpiresAt.Time.After(now) {
		return db.SyncRebaselineSession{}, syncsvc.ErrRebaselineSessionExpired
	}
	return session, nil
}

// 累计上限按数据库实际保存的 JSONB 计量。单行超限在追加和提交时分别归入块与整库错误。
func stagingStats(ctx context.Context, q *db.Queries, session db.SyncRebaselineSession) (db.RebaselineStagingStatsRow, error) {
	stats, err := q.RebaselineStagingStats(ctx, db.RebaselineStagingStatsParams{
		UserID: session.UserID, SessionID: session.SessionID,
	})
	if err != nil {
		return db.RebaselineStagingStatsRow{}, err
	}
	if stats.RowCount > syncsvc.MaxRebaselineRows || stats.Bytes > syncsvc.MaxRebaselineBytes {
		return db.RebaselineStagingStatsRow{}, syncsvc.ErrRebaselineTooLarge
	}
	return stats, nil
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

	session, err := lockRebaselineSession(ctx, q, userID, id, now)
	if err != nil {
		return syncsvc.RebaselineChunk{}, err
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
		// 暂存位置只表示上传顺序。最终序号在提交时按去重后的顺序分配。
		write, err := syncWrite(userID, lastPosition+int64(i)+1, in)
		if err != nil {
			return syncsvc.RebaselineChunk{}, err
		}
		writes[i] = db.InsertRebaselineStagingRowsParams{
			UserID: userID, SessionID: id, Position: write.ServerSeq,
			TableName: write.TableName, RowID: write.RowID,
			UpdatedAt: write.UpdatedAt, DeletedAt: write.DeletedAt, Payload: write.Payload,
		}
	}
	if err := q.InsertRebaselineStagingRows(ctx, writes).Close(); err != nil {
		return syncsvc.RebaselineChunk{}, err
	}
	stats, err := stagingStats(ctx, q, session)
	if err != nil {
		return syncsvc.RebaselineChunk{}, err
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

	locked, err := lockSyncAccount(ctx, q, userID)
	if err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	session, err := lockRebaselineSession(ctx, q, userID, id, now)
	if err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	expected := syncsvc.State{Generation: session.ExpectedGeneration, Head: session.ExpectedHead}
	if !matchesBaseline(locked, expected) {
		return syncsvc.RebaselineResult{}, syncsvc.ErrBaselineChanged
	}
	rows, err := stagedBaseline(ctx, q, session)
	if err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	result, err := replaceBaseline(ctx, q, userID, deviceID, rows, syncsvc.MaxAccountBytes)
	if err != nil {
		return syncsvc.RebaselineResult{}, err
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
	return result, nil
}

func stagedBaseline(ctx context.Context, q *db.Queries, session db.SyncRebaselineSession) ([]syncsvc.RowInput, error) {
	stats, err := stagingStats(ctx, q, session)
	if err != nil {
		return nil, err
	}
	// 空库重建须由单步请求明确提交 rows=[]，未收到分块的会话不能覆盖原库。
	if stats.RowCount == 0 {
		return nil, syncsvc.ErrInvalid
	}
	if stats.MaxPayloadBytes > syncsvc.MaxRowBytes {
		return nil, syncsvc.ErrRebaselineTooLarge
	}
	staged, err := q.ListRebaselineStagingRows(ctx, db.ListRebaselineStagingRowsParams{
		UserID: session.UserID, SessionID: session.SessionID,
	})
	if err != nil {
		return nil, err
	}
	b := newBaselineRows(len(staged))
	for _, row := range staged {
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
		b.add(in)
	}
	return b.rows, nil
}

// DeleteExpiredRebaselineSessions 删除过期会话，暂存行随之级联删除。
func (s *Store) DeleteExpiredRebaselineSessions(ctx context.Context, now time.Time) (int64, error) {
	at, err := pgTime(now)
	if err != nil {
		return 0, err
	}
	return s.q.DeleteExpiredRebaselineSessions(ctx, at)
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
