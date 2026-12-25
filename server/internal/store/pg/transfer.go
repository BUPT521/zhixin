package pg

import (
	"context"
	"time"

	"github.com/BUPT521/zhixin/server/internal/store/db"
	"github.com/jackc/pgx/v5/pgtype"
)

// 同方向的事务都要更新同一条全站记录。先在进程内等候，避免等行锁时占满连接池。
// 进程间的互斥和额度校验仍由 PostgreSQL 保证。
func (s *Store) enterTransfer(ctx context.Context, direction string) (func(), error) {
	gate := s.transferUpload
	if direction == "download" {
		gate = s.transferDownload
	}
	select {
	case gate <- struct{}{}:
		return func() { <-gate }, nil
	case <-ctx.Done():
		return nil, ctx.Err()
	}
}

// ReserveTransfer 在同一事务内先锁全站再锁账号。仅在两项都满足时提交，
// 事务不跨越文件读写。进程异常退出时未退还的预留在下一自然日失效。
func (s *Store) ReserveTransfer(ctx context.Context, userID, direction string, day time.Time, n, limit, globalLimit int64) (bool, error) {
	if n <= 0 || n > min(limit, globalLimit) {
		return false, nil
	}
	leave, err := s.enterTransfer(ctx, direction)
	if err != nil {
		return false, err
	}
	defer leave()
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return false, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)
	d := pgtype.Date{Time: day.UTC(), Valid: true}
	rows, err := q.ReserveTransfer(ctx, db.ReserveTransferParams{Day: d, Direction: direction, UserID: userID, UsedBytes: n, ByteLimit: limit, GlobalLimit: globalLimit})
	if err != nil || rows == 0 {
		return false, err
	}
	err = tx.Commit(ctx)
	return err == nil, err
}

func (s *Store) ReleaseTransfer(ctx context.Context, userID, direction string, day time.Time, n int64) error {
	if n <= 0 {
		return nil
	}
	leave, err := s.enterTransfer(ctx, direction)
	if err != nil {
		return err
	}
	defer leave()
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := s.q.WithTx(tx)
	d := pgtype.Date{Time: day.UTC(), Valid: true}
	if err = q.RefundGlobalTransfer(ctx, db.RefundGlobalTransferParams{Day: d, Direction: direction, Refund: n}); err != nil {
		return err
	}
	if err = q.RefundAccountTransfer(ctx, db.RefundAccountTransferParams{Day: d, Direction: direction, UserID: userID, Refund: n}); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

func (s *Store) PruneTransfers(ctx context.Context, before time.Time) error {
	d := pgtype.Date{Time: before.UTC(), Valid: true}
	if err := s.q.PruneGlobalTransfers(ctx, d); err != nil {
		return err
	}
	return s.q.PruneAccountTransfers(ctx, d)
}
