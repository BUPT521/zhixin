-- 共享嵌入池（internal/store/schema.sql 的 embedding_vector 与
-- embedding_cache_link，ADR-0030 决定第 3 条）。
--
-- 池按模型与文本哈希建键，不含账号：查找按池返回，链接表只服务于删除与回收。
-- 向量本体与原文在对象存储里，这里只存元数据与字节数；参数一律用 sqlc.arg(名字)，
-- 同一个名字在一句里出现多次也只绑一次，哈希按数组批量传入。

-- name: LookupEmbeddingVectors :many
-- 查找只读元数据；命中是否需要刷新 last_used_at 由调用方按一天粒度判断，一天内
-- 重复命中不再发 UPDATE，避免每次命中写一次库与 WAL。不按账号过滤，别的账号存过的
-- 同一段文本也命中。
SELECT text_hash, dim, bytes, last_used_at
FROM embedding_vector
WHERE model = sqlc.arg(model)
  AND text_hash = ANY(sqlc.arg(hashes)::text[]);

-- name: TouchEmbeddingVectors :exec
-- 只在 last_used_at 早于一天前时更新，按天粒度维护淘汰顺序，避免热路径写放大。
UPDATE embedding_vector
SET last_used_at = now()
WHERE model = sqlc.arg(model)
  AND text_hash = ANY(sqlc.arg(hashes)::text[])
  AND last_used_at < now() - interval '1 day';

-- name: InsertEmbeddingVectors :exec
-- 重复写入不覆盖已有的条目：同一段文本已经算过的向量保持原值，池里不会出现同一
-- 哈希对应两个不同向量空间的元数据。
INSERT INTO embedding_vector (model, text_hash, dim, bytes)
SELECT sqlc.arg(model), t.hash, d.dim, b.bytes
FROM unnest(sqlc.arg(hashes)::text[]) WITH ORDINALITY AS t(hash, position)
JOIN unnest(sqlc.arg(dims)::integer[]) WITH ORDINALITY AS d(dim, position) ON d.position = t.position
JOIN unnest(sqlc.arg(bytes)::bigint[]) WITH ORDINALITY AS b(bytes, position) ON b.position = t.position
ON CONFLICT (model, text_hash) DO NOTHING;

-- name: InsertEmbeddingCacheLinks :exec
-- 链接按账号、模型与文本哈希写，重复写入同样不报错。元数据与链接在同一个事务里
-- 写，查找读不到只有半边的条目。
INSERT INTO embedding_cache_link (user_id, model, text_hash)
SELECT sqlc.arg(user_id), sqlc.arg(model), t.hash
FROM unnest(sqlc.arg(hashes)::text[]) AS t(hash)
ON CONFLICT (user_id, model, text_hash) DO NOTHING;

-- name: EmbeddingPoolBytes :one
-- 池里全部条目的字节合计，与实例级上限比较；空池时是 0。
SELECT COALESCE(sum(bytes), 0)::bigint AS bytes FROM embedding_vector;

-- name: OldestEmbeddingVectors :many
-- 最久未用的若干条元数据。上限清理按这些数算出要删几条，避免一次删掉远超所需的
-- 条目。
SELECT model, text_hash, bytes
FROM embedding_vector
ORDER BY last_used_at ASC
LIMIT sqlc.arg(row_limit);

-- name: DeleteEmbeddingVectorsByKeys :many
-- 按（模型，哈希）成对删除元数据，删掉的条目由调用方回收对象。上限清理与模型
-- 变更共用这一句。
DELETE FROM embedding_vector AS v
USING (
  SELECT m.model, h.text_hash
  FROM unnest(sqlc.arg(models)::text[]) WITH ORDINALITY AS m(model, position)
  JOIN unnest(sqlc.arg(hashes)::text[]) WITH ORDINALITY AS h(text_hash, position) ON h.position = m.position
) AS t
WHERE v.model = t.model AND v.text_hash = t.text_hash
RETURNING v.model, v.text_hash;

-- name: DeleteEmbeddingCacheLinksByKeys :many
-- 按（模型，哈希）成对删除链接，与元数据的删除配套：先删链接，再删没有链接的
-- 元数据行。
DELETE FROM embedding_cache_link AS l
USING (
  SELECT m.model, h.text_hash
  FROM unnest(sqlc.arg(models)::text[]) WITH ORDINALITY AS m(model, position)
  JOIN unnest(sqlc.arg(hashes)::text[]) WITH ORDINALITY AS h(text_hash, position) ON h.position = m.position
) AS t
WHERE l.model = t.model AND l.text_hash = t.text_hash
RETURNING l.model, l.text_hash, l.user_id;

-- name: DeleteEmbeddingCacheLinksForUser :many
-- 清除一个账号的数据时先删它的链接，返回这些链接指向的条目，供随后判断哪些
-- 元数据已经没有任何链接。
DELETE FROM embedding_cache_link
WHERE user_id = sqlc.arg(user_id)
RETURNING model, text_hash;

-- name: DeleteOrphanEmbeddingVectors :many
-- 删掉这批条目里已经没有链接的元数据行。只被这次清除涉及的条目会被删，别的账号
-- 仍然链接着的行保留。
DELETE FROM embedding_vector AS v
USING (
  SELECT m.model, h.text_hash
  FROM unnest(sqlc.arg(models)::text[]) WITH ORDINALITY AS m(model, position)
  JOIN unnest(sqlc.arg(hashes)::text[]) WITH ORDINALITY AS h(text_hash, position) ON h.position = m.position
) AS t
WHERE v.model = t.model AND v.text_hash = t.text_hash
  AND NOT EXISTS (
    SELECT 1 FROM embedding_cache_link AS l
    WHERE l.model = v.model AND l.text_hash = v.text_hash
  )
RETURNING v.model, v.text_hash, v.bytes;

-- name: DeleteEmbeddingVector :exec
-- 对象缺失时按未命中处理：删掉这一行元数据，联同它的链接，下一次嵌入重新建立。
DELETE FROM embedding_vector
WHERE model = sqlc.arg(model) AND text_hash = sqlc.arg(text_hash);

-- name: DeleteEmbeddingCacheLinksForVector :exec
-- 与上一条配套：元数据被删掉之后，指向它的链接没有意义。
DELETE FROM embedding_cache_link
WHERE model = sqlc.arg(model) AND text_hash = sqlc.arg(text_hash);

-- name: DeleteEmbeddingCacheLinksForModel :exec
-- 管理后台删除模型或改变维度时按模型清链接；元数据在同一事务里随后删除。
DELETE FROM embedding_cache_link WHERE model = sqlc.arg(model);

-- name: DeleteEmbeddingVectorsForModel :many
-- 按模型删元数据并返回删掉的条目，供随后删除对象。
DELETE FROM embedding_vector
WHERE model = sqlc.arg(model)
RETURNING text_hash, bytes;

-- name: RemainingEmbeddingTexts :many
-- 这些文本哈希还有没有别的模型在用。按模型删条目之后，原文对象只在没有别的模型
-- 引用它时才删掉。
SELECT DISTINCT text_hash
FROM embedding_vector
WHERE text_hash = ANY(sqlc.arg(hashes)::text[]);

-- name: EmbeddingVectorsCreatedSince :many
-- 对账的每小时范围：只看这一天写入的条目，比对元数据与对象。全量列举放在每周，
-- 白天不做全量列目录。
SELECT model, text_hash
FROM embedding_vector
WHERE created_at >= sqlc.arg(since);

-- name: CountEmbeddingVectors :one
-- 全量对账先数条目，按行数给已知键的哈希表预留容量；池接近 8 GiB 时条目可达
-- 百万级，先数一次避免切片反复扩容。
SELECT count(*)::bigint FROM embedding_vector;

-- name: EmbeddingVectorsPage :many
-- 全量对账的分页：按 (model, text_hash) 顺序取下一页，每页只把当前页的条目
-- 读进内存，不再一次读出整张表。
SELECT model, text_hash
FROM embedding_vector
WHERE (model, text_hash) > (sqlc.arg(after_model), sqlc.arg(after_hash))
ORDER BY model, text_hash
LIMIT sqlc.arg(page_size);

-- name: EmbeddingCacheGeneration :one
-- 账号当前的缓存代次；还没有行时是 0。写入缓存前与清除时都用这一句，写入方在
-- 自己的事务里读，清除方加一，两边对不上就说明中间清过一次（ADR-0037）。
SELECT COALESCE(
  (SELECT generation FROM embedding_cache_generation WHERE user_id = sqlc.arg(user_id)),
  0
)::bigint;

-- name: BumpEmbeddingCacheGeneration :exec
-- 清除云端数据时把代次加一，之后旧请求写链接会被写入方的事务拒掉。
INSERT INTO embedding_cache_generation (user_id, generation)
VALUES (sqlc.arg(user_id), 1)
ON CONFLICT (user_id)
DO UPDATE SET generation = embedding_cache_generation.generation + 1;

-- name: EmbeddingVectorsPresent :many
-- 这批哈希里池里已经有元数据的那些。写入之前先查一次：已有的条目不再写对象，
-- 避免重复上传覆盖同一个键（同一模型与同一文本的字节相同，但并发写入与坏数据
-- 不该改写已有的向量）。
SELECT text_hash
FROM embedding_vector
WHERE model = sqlc.arg(model) AND text_hash = ANY(sqlc.arg(hashes)::text[]);

-- name: AddEmbeddingCacheUsage :exec
-- 嵌入池的查找命中与写入按自然日与模型累加（ADR-0030 实施方案第 5 节第 8 条）。
-- 路由用量改走结构化日志之后，这里是唯一还落库的用量计数。
INSERT INTO embedding_cache_usage (day, model, hits, writes)
VALUES (sqlc.arg(day), sqlc.arg(model), sqlc.arg(hits), sqlc.arg(writes))
ON CONFLICT (day, model) DO UPDATE SET
  hits = embedding_cache_usage.hits + EXCLUDED.hits,
  writes = embedding_cache_usage.writes + EXCLUDED.writes;

-- name: ListEmbeddingCacheUsage :many
SELECT day, model, hits, writes
FROM embedding_cache_usage
WHERE day BETWEEN sqlc.arg(from_day) AND sqlc.arg(to_day)
ORDER BY day, model;
