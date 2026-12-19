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
generation = $5, last_error = $6, last_error_at = $7, last_success_at = $8
WHERE scope_key = $1;
