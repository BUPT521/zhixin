-- 保留历史超大行，禁止写入新的超大行。旧行可由已确认的整库重建替换。
ALTER TABLE sync_row ADD COLUMN payload_bytes INTEGER GENERATED ALWAYS AS (COALESCE(octet_length(payload::text), 0)) STORED NOT NULL;
ALTER TABLE sync_row ADD CONSTRAINT sync_row_payload_bytes_check
  CHECK (payload_bytes <= 2097152) NOT VALID;
