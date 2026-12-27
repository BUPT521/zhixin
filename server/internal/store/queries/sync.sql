-- 行级游标同步 v2 与设备名册查询（internal/store/schema.sql 的 sync_account、sync_row、
-- sync_device 与 attachment）。
--
-- 参数一律用 sqlc.arg(名字) 或 sqlc.narg(名字)：同一名字在语句中多次出现也只绑定一次。

-- ---- 账号同步状态与行级 LWW 读写 ----

-- name: SyncAccount :one
SELECT user_id, head, generation, updated_at, used_bytes
FROM sync_account
WHERE user_id = sqlc.arg(user_id);

-- name: EnsureSyncAccount :exec
INSERT INTO sync_account (user_id)
VALUES (sqlc.arg(user_id))
ON CONFLICT (user_id) DO NOTHING;

-- name: LockSyncAccount :one
SELECT user_id, head, generation, updated_at, used_bytes
FROM sync_account
WHERE user_id = sqlc.arg(user_id)
FOR UPDATE;

-- name: GetSyncRowForUpdate :batchone
SELECT table_name, row_id, server_seq, updated_at, deleted_at,
  (payload_bytes::bigint + octet_length(table_name) + octet_length(row_id) + 128)::bigint AS row_bytes
FROM sync_row
WHERE user_id = sqlc.arg(user_id)
  AND table_name = sqlc.arg(table_name)
  AND row_id = sqlc.arg(row_id)
FOR UPDATE;

-- 胜出的行替换完整载荷，墓碑由调用方传入 NULL。
-- name: UpsertSyncRow :batchone
INSERT INTO sync_row (
  user_id, table_name, row_id, server_seq, updated_at, deleted_at, payload
)
VALUES (
  sqlc.arg(user_id), sqlc.arg(table_name), sqlc.arg(row_id),
  sqlc.arg(server_seq), sqlc.arg(updated_at), sqlc.narg(deleted_at), sqlc.narg(payload)
)
ON CONFLICT (user_id, table_name, row_id) DO UPDATE SET
  server_seq = EXCLUDED.server_seq,
  updated_at = EXCLUDED.updated_at,
  deleted_at = EXCLUDED.deleted_at,
  payload = EXCLUDED.payload
RETURNING (payload_bytes::bigint + octet_length(table_name) + octet_length(row_id) + 128)::bigint AS row_bytes;

-- 只核对本事务新写入的序号。触发器已按最终载荷刷新引用，旧版本和墓碑无需原件。
-- 逐行查到首个缺件即停，避免通用计划在小批推送时扫描账号的全部附件引用。
-- name: HasUnreadySyncAttachment :one
SELECT EXISTS (
  SELECT 1
  FROM sync_row r
  CROSS JOIN LATERAL (
    SELECT 1 FROM sync_row_asset ref
    WHERE ref.user_id = r.user_id AND ref.table_name = r.table_name AND ref.row_id = r.row_id
      AND NOT EXISTS (
        SELECT 1 FROM attachment a
        WHERE a.user_id = ref.user_id AND a.sha256 = ref.sha256 AND a.ready
      )
    LIMIT 1
  ) missing
  WHERE r.user_id = sqlc.arg(user_id)
    AND r.server_seq BETWEEN sqlc.arg(first_seq) AND sqlc.arg(last_seq)
)::boolean;

-- name: SetSyncAccountHead :exec
UPDATE sync_account
SET head = sqlc.arg(head), used_bytes = sqlc.arg(used_bytes), updated_at = now()
WHERE user_id = sqlc.arg(user_id);

-- name: RebaselineSyncAccount :one
UPDATE sync_account
SET head = sqlc.arg(head), used_bytes = sqlc.arg(used_bytes), generation = sync_account.generation + 1, updated_at = now()
WHERE user_id = sqlc.arg(user_id)
RETURNING head, generation, updated_at;

-- name: DeleteSyncRowsByUser :exec
DELETE FROM sync_row
WHERE user_id = sqlc.arg(user_id);

-- ---- 两阶段分块重建云端 ----

-- 会话编号由数据库生成；开始时确认的世代与头游标留在会话行上，提交时重新核对。
-- name: ClearExpiredRebaselineForUser :exec
DELETE FROM sync_rebaseline_session
WHERE user_id = sqlc.arg(user_id) AND expires_at <= sqlc.arg(cutoff);

-- name: CountRebaselineSessions :one
SELECT count(*)::bigint FROM sync_rebaseline_session WHERE user_id = sqlc.arg(user_id);

-- name: CreateRebaselineSession :one
INSERT INTO sync_rebaseline_session (
  user_id, session_id, expected_generation, expected_head, expires_at
)
VALUES (
  sqlc.arg(user_id), gen_random_uuid(),
  sqlc.arg(expected_generation), sqlc.arg(expected_head), sqlc.arg(expires_at)
)
RETURNING session_id, expires_at;

-- name: GetRebaselineSessionForUpdate :one
SELECT user_id, session_id, expected_generation, expected_head, created_at, expires_at
FROM sync_rebaseline_session
WHERE user_id = sqlc.arg(user_id) AND session_id = sqlc.arg(session_id)
FOR UPDATE;

-- 追加前只查主键索引中的最后位置，无需再次读取所有暂存载荷。
-- name: RebaselineLastPosition :one
SELECT COALESCE(max(position), 0)::bigint
FROM sync_rebaseline_staging
WHERE user_id = sqlc.arg(user_id) AND session_id = sqlc.arg(session_id);

-- 追加后按 JSONB 文本字节数同时核对单行与会话上限，每条载荷只转换一次。
-- name: RebaselineStagingStats :one
WITH sizes AS MATERIALIZED (
  SELECT COALESCE(octet_length(payload::text), 0) AS payload_bytes,
         octet_length(table_name) + octet_length(row_id) + 128 AS metadata_bytes
  FROM sync_rebaseline_staging
  WHERE user_id = sqlc.arg(user_id) AND session_id = sqlc.arg(session_id)
)
SELECT
  count(*)::bigint AS row_count,
  COALESCE(max(payload_bytes), 0)::bigint AS max_payload_bytes,
  COALESCE(sum(payload_bytes + metadata_bytes), 0)::bigint AS bytes
FROM sizes;

-- name: InsertRebaselineStagingRows :batchexec
INSERT INTO sync_rebaseline_staging (
  user_id, session_id, position, table_name, row_id, updated_at, deleted_at, payload
)
VALUES (
  sqlc.arg(user_id), sqlc.arg(session_id), sqlc.arg(position),
  sqlc.arg(table_name), sqlc.arg(row_id), sqlc.arg(updated_at),
  sqlc.narg(deleted_at), sqlc.narg(payload)
);

-- 提交时按暂存顺序取出全部行，在 Go 里用与单步重建相同的批内 LWW 去重规则处理，
-- 再按顺序写入 sync_row。
-- name: ListRebaselineStagingRows :many
SELECT table_name, row_id, updated_at, deleted_at, payload
FROM sync_rebaseline_staging
WHERE user_id = sqlc.arg(user_id) AND session_id = sqlc.arg(session_id)
ORDER BY position;

-- name: DeleteRebaselineSession :exec
DELETE FROM sync_rebaseline_session
WHERE user_id = sqlc.arg(user_id) AND session_id = sqlc.arg(session_id);

-- name: DeleteExpiredRebaselineSessions :execrows
DELETE FROM sync_rebaseline_session
WHERE expires_at <= sqlc.arg(now);

-- 清除云端数据时丢弃该账号所有未提交的分块重建会话。
-- name: DeleteRebaselineSessionsByUser :exec
DELETE FROM sync_rebaseline_session
WHERE user_id = sqlc.arg(user_id);

-- 仅供核对计数，写入路径按差额累计。
-- name: SyncRowBytes :one
SELECT COALESCE(
  sum(payload_bytes::bigint + octet_length(table_name) + octet_length(row_id) + 128),
  0
)::bigint
FROM sync_row
WHERE user_id = sqlc.arg(user_id);

-- 按胜出行 JSON 的字节数分页，超出预算的行及后续行均不传给客户端。
-- name: SyncRowsAfterBounded :many
WITH ordered AS (
  SELECT
    table_name, row_id, server_seq, updated_at, deleted_at, payload,
    sum(
      octet_length(table_name)::bigint
      + octet_length(row_id)::bigint
      + payload_bytes::bigint
      + 128
    ) OVER (ORDER BY server_seq ROWS UNBOUNDED PRECEDING)::bigint AS cum_bytes
  FROM sync_row
  WHERE user_id = sqlc.arg(user_id)
    AND server_seq > sqlc.arg(after_seq)
  ORDER BY server_seq
  LIMIT sqlc.arg(page_limit)
)
SELECT table_name, row_id, server_seq, updated_at, deleted_at, payload
FROM ordered
WHERE cum_bytes <= sqlc.arg(max_bytes)::bigint
ORDER BY server_seq;

-- name: HasMoreSyncRowsAfter :one
SELECT EXISTS (
  SELECT 1
  FROM sync_row
  WHERE user_id = sqlc.arg(user_id)
    AND server_seq > sqlc.arg(after_seq)
)::boolean;

-- 候选扫描和加锁复核使用相同的账号级引用索引。
-- name: UnreferencedAttachmentsBefore :many
SELECT a.user_id, a.sha256
FROM attachment a
WHERE a.created_at < sqlc.arg(before)
  AND NOT EXISTS (
    SELECT 1 FROM sync_row_asset r
    WHERE r.user_id = a.user_id AND r.sha256 = a.sha256
  )
ORDER BY a.created_at, a.user_id, a.sha256
LIMIT sqlc.arg(row_limit);

-- 回收前加行锁复核：仍在宽限期之外，且当前没有任何活跃 sync_row 引用该哈希。
-- 一并返回代次，删除索引行时按同一代次核对。
-- name: ReclaimableAttachment :one
SELECT a.sha256, a.generation
FROM attachment a
JOIN sync_account s ON s.user_id = a.user_id
WHERE a.user_id = sqlc.arg(user_id)
  AND a.sha256 = sqlc.arg(sha256)
  AND a.created_at < sqlc.arg(before)
  AND NOT EXISTS (
    SELECT 1 FROM sync_row_asset r
    WHERE r.user_id = a.user_id AND r.sha256 = a.sha256
  )
FOR UPDATE OF a;

-- ---- 设备名册（ADR-0048） ----

-- name: PruneInactiveSyncDevices :exec
DELETE FROM sync_device WHERE last_seen < now() - interval '180 days';

-- name: SyncDeviceCurrent :one
SELECT EXISTS (
  SELECT FROM sync_device d JOIN sync_account a USING (user_id)
  WHERE d.user_id = sqlc.arg(user_id) AND d.device_id = sqlc.arg(device_id)
    AND d.schema_version = sqlc.arg(schema_version)
    AND d.last_seen >= now() - interval '5 minutes'
    AND d.synced_seq = least(greatest(d.synced_seq, sqlc.arg(synced_seq)::bigint), a.head)
)::boolean AS current_device;

-- 写入前已锁定 sync_account。已登记的设备仍可更新，新增设备每小时至多十台；
-- 仅当游标变化、结构版本变化或超过五分钟未更新活跃时间时改写已有行，减少无意义写放大。
-- name: TouchSyncDevice :exec
INSERT INTO sync_device (user_id, device_id, synced_seq, schema_version)
SELECT sqlc.arg(user_id)::text, sqlc.arg(device_id)::text,
  least(sqlc.arg(synced_seq)::bigint, sqlc.arg(head)::bigint),
  sqlc.arg(schema_version)::integer
WHERE EXISTS (
  SELECT 1 FROM sync_device WHERE user_id = sqlc.arg(user_id) AND device_id = sqlc.arg(device_id)
) OR (
  SELECT count(*) < 50 AND count(*) FILTER (WHERE first_seen > now() - interval '1 hour') < 10
  FROM sync_device WHERE user_id = sqlc.arg(user_id)
)
ON CONFLICT (user_id, device_id) DO UPDATE
SET synced_seq = least(greatest(sync_device.synced_seq, EXCLUDED.synced_seq), sqlc.arg(head)::bigint),
    schema_version = EXCLUDED.schema_version,
    last_seen = now()
WHERE least(greatest(sync_device.synced_seq, EXCLUDED.synced_seq), sqlc.arg(head)::bigint) IS DISTINCT FROM sync_device.synced_seq
   OR sync_device.schema_version IS DISTINCT FROM EXCLUDED.schema_version
   OR sync_device.last_seen < now() - interval '5 minutes';

-- name: ListSyncDevices :many
SELECT device_id, alias, synced_seq, schema_version, last_seen
FROM sync_device
WHERE user_id = sqlc.arg(user_id)
ORDER BY last_seen DESC, device_id
LIMIT sqlc.arg(row_limit);

-- name: RenameSyncDevice :one
UPDATE sync_device
SET alias = sqlc.arg(alias)
WHERE user_id = sqlc.arg(user_id) AND device_id = sqlc.arg(device_id)
RETURNING device_id, alias, synced_seq, schema_version, last_seen;

-- name: ResetSyncDevicesOnRebaseline :exec
UPDATE sync_device
SET synced_seq = CASE WHEN device_id = sqlc.arg(device_id) THEN sqlc.arg(head)::bigint ELSE 0 END,
    last_seen = CASE WHEN device_id = sqlc.arg(device_id) THEN now() ELSE last_seen END
WHERE user_id = sqlc.arg(user_id);

-- name: DeleteSyncDevices :exec
DELETE FROM sync_device
WHERE user_id = sqlc.arg(user_id);
