ALTER TABLE attachment ADD COLUMN probe_at TIMESTAMPTZ;
CREATE INDEX attachment_probe_idx ON attachment (COALESCE(probe_at, created_at), user_id, sha256);
