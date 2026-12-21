-- 行级游标同步 v2 与设备名册查询（internal/store/schema.sql 的 sync_account、sync_row、
-- sync_device 与 attachment）。
--
-- 参数一律用 sqlc.arg(名字) 或 sqlc.narg(名字)：同一名字在语句中多次出现也只绑定一次。

-- ---- 账号同步状态与行级 LWW 读写 ----

-- name: SyncAccount :one
SELECT user_id, head, generation, updated_at
FROM sync_account
WHERE user_id = sqlc.arg(user_id);

-- name: EnsureSyncAccount :exec
INSERT INTO sync_account (user_id)
VALUES (sqlc.arg(user_id))
ON CONFLICT (user_id) DO NOTHING;

-- name: LockSyncAccount :one
SELECT user_id, head, generation, updated_at
FROM sync_account
WHERE user_id = sqlc.arg(user_id)
FOR UPDATE;

-- name: GetSyncRowForUpdate :batchone
SELECT table_name, row_id, server_seq, updated_at, deleted_at
FROM sync_row
WHERE user_id = sqlc.arg(user_id)
  AND table_name = sqlc.arg(table_name)
  AND row_id = sqlc.arg(row_id)
FOR UPDATE;

-- 写入胜出后的落库。活跃行按 jsonb || 做顶层按键合并：同键以来行为准，来行没有的
-- 旧键与未知键保留，因此 schema 42 之后只加不改，旧客户端少列写入不会抹掉新客户端
-- 写入的新列，新客户端多列写入也不会被旧客户端拒绝。墓碑行（deleted_at 非空）整行
-- 置为墓碑并把 payload 置 NULL，不与历史载荷合并，避免旧键值从墓碑里残留或复活。
-- 是否胜出由事务内的 LWW 判定决定，本语句只处理已经胜出的行。
-- name: UpsertSyncRow :batchexec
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
  payload = CASE
    WHEN EXCLUDED.deleted_at IS NOT NULL THEN NULL
    ELSE COALESCE(sync_row.payload, '{}'::jsonb) || COALESCE(EXCLUDED.payload, '{}'::jsonb)
  END;

-- name: SetSyncAccountHead :exec
UPDATE sync_account
SET head = sqlc.arg(head), updated_at = now()
WHERE user_id = sqlc.arg(user_id);

-- name: RebaselineSyncAccount :one
UPDATE sync_account
SET head = sqlc.arg(head), generation = sync_account.generation + 1, updated_at = now()
WHERE user_id = sqlc.arg(user_id)
RETURNING head, generation, updated_at;

-- name: DeleteSyncRowsByUser :exec
DELETE FROM sync_row
WHERE user_id = sqlc.arg(user_id);

-- name: SyncRowBytes :one
SELECT COALESCE(
  sum(COALESCE(pg_column_size(payload), 0)::bigint + octet_length(table_name) + octet_length(row_id) + 128),
  0
)::bigint
FROM sync_row
WHERE user_id = sqlc.arg(user_id);

-- 增量游标分页拉取：REPEATABLE READ 只读事务内调用，按 (user_id, server_seq)
-- 索引顺序取出单页；至少返回第一条超界行，其余按页预算截止，并发重基线与清空不会
-- 夹在两次读取之间。
-- name: SyncRowsAfterBounded :many
WITH ordered AS (
  SELECT
    table_name, row_id, server_seq, updated_at, deleted_at, payload,
    row_number() OVER (ORDER BY server_seq) AS rn,
    sum(
      octet_length(table_name)::bigint
      + octet_length(row_id)::bigint
      + coalesce(pg_column_size(payload)::bigint, 0)
      + 128
    ) OVER (ORDER BY server_seq)::bigint AS cum_bytes
  FROM sync_row
  WHERE user_id = sqlc.arg(user_id)
    AND server_seq > sqlc.arg(after_seq)
  ORDER BY server_seq
  LIMIT sqlc.arg(page_limit)
)
SELECT table_name, row_id, server_seq, updated_at, deleted_at, payload
FROM ordered
WHERE rn = 1 OR cum_bytes <= sqlc.arg(max_bytes)::bigint + 4096
ORDER BY server_seq;

-- name: HasMoreSyncRowsAfter :one
SELECT EXISTS (
  SELECT 1
  FROM sync_row
  WHERE user_id = sqlc.arg(user_id)
    AND server_seq > sqlc.arg(after_seq)
)::boolean;

-- ---- 未引用附件回收（不依赖 sync_asset_ref） ----

-- 创建时间早于 before 且未在四类声明引用列（material.source_file_hash、
-- material_page.image_hash、question/message.image_hashes_json）里被引用的附件哈希。
-- 拆成三个 NOT EXISTS 以分别命中 sync_row 上的部分表达式索引。
-- name: UnreferencedAttachmentsBefore :many
SELECT a.user_id, a.sha256
FROM attachment a
WHERE a.created_at < sqlc.arg(before)
  AND NOT EXISTS (
    SELECT 1 FROM sync_row r
    WHERE r.user_id = a.user_id
      AND r.deleted_at IS NULL
      AND r.payload IS NOT NULL
      AND r.table_name = 'material'
      AND r.payload->>'source_file_hash' IS NOT NULL
      AND r.payload->>'source_file_hash' = a.sha256
  )
  AND NOT EXISTS (
    SELECT 1 FROM sync_row r
    WHERE r.user_id = a.user_id
      AND r.deleted_at IS NULL
      AND r.payload IS NOT NULL
      AND r.table_name = 'material_page'
      AND r.payload->>'image_hash' IS NOT NULL
      AND r.payload->>'image_hash' = a.sha256
  )
  AND NOT EXISTS (
    SELECT 1 FROM sync_row r
    WHERE r.user_id = a.user_id
      AND r.deleted_at IS NULL
      AND r.payload IS NOT NULL
      AND r.table_name IN ('question', 'message')
      AND r.payload->>'image_hashes_json' IS NOT NULL
      AND r.payload->>'image_hashes_json' <> '[]'
      AND position(a.sha256 in (r.payload->>'image_hashes_json')) > 0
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
    SELECT 1 FROM sync_row r
    WHERE r.user_id = a.user_id
      AND r.deleted_at IS NULL
      AND r.payload IS NOT NULL
      AND r.table_name = 'material'
      AND r.payload->>'source_file_hash' IS NOT NULL
      AND r.payload->>'source_file_hash' = a.sha256
  )
  AND NOT EXISTS (
    SELECT 1 FROM sync_row r
    WHERE r.user_id = a.user_id
      AND r.deleted_at IS NULL
      AND r.payload IS NOT NULL
      AND r.table_name = 'material_page'
      AND r.payload->>'image_hash' IS NOT NULL
      AND r.payload->>'image_hash' = a.sha256
  )
  AND NOT EXISTS (
    SELECT 1 FROM sync_row r
    WHERE r.user_id = a.user_id
      AND r.deleted_at IS NULL
      AND r.payload IS NOT NULL
      AND r.table_name IN ('question', 'message')
      AND r.payload->>'image_hashes_json' IS NOT NULL
      AND r.payload->>'image_hashes_json' <> '[]'
      AND position(a.sha256 in (r.payload->>'image_hashes_json')) > 0
  )
FOR UPDATE OF a;

-- ---- 设备名册（ADR-0048） ----

-- name: TouchSyncDevice :exec
INSERT INTO sync_device (user_id, device_id, synced_seq)
VALUES (
  sqlc.arg(user_id), sqlc.arg(device_id),
  least(sqlc.arg(synced_seq)::bigint, sqlc.arg(head)::bigint)
)
ON CONFLICT (user_id, device_id) DO UPDATE
SET synced_seq = least(greatest(sync_device.synced_seq, EXCLUDED.synced_seq), sqlc.arg(head)::bigint),
    last_seen = now()
WHERE least(greatest(sync_device.synced_seq, EXCLUDED.synced_seq), sqlc.arg(head)::bigint) > sync_device.synced_seq;

-- name: ListSyncDevices :many
SELECT device_id, alias, synced_seq, last_seen
FROM sync_device
WHERE user_id = sqlc.arg(user_id)
ORDER BY last_seen DESC, device_id
LIMIT sqlc.arg(row_limit);

-- name: RenameSyncDevice :one
UPDATE sync_device
SET alias = sqlc.arg(alias)
WHERE user_id = sqlc.arg(user_id) AND device_id = sqlc.arg(device_id)
RETURNING device_id, alias, synced_seq, last_seen;

-- name: ResetSyncDevicesOnRebaseline :exec
UPDATE sync_device
SET synced_seq = CASE WHEN device_id = sqlc.arg(device_id) THEN sqlc.arg(head)::bigint ELSE 0 END,
    last_seen = CASE WHEN device_id = sqlc.arg(device_id) THEN now() ELSE last_seen END
WHERE user_id = sqlc.arg(user_id);

-- name: DeleteSyncDevices :exec
DELETE FROM sync_device
WHERE user_id = sqlc.arg(user_id);
