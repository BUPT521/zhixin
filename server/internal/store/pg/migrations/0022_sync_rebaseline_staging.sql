-- 两阶段分块重建云端的暂存会话与暂存行。schema 43 的 link 表让整库行数明显上涨，
-- 单次 50000 行、32 MiB 的请求不再够用；分块上传把行先写进暂存表，提交时在账号锁内
-- 重新核对世代与头游标，再原子替换 sync_row。
--
-- 暂存行以 (user_id, session_id, position) 为主键，position 由服务端按到达顺序编号；
-- 会话过期或提交成功之后，暂存行随会话行级联删除。
CREATE TABLE sync_rebaseline_session (
  user_id             TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  session_id          UUID NOT NULL,
  expected_generation BIGINT NOT NULL,
  expected_head       BIGINT NOT NULL,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at          TIMESTAMPTZ NOT NULL,
  PRIMARY KEY (user_id, session_id)
);
CREATE INDEX sync_rebaseline_session_expiry_idx ON sync_rebaseline_session (user_id, expires_at);

CREATE TABLE sync_rebaseline_staging (
  user_id     TEXT NOT NULL,
  session_id  UUID NOT NULL,
  position    BIGINT NOT NULL,
  table_name  TEXT NOT NULL,
  row_id      TEXT NOT NULL,
  updated_at  TIMESTAMPTZ NOT NULL,
  deleted_at  TIMESTAMPTZ,
  payload     JSONB,
  PRIMARY KEY (user_id, session_id, position),
  FOREIGN KEY (user_id, session_id)
    REFERENCES sync_rebaseline_session(user_id, session_id) ON DELETE CASCADE
);
