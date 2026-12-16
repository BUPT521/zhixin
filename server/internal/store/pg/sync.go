package pg

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/jackc/pgx/v5"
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

	payloads := make([][]byte, 0, len(rows))
	var metaEst int64
	for _, in := range rows {
		if in.DeletedAt == nil && len(in.Payload) > 0 {
			payloads = append(payloads, in.Payload)
		}
		metaEst += int64(len(in.TableName) + len(in.RowID) + 128)
	}
	used, err := q.SyncRowBytes(ctx, userID)
	if err != nil {
		return syncsvc.PushResult{}, err
	}
	incoming, err := q.SyncIncomingRowBytes(ctx, payloads)
	if err != nil {
		return syncsvc.PushResult{}, err
	}
	if used+incoming+metaEst > syncsvc.MaxAccountBytes {
		return syncsvc.PushResult{
			Head:       locked.Head,
			Generation: int64(locked.Generation),
		}, syncsvc.ErrStorageFull
	}

	head := locked.Head
	results := make([]syncsvc.PushRowResult, len(rows))
	changed := false
	for i, in := range rows {
		existing, err := q.GetSyncRowForUpdate(ctx, db.GetSyncRowForUpdateParams{
			UserID:    userID,
			TableName: string(in.TableName),
			RowID:     in.RowID,
		})
		if err != nil && !errors.Is(err, pgx.ErrNoRows) {
			return syncsvc.PushResult{}, err
		}
		if err == nil {
			var existingDel *time.Time
			if existing.DeletedAt.Valid {
				d := existing.DeletedAt.Time
				existingDel = &d
			}
			inTS := syncsvc.EffectiveTimestamp(in.UpdatedAt, in.DeletedAt)
			exTS := syncsvc.EffectiveTimestamp(existing.UpdatedAt.Time, existingDel)
			if !inTS.After(exTS) {
				results[i] = syncsvc.PushRowResult{
					TableName: in.TableName,
					RowID:     in.RowID,
					Applied:   false,
					ServerSeq: existing.ServerSeq,
				}
				continue
			}
		}

		head++
		changed = true
		updatedAt, err := pgTime(in.UpdatedAt)
		if err != nil {
			return syncsvc.PushResult{}, err
		}
		var deletedAt pgtype.Timestamptz
		var payloadBytes []byte
		if in.DeletedAt != nil {
			deletedAt, err = pgTime(*in.DeletedAt)
			if err != nil {
				return syncsvc.PushResult{}, err
			}
			payloadBytes = nil
		} else {
			payloadBytes = in.Payload
		}
		if err := q.UpsertSyncRow(ctx, db.UpsertSyncRowParams{
			UserID:    userID,
			TableName: string(in.TableName),
			RowID:     in.RowID,
			ServerSeq: head,
			UpdatedAt: updatedAt,
			DeletedAt: deletedAt,
			Payload:   payloadBytes,
		}); err != nil {
			return syncsvc.PushResult{}, err
		}
		results[i] = syncsvc.PushRowResult{
			TableName: in.TableName,
			RowID:     in.RowID,
			Applied:   true,
			ServerSeq: head,
		}
	}

	if changed {
		if err := q.SetSyncAccountHead(ctx, db.SetSyncAccountHeadParams{
			UserID: userID,
			Head:   head,
		}); err != nil {
			return syncsvc.PushResult{}, err
		}
	}
	if deviceID != "" {
		if err := q.TouchSyncDevice(ctx, db.TouchSyncDeviceParams{
			UserID:    userID,
			DeviceID:  deviceID,
			SyncedSeq: 0,
			Head:      head,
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
	const pullDecodeMargin = 4096
	var cum int64
	for i, r := range dbRows {
		est := int64(len(r.Payload) + len(r.TableName) + len(r.RowID) + 128)
		if maxBytes > 0 && i > 0 && cum+est > maxBytes+pullDecodeMargin {
			hasMore = true
			break
		}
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
			row.Payload = append(json.RawMessage(nil), r.Payload...)
		}
		out = append(out, row)
		cum += est
	}
	if !hasMore && len(out) > 0 {
		lastSeq := out[len(out)-1].ServerSeq
		more, err := q.HasMoreSyncRowsAfter(ctx, db.HasMoreSyncRowsAfterParams{
			UserID:   userID,
			AfterSeq: lastSeq,
		})
		if err != nil {
			return syncsvc.PullPage{}, err
		}
		hasMore = more
	}
	if len(out) == 0 && len(dbRows) > 0 {
		return syncsvc.PullPage{Head: acc.Head, Generation: gen}, syncsvc.ErrPullTooLarge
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
	payloads := make([][]byte, 0, len(rows))
	var metaEst int64
	for _, in := range rows {
		if in.DeletedAt == nil && len(in.Payload) > 0 {
			payloads = append(payloads, in.Payload)
		}
		metaEst += int64(len(in.TableName) + len(in.RowID) + 128)
	}
	incoming, err := q.SyncIncomingRowBytes(ctx, payloads)
	if err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	if incoming+metaEst > syncsvc.MaxAccountBytes {
		return syncsvc.RebaselineResult{}, syncsvc.ErrStorageFull
	}

	if err := q.DeleteSyncRowsByUser(ctx, userID); err != nil {
		return syncsvc.RebaselineResult{}, err
	}
	var head int64
	for _, in := range rows {
		head++
		updatedAt, err := pgTime(in.UpdatedAt)
		if err != nil {
			return syncsvc.RebaselineResult{}, err
		}
		var deletedAt pgtype.Timestamptz
		var payloadBytes []byte
		if in.DeletedAt != nil {
			deletedAt, err = pgTime(*in.DeletedAt)
			if err != nil {
				return syncsvc.RebaselineResult{}, err
			}
		} else {
			payloadBytes = in.Payload
		}
		if err := q.UpsertSyncRow(ctx, db.UpsertSyncRowParams{
			UserID:    userID,
			TableName: string(in.TableName),
			RowID:     in.RowID,
			ServerSeq: head,
			UpdatedAt: updatedAt,
			DeletedAt: deletedAt,
			Payload:   payloadBytes,
		}); err != nil {
			return syncsvc.RebaselineResult{}, err
		}
	}

	updatedAcc, err := q.RebaselineSyncAccount(ctx, db.RebaselineSyncAccountParams{
		UserID: userID,
		Head:   head,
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
			UserID:    userID,
			DeviceID:  deviceID,
			SyncedSeq: head,
			Head:      head,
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

func (s *Store) ReclaimUnreferencedAttachment(ctx context.Context, userID, sha string, before time.Time) error {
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
	_, err = q.ReclaimableAttachment(ctx, db.ReclaimableAttachmentParams{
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
	if err := s.objects.Remove(ctx, objectstore.AttachmentKey(userID, sha)); err != nil {
		return err
	}
	if _, err := q.DeleteAttachment(ctx, db.DeleteAttachmentParams{UserID: userID, Sha256: sha}); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

func (s *Store) TouchDevice(ctx context.Context, userID, deviceID string, position int64) error {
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
	if err := q.TouchSyncDevice(ctx, db.TouchSyncDeviceParams{
		UserID:    userID,
		DeviceID:  deviceID,
		SyncedSeq: position,
		Head:      locked.Head,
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
			DeviceID:  row.DeviceID,
			Alias:     row.Alias,
			SyncedSeq: row.SyncedSeq,
			LastSeen:  row.LastSeen.Time,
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
		DeviceID:  row.DeviceID,
		Alias:     row.Alias,
		SyncedSeq: row.SyncedSeq,
		LastSeen:  row.LastSeen.Time,
	}, nil
}
