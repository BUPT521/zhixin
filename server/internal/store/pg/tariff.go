package pg

import (
	"context"
	"crypto/rand"
	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/jackc/pgx/v5"
	"math"
)

const currentTariffSQL = `SELECT version,input_points,cached_input_points,output_points,peak_multiplier,embedding_points,pdf_page_units FROM llm_tariff ORDER BY activated_at DESC,version DESC LIMIT 1`

func scanTariff(row pgx.Row) (v api.UserTariff, err error) {
	var units int64
	err = row.Scan(&v.Version, &v.InputPoints, &v.CachedInputPoints, &v.OutputPoints, &v.PeakMultiplier, &v.EmbeddingPoints, &units)
	v.ImageTokens = 2048
	v.PdfPagePoints = float64(units) / float64(config.PointUnits)
	return
}
func (s *Store) CurrentTariff(ctx context.Context) (api.UserTariff, error) {
	return scanTariff(s.pool.QueryRow(ctx, currentTariffSQL))
}
func (s *Store) PublishTariff(ctx context.Context, v api.UserTariff) (api.UserTariff, error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return v, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	if _, err = tx.Exec(ctx, "LOCK TABLE llm_tariff IN SHARE ROW EXCLUSIVE MODE"); err != nil {
		return v, err
	}
	current, err := scanTariff(tx.QueryRow(ctx, currentTariffSQL))
	if err != nil {
		return v, err
	}
	if current.Version != v.Version {
		return v, llmproxy.ErrTaskConflict
	}
	v.Version = rand.Text()
	_, err = tx.Exec(ctx, `INSERT INTO llm_tariff(version,input_points,cached_input_points,output_points,peak_multiplier,embedding_points,pdf_page_units) VALUES ($1,$2,$3,$4,$5,$6,$7)`, v.Version, v.InputPoints, v.CachedInputPoints, v.OutputPoints, v.PeakMultiplier, v.EmbeddingPoints, int64(math.Round(v.PdfPagePoints*float64(config.PointUnits))))
	if err != nil {
		return v, err
	}
	return v, tx.Commit(ctx)
}

// Store only the request identity, peak snapshot and rate version, never the transcript.
func (s *Store) TaskTariff(ctx context.Context, user, key, id, model, purpose, day string, peak bool) (v api.UserTariff, original string, originalPeak bool, err error) {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return v, day, peak, err
	}
	defer func() { _ = tx.Rollback(ctx) }()
	_, err = tx.Exec(ctx, `INSERT INTO llm_task(user_id,api_key_id,task_id,purpose,model,day,is_peak,price_version)
 SELECT $1,$2,$3,$4,$5,$6::text::date,$7,version FROM llm_tariff ORDER BY activated_at DESC,version DESC LIMIT 1
 ON CONFLICT DO NOTHING`, user, key, id, purpose, model, day, peak)
	if err != nil {
		return v, day, peak, err
	}
	var units int64
	err = tx.QueryRow(ctx, `SELECT to_char(t.day,'YYYY-MM-DD'),t.is_peak,p.version,p.input_points,p.cached_input_points,p.output_points,p.peak_multiplier,p.embedding_points,p.pdf_page_units
 FROM llm_task t JOIN llm_tariff p ON p.version=t.price_version
 WHERE user_id=$1 AND api_key_id=$2 AND task_id=$3 AND model=$4 AND purpose=$5 AND created_at>now()-interval '24 hours'`, user, key, id, model, purpose).Scan(&original, &originalPeak, &v.Version, &v.InputPoints, &v.CachedInputPoints, &v.OutputPoints, &v.PeakMultiplier, &v.EmbeddingPoints, &units)
	if err == pgx.ErrNoRows {
		return v, day, peak, llmproxy.ErrTaskConflict
	}
	if err != nil {
		return v, day, peak, err
	}
	v.ImageTokens = 2048
	v.PdfPagePoints = float64(units) / float64(config.PointUnits)
	return v, original, originalPeak, tx.Commit(ctx)
}

var _ llmproxy.TariffStore = (*Store)(nil)
