-- 停止旧版写入后执行一次，按最终行（含墓碑）回填。
BEGIN;
ALTER TABLE sync_account ADD COLUMN used_bytes BIGINT NOT NULL DEFAULT 0 CHECK (used_bytes >= 0);
UPDATE sync_account a SET used_bytes = totals.bytes
FROM (
  SELECT user_id, sum(payload_bytes::bigint + octet_length(table_name) + octet_length(row_id) + 128)::bigint AS bytes
  FROM sync_row GROUP BY user_id
) totals WHERE totals.user_id = a.user_id;
COMMIT;
