package pg

import (
	"context"
	"fmt"

	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/store/db"
)

// DeleteModel 删除一个对外模型的条目、链接与对象；管理后台删除模型或改变维度时
// 调用，旧名字再次出现时不会命中上一个向量空间的向量。原文对象被别的模型引用时
// 保留。
func (c *EmbeddingCache) DeleteModel(ctx context.Context, model string) error {
	tx, err := c.store.pool.Begin(ctx)
	if err != nil {
		return fmt.Errorf("pg: 开始删除模型嵌入事务失败: %w", err)
	}
	defer func() { _ = tx.Rollback(ctx) }()
	q := c.store.q.WithTx(tx)
	if err := q.DeleteEmbeddingCacheLinksForModel(ctx, model); err != nil {
		return fmt.Errorf("pg: 删除模型的嵌入链接失败: %w", err)
	}
	rows, err := q.DeleteEmbeddingVectorsForModel(ctx, model)
	if err != nil {
		return fmt.Errorf("pg: 删除模型的嵌入元数据失败: %w", err)
	}
	if err := tx.Commit(ctx); err != nil {
		return fmt.Errorf("pg: 提交删除模型嵌入事务失败: %w", err)
	}
	hashes := make([]string, 0, len(rows))
	for _, row := range rows {
		hashes = append(hashes, row.TextHash)
	}
	return c.removeVectorObjectsFor(ctx, model, hashes)
}

// DeleteUser 删除一个账号的链接，并回收只被它用过的条目与对象；删除账号时调用。
func (c *EmbeddingCache) DeleteUser(ctx context.Context, userID string) error {
	return c.recycleUser(ctx, userID, false)
}

// PurgeUser 清除云端数据时调用：在同一把账号锁的事务里把代次加一、删掉这个账号
// 的链接，再删掉没有链接的元数据行，提交之后回收对象。加代次与删链接因此是一步，
// 清除之前发出的请求写不回旧链接（ADR-0037）；被别的账号共同使用的条目保留。
func (c *EmbeddingCache) PurgeUser(ctx context.Context, userID string) error {
	return c.recycleUser(ctx, userID, true)
}

// recycleUser 是删号与清除云端数据共用的回收：先删链接，再删没有链接的条目。
func (c *EmbeddingCache) recycleUser(ctx context.Context, userID string, bump bool) error {
	tx, err := c.store.pool.Begin(ctx)
	if err != nil {
		return fmt.Errorf("pg: 开始嵌入池清除事务失败: %w", err)
	}
	defer func() { _ = tx.Rollback(ctx) }()
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtext($1))`, embeddingCacheLockPrefix+userID); err != nil {
		return fmt.Errorf("pg: 锁定账号的嵌入池失败: %w", err)
	}
	q := c.store.q.WithTx(tx)
	if bump {
		if err := q.BumpEmbeddingCacheGeneration(ctx, userID); err != nil {
			return fmt.Errorf("pg: 增加嵌入缓存代次失败: %w", err)
		}
	}
	links, err := q.DeleteEmbeddingCacheLinksForUser(ctx, userID)
	if err != nil {
		return fmt.Errorf("pg: 删除账号的嵌入链接失败: %w", err)
	}
	var keys []vectorKey
	if len(links) > 0 {
		models, hashes := make([]string, 0, len(links)), make([]string, 0, len(links))
		for _, link := range links {
			models = append(models, link.Model)
			hashes = append(hashes, link.TextHash)
		}
		orphans, err := q.DeleteOrphanEmbeddingVectors(ctx, db.DeleteOrphanEmbeddingVectorsParams{Models: models, Hashes: hashes})
		if err != nil {
			return fmt.Errorf("pg: 删除没有链接的嵌入条目失败: %w", err)
		}
		for _, row := range orphans {
			keys = append(keys, vectorKey{row.Model, row.TextHash})
		}
	}
	if err := tx.Commit(ctx); err != nil {
		return fmt.Errorf("pg: 提交嵌入池清除事务失败: %w", err)
	}
	return c.removeVectorObjects(ctx, keys)
}

// removeVectorObjects 在池锁内删除一批条目的对象：先复核元数据确实已经不在了，
// 再删向量对象；原文对象只在没有任何模型还引用这个哈希时删。并发写入可能在我们
// 读到待删列表之后、拿到锁之前重新插入同一行，锁内复核因此不能省：删掉那一行的
// 对象会留下有元数据与链接、没有向量对象的行。对象不存在不算错误，回收是幂等的。
func (c *EmbeddingCache) removeVectorObjects(ctx context.Context, keys []vectorKey) error {
	if len(keys) == 0 {
		return nil
	}
	tx, err := c.store.pool.Begin(ctx)
	if err != nil {
		return fmt.Errorf("pg: 开始嵌入对象回收事务失败: %w", err)
	}
	defer func() { _ = tx.Rollback(ctx) }()
	if err := lockEmbeddingPool(ctx, tx); err != nil {
		return err
	}
	q := c.store.q.WithTx(tx)
	byModel := make(map[string][]string, len(keys))
	for _, key := range keys {
		byModel[key.model] = append(byModel[key.model], key.hash)
	}
	live := make(map[vectorKey]bool, len(keys))
	for model, hashes := range byModel {
		present, err := q.EmbeddingVectorsPresent(ctx, db.EmbeddingVectorsPresentParams{Model: model, Hashes: hashes})
		if err != nil {
			return fmt.Errorf("pg: 复核嵌入元数据失败: %w", err)
		}
		for _, hash := range present {
			live[vectorKey{model, hash}] = true
		}
	}
	hashes := make([]string, 0, len(keys))
	seen := make(map[string]bool, len(keys))
	objects := make([]string, 0, len(keys)+len(hashes))
	for _, key := range keys {
		if live[key] {
			continue
		}
		objects = append(objects, objectstore.EmbeddingKey(key.model, key.hash))
		if !seen[key.hash] {
			seen[key.hash] = true
			hashes = append(hashes, key.hash)
		}
	}
	remaining, err := q.RemainingEmbeddingTexts(ctx, hashes)
	if err != nil {
		return fmt.Errorf("pg: 读取仍然被引用的原文失败: %w", err)
	}
	referenced := make(map[string]bool, len(remaining))
	for _, hash := range remaining {
		referenced[hash] = true
	}
	for _, hash := range hashes {
		if !referenced[hash] {
			objects = append(objects, objectstore.ChunkKey(hash))
		}
	}
	if err := c.removeObjects(ctx, objects); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

// removeVectorObjectsFor 在按模型删掉元数据之后删掉对象：向量对象逐个删，原文
// 对象只在没有别的模型引用这个哈希时删。
func (c *EmbeddingCache) removeVectorObjectsFor(ctx context.Context, model string, hashes []string) error {
	keys := make([]vectorKey, 0, len(hashes))
	for _, hash := range hashes {
		keys = append(keys, vectorKey{model, hash})
	}
	return c.removeVectorObjects(ctx, keys)
}

// removeObjects 按一千个键一轮删除对象；对象不存在不算错误。
func (c *EmbeddingCache) removeObjects(ctx context.Context, keys []string) error {
	for start := 0; start < len(keys); start += cacheObjectBatch {
		end := min(start+cacheObjectBatch, len(keys))
		for _, key := range keys[start:end] {
			if err := c.store.objects.Remove(ctx, key); err != nil {
				return fmt.Errorf("pg: 删除嵌入对象失败: %w", err)
			}
		}
	}
	return nil
}
