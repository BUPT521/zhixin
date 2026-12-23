-- name: ReadPDFPages :many
SELECT page_no, (CASE WHEN sum(octet_length(payload)) OVER () <= 67108864 THEN payload ELSE NULL END)::bytea AS payload FROM pdf_page_cache
WHERE sha256 = $1 AND profile = $2 AND page_no BETWEEN sqlc.arg(first_page) AND sqlc.arg(last_page)
ORDER BY page_no;

-- name: SavePDFPage :exec
INSERT INTO pdf_page_cache (sha256, profile, page_no, payload)
VALUES ($1, $2, $3, $4)
ON CONFLICT (sha256, profile, page_no) DO NOTHING;
