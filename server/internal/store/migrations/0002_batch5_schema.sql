-- 批 5 服务端表结构升级：建库标记、sync_state 字节计数与协议状态、
-- sync_commit_seen 过期时间列及索引、业务附件引用表（Z1、Z10、Z11、Z12、Z13、Z14）。

CREATE TABLE IF NOT EXISTS server_install (
  id              INTEGER PRIMARY KEY CHECK (id = 1),
  install_id      TEXT NOT NULL,
  initialized_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

INSERT INTO server_install (id, install_id)
VALUES (1, replace(gen_random_uuid()::text, '-', ''))
ON CONFLICT (id) DO NOTHING;

ALTER TABLE sync_state
  ADD COLUMN IF NOT EXISTS bytes_used BIGINT NOT NULL DEFAULT 0 CHECK (bytes_used >= 0),
  ADD COLUMN IF NOT EXISTS protocol_version INTEGER NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS generation BIGINT NOT NULL DEFAULT 0;

UPDATE sync_state AS st
SET
  bytes_used = COALESCE((
    SELECT sum(
      pg_column_size(c.changes)::bigint + octet_length(c.action)
      + octet_length(c.uid) + octet_length(c.device_id)
      + octet_length(c.kind) + 256
    )::bigint
    FROM sync_commit AS c
    WHERE c.user_id = st.user_id
  ), 0),
  protocol_version = COALESCE((
    SELECT max(c.schema_version)
    FROM sync_commit AS c
    WHERE c.user_id = st.user_id
  ), st.protocol_version);

ALTER TABLE sync_commit_seen
  ADD COLUMN IF NOT EXISTS seen_at TIMESTAMPTZ NOT NULL DEFAULT now();

CREATE INDEX IF NOT EXISTS sync_commit_seen_by_seen_at
  ON sync_commit_seen(seen_at);

CREATE TABLE IF NOT EXISTS sync_asset_ref (
  user_id     TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  sha256      TEXT NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$'),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, sha256)
);
