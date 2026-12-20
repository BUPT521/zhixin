-- 附件索引（internal/store/schema.sql 的 attachment）。
--
-- 字节在对象存储里，这里只记“这个账号有这份内容、占多少字节”。账号总量配额按
-- 它求和。参数一律用 sqlc.arg(名字)，与 backup.sql 的约定相同。

-- 幂等写入：同一账号相同内容已经有一行时保留原行与字节大小。
-- name: InsertAttachment :execrows
INSERT INTO attachment (user_id, sha256, size)
VALUES (sqlc.arg(user_id), sqlc.arg(sha256), sqlc.arg(size))
ON CONFLICT (user_id, sha256) DO NOTHING;

-- 重传沿用原配额，同时使先前的缺失判定失效。
-- name: RenewAttachment :execrows
UPDATE attachment SET probe_at = GREATEST(clock_timestamp(), probe_at + interval '1 microsecond')
WHERE user_id = sqlc.arg(user_id) AND sha256 = sqlc.arg(sha256);

-- 批量核对这个账号已经有哪些附件索引行，供客户端在同步上传前一次查清缺失的
-- 哈希，避免逐个发 HEAD 请求（Z8）。
-- name: ExistingAttachments :many
SELECT sha256
FROM attachment
WHERE user_id = sqlc.arg(user_id)
  AND sha256 = ANY(sqlc.arg(shas)::text[]);

-- 账号已用总量：没有行时返回 0，调用方不必区分“空账号”与“没有行”。
-- name: SumAttachmentBytes :one
SELECT COALESCE(SUM(size), 0)::bigint AS used
FROM attachment
WHERE user_id = sqlc.arg(user_id);

-- name: DeleteAttachment :execrows
DELETE FROM attachment
WHERE user_id = sqlc.arg(user_id) AND sha256 = sqlc.arg(sha256);

-- name: DeleteAttachments :exec
DELETE FROM attachment
WHERE user_id = sqlc.arg(user_id);

-- 全部附件索引行的 (账号, 哈希)，供对象存储对账：attachments/ 下在库里找不到
-- 对应行的对象是遗留字节，见 ADR-0037。
-- name: ListAllAttachments :many
SELECT user_id, sha256 FROM attachment;

-- 先领取最久未核对的一批，事务结束后才访问对象存储。
-- name: StaleAttachmentRows :many
WITH pending AS (
  SELECT user_id, sha256
  FROM attachment
  WHERE COALESCE(probe_at, created_at) < sqlc.arg(before)::timestamptz
  ORDER BY COALESCE(probe_at, created_at), user_id, sha256
  LIMIT sqlc.arg(row_limit)::int
  FOR UPDATE SKIP LOCKED
)
UPDATE attachment AS a SET probe_at = clock_timestamp()
FROM pending AS p
WHERE a.user_id = p.user_id AND a.sha256 = p.sha256
RETURNING a.user_id, a.sha256, a.probe_at;

-- 只删除本轮领取后没有重新预留或再次领取的行。
-- name: DropProbedAttachment :execrows
DELETE FROM attachment
WHERE user_id = sqlc.arg(user_id) AND sha256 = sqlc.arg(sha256)
  AND probe_at = sqlc.arg(probe_at);

-- 预留配额前锁住账号行（复用 auth.sql 的 LockUser ... FOR NO KEY UPDATE）：同一账号的
-- 两次上传因此排队，求和与写入不会同时读到旧的已用量。账号行不存在时返回零行，
-- 存储层按账号不存在处理。
