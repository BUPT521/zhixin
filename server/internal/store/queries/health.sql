-- name: ReadLLMHealth :many
SELECT * FROM llm_health WHERE scope_key = ANY($1::text[]);

-- name: EnsureLLMHealth :exec
INSERT INTO llm_health (scope_key)
SELECT unnest($1::text[]) AS k ORDER BY k
ON CONFLICT DO NOTHING;

-- name: LockLLMHealth :many
SELECT * FROM llm_health WHERE scope_key = ANY($1::text[])
ORDER BY scope_key FOR UPDATE;

-- name: HealthClock :one
SELECT clock_timestamp()::timestamptz;

-- name: SaveLLMHealth :exec
UPDATE llm_health SET failures = $2, cooling_until = $3, probe_until = $4,
recovered_at = $5, capacity = $6, generation = $7, last_error = $8, last_error_at = $9, last_success_at = $10
WHERE scope_key = $1;
