package pg

import (
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

func TestApplyPoolOptions(t *testing.T) {
	cfg, err := pgxpool.ParseConfig("postgres://user:pass@127.0.0.1:5432/zhixin?sslmode=disable")
	if err != nil {
		t.Fatalf("ParseConfig: %v", err)
	}
	applyPoolOptions(cfg, Options{
		MaxConns:               20,
		MinConns:               4,
		MaxConnLifetime:        45 * time.Minute,
		MaxConnIdleTime:        10 * time.Minute,
		HealthCheckPeriod:      15 * time.Second,
		StatementTimeout:       30 * time.Second,
		LockTimeout:            10 * time.Second,
		IdleInTxSessionTimeout: 60 * time.Second,
	})
	if cfg.MaxConns != 20 || cfg.MinConns != 4 {
		t.Fatalf("pool size = %d/%d, want 20/4", cfg.MinConns, cfg.MaxConns)
	}
	if cfg.MaxConnLifetime != 45*time.Minute || cfg.MaxConnIdleTime != 10*time.Minute || cfg.HealthCheckPeriod != 15*time.Second {
		t.Fatalf("pool durations = %v/%v/%v", cfg.MaxConnLifetime, cfg.MaxConnIdleTime, cfg.HealthCheckPeriod)
	}
	if got := cfg.ConnConfig.RuntimeParams["statement_timeout"]; got != "30000" {
		t.Fatalf("statement_timeout = %q, want 30000", got)
	}
	if got := cfg.ConnConfig.RuntimeParams["lock_timeout"]; got != "10000" {
		t.Fatalf("lock_timeout = %q, want 10000", got)
	}
	if got := cfg.ConnConfig.RuntimeParams["idle_in_transaction_session_timeout"]; got != "60000" {
		t.Fatalf("idle_in_transaction_session_timeout = %q, want 60000", got)
	}
}
