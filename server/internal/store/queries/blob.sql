-- 附件索引（internal/store/schema.sql 的 attachment）。
--
-- 字节在对象存储里，这里只记“这个账号有这份内容、占多少字节”。账号总量配额按
-- 它求和。参数一律用 sqlc.arg(名字)，与 backup.sql 的约定相同。

-- 写入新索引并返回代次；在并发插入冲突下改为推进代次并刷新宽限期与核对时刻。
-- name: InsertAttachment :one
INSERT INTO attachment (user_id, sha256, size, generation)
VALUES (sqlc.arg(user_id), sqlc.arg(sha256), sqlc.arg(size), 1)
ON CONFLICT (user_id, sha256) DO UPDATE SET
  probe_at = GREATEST(clock_timestamp(), attachment.probe_at + interval '1 microsecond'),
  created_at = GREATEST(attachment.created_at, clock_timestamp()),
  generation = attachment.generation + 1
RETURNING generation;

-- 重传沿用原配额，同时推进代次、刷新孤儿回收宽限期并使先前的缺失判定失效。
-- name: RenewAttachment :one
UPDATE attachment SET
  probe_at = GREATEST(clock_timestamp(), probe_at + interval '1 microsecond'),
  created_at = GREATEST(created_at, clock_timestamp()),
  generation = generation + 1
WHERE user_id = sqlc.arg(user_id) AND sha256 = sqlc.arg(sha256)
RETURNING generation;

-- 预留计入配额，但对象写入成功后才供客户端查重。
-- name: MarkAttachmentReady :execrows
UPDATE attachment SET ready = true
WHERE user_id = sqlc.arg(user_id) AND sha256 = sqlc.arg(sha256)
  AND size = sqlc.arg(size);

-- 只有预留未确认的少数行需要到对象存储核实，避免写对象后进程中断留下未确认的索引。
-- name: ExistingAttachments :many
SELECT sha256, size, ready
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

-- 按预留代次条件删除：并发重传已经推进代次时不删新预留的索引行。
-- name: DeleteAttachmentByGeneration :execrows
DELETE FROM attachment
WHERE user_id = sqlc.arg(user_id)
  AND sha256 = sqlc.arg(sha256)
  AND generation = sqlc.arg(generation);

-- name: DeleteAttachments :exec
DELETE FROM attachment
WHERE user_id = sqlc.arg(user_id);

-- 全部附件索引行的 (账号, 哈希)，供对象存储对账：attachments/ 下在库里找不到
-- 对应行的对象是遗留字节，见 ADR-0037。
-- name: ListAllAttachments :many
SELECT user_id, sha256 FROM attachment;

-- 判断 attachment 表是否至少存在一行，供后台对账在空库保护时避免全表扫描。
-- name: HasAnyAttachment :one
SELECT EXISTS (SELECT 1 FROM attachment);

-- 按一批 (账号, 哈希) 回查仍登记的附件索引行，供后台对账按页核对 attachments/
-- 前缀；主键是 (user_id, sha256)，两列等长展开逐对匹配避免交叉积。
-- name: ExistingAttachmentsBatch :many
WITH keys AS (
  SELECT
    unnest(sqlc.arg(user_ids)::text[]) AS user_id,
    unnest(sqlc.arg(shas)::text[]) AS sha256
)
SELECT a.user_id, a.sha256
FROM attachment AS a
JOIN keys AS k
  ON a.user_id = k.user_id AND a.sha256 = k.sha256;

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
