-- name: ReadPDFPages :many
SELECT page_no, (CASE WHEN sum(octet_length(payload)) OVER () <= 67108864 THEN payload ELSE NULL END)::bytea AS payload FROM pdf_page_cache
WHERE sha256 = $1 AND profile = $2 AND page_no BETWEEN sqlc.arg(first_page) AND sqlc.arg(last_page)
  AND expires_at > now()
ORDER BY page_no;

-- name: SavePDFPage :exec
INSERT INTO pdf_page_cache (sha256, profile, page_no, owner_id, payload, expires_at)
VALUES ($1, $2, $3, $4, $5, now() + interval '7 days')
ON CONFLICT (sha256, profile, page_no) DO UPDATE
SET owner_id = EXCLUDED.owner_id, payload = EXCLUDED.payload, expires_at = EXCLUDED.expires_at
WHERE pdf_page_cache.expires_at <= now();

-- name: PrunePDFPages :exec
DELETE FROM pdf_page_cache WHERE expires_at <= now();
