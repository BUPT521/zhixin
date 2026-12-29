-- 为既有数据库增加本地赠送购买额度池（ADR-0195）。
-- 升级前请先备份数据库，并在停写或确认旧程序不会继续写入后执行一次。
-- 注意：服务端 check-schema 会拒绝存在 schema.sql 以外的表；执行本脚本后，
-- 旧版程序无法直接通过预检启动。如需回退旧版程序，必须先确认两张新表为空
-- （无发放与消耗记录）后手工删除，或从升级前备份恢复。
BEGIN;

CREATE TABLE IF NOT EXISTS point_grant (
  id         TEXT PRIMARY KEY,
  user_id    TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  request_id TEXT NOT NULL CHECK (request_id <> ''),
  points     BIGINT NOT NULL CHECK (points > 0 AND points <= 1000000),
  note       TEXT NOT NULL DEFAULT '',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (user_id, request_id)
);

CREATE INDEX IF NOT EXISTS point_grant_by_user
  ON point_grant (user_id, created_at DESC, id DESC);

CREATE TABLE IF NOT EXISTS point_grant_spend (
  user_id       TEXT NOT NULL REFERENCES app_user(id) ON DELETE CASCADE,
  day           DATE NOT NULL,
  points        BIGINT NOT NULL DEFAULT 0 CHECK (points >= 0),
  waived_points BIGINT NOT NULL DEFAULT 0 CHECK (waived_points >= 0),
  updated_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, day)
);

COMMIT;
