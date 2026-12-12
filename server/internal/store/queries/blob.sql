-- 附件索引（internal/store/schema.sql 的 attachment）。
--
-- 字节在对象存储里，这里只记“这个账号有这份内容、占多少字节”。账号总量配额按
-- 它求和。参数一律用 sqlc.arg(名字)，与 backup.sql 的约定相同。

-- 幂等写入：同一账号相同内容已经有一行时清除待回收标记，重新激活这一行。
-- name: InsertAttachment :execrows
INSERT INTO attachment (user_id, sha256, size)
VALUES (sqlc.arg(user_id), sqlc.arg(sha256), sqlc.arg(size))
ON CONFLICT (user_id, sha256) DO UPDATE
SET orphaned_at = NULL;

-- name: AttachmentSize :one
SELECT size
FROM attachment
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

-- 创建早于某个时刻的附件索引行，按创建时间从早到晚取一批，供每日维护核对
-- “索引行在、对象存储里没有字节”的行：写入顺序是先预留索引行再写字节，进程在
-- 两步之间退出，或者回滚时查对象也失败，会留下这种行。批量存在查询只看索引行，
-- 客户端因此不再补传，这份附件一直下载不到，配额还一直计着。
-- name: StaleAttachmentRows :many
SELECT user_id, sha256
FROM attachment
WHERE created_at < sqlc.arg(before)
ORDER BY created_at
LIMIT sqlc.arg(row_limit)::int;

-- 预留配额前锁住账号行（复用 auth.sql 的 LockUser ... FOR NO KEY UPDATE）：同一账号的
-- 两次上传因此排队，求和与写入不会同时读到旧的已用量。账号行不存在时返回零行，
-- 存储层按账号不存在处理。

