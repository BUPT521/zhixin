package pg

import (
	"context"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgtype"

	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/store/db"
)

var _ llmproxy.HealthStore = (*Store)(nil)

func healthRecords(rows []db.LlmHealth) map[string]llmproxy.HealthRecord {
	records := make(map[string]llmproxy.HealthRecord, len(rows))
	for _, row := range rows {
		records[row.ScopeKey] = llmproxy.HealthRecord{
			Capacity: row.Capacity, RecoveredAt: row.RecoveredAt.Time,
			Failures: int(row.Failures), CoolingUntil: row.CoolingUntil.Time, ProbeUntil: row.ProbeUntil.Time,
			Generation: row.Generation, LastError: row.LastError, LastErrorAt: row.LastErrorAt.Time, LastSuccessAt: row.LastSuccessAt.Time,
		}
	}
	return records
}

func (s *Store) ReadHealth(ctx context.Context, keys []string) (map[string]llmproxy.HealthRecord, error) {
	rows, err := s.q.ReadLLMHealth(ctx, keys)
	if err != nil {
		return nil, err
	}
	return healthRecords(rows), nil
}

func healthTimestamp(t time.Time) pgtype.Timestamptz {
	return pgtype.Timestamptz{Time: t, Valid: !t.IsZero()}
}

func (s *Store) UpdateHealth(ctx context.Context, keys []string, apply func(time.Time, map[string]llmproxy.HealthRecord)) error {
	return pgx.BeginFunc(ctx, s.pool, func(tx pgx.Tx) error {
		q := s.q.WithTx(tx)
		// 首次写入和加锁都按同一顺序执行，避免同时试探同一来源的不同路由时互相等待。
		if err := q.EnsureLLMHealth(ctx, keys); err != nil {
			return err
		}
		rows, err := q.LockLLMHealth(ctx, keys)
		if err != nil {
			return err
		}
		now, err := q.HealthClock(ctx)
		if err != nil {
			return err
		}
		records := healthRecords(rows)
		apply(now.Time, records)
		for _, row := range rows {
			r := records[row.ScopeKey]
			next := db.SaveLLMHealthParams{
				Capacity: r.Capacity, RecoveredAt: healthTimestamp(r.RecoveredAt),
				ScopeKey:      row.ScopeKey,
				Failures:      int32(r.Failures),
				CoolingUntil:  healthTimestamp(r.CoolingUntil),
				ProbeUntil:    healthTimestamp(r.ProbeUntil),
				Generation:    r.Generation,
				LastError:     r.LastError,
				LastErrorAt:   healthTimestamp(r.LastErrorAt),
				LastSuccessAt: healthTimestamp(r.LastSuccessAt),
			}
			if next == db.SaveLLMHealthParams(row) {
				continue
			}
			if err := q.SaveLLMHealth(ctx, next); err != nil {
				return err
			}
		}
		return nil
	})
}
