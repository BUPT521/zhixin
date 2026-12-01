package pg

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"sync"
	"time"

	"github.com/jackc/pgx/v5/pgtype"

	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/store/db"
)

// Reconcile 是每小时的核对：只看 created_at 不早于 since 的条目（当天写入的范围），
// 逐个核对原文与向量对象，缺一个就把那一行元数据与链接删掉。它不列目录，白天不做
// 全量列举。
func (c *EmbeddingCache) Reconcile(ctx context.Context, since time.Time) (int, error) {
	if !c.reconcileEnabled {
		return 0, nil
	}
	ok, err := c.store.HasInstallMarker(ctx)
	if err != nil {
		return 0, fmt.Errorf("pg: 检查建库标记失败: %w", err)
	}
	if !ok {
		c.logger().Warn("skipping object reconcile: install marker missing", slog.String("scope", "embedding_pool"))
		return 0, nil
	}
	rows, err := c.store.q.EmbeddingVectorsCreatedSince(ctx, pgtype.Timestamptz{Time: since, Valid: true})
	if err != nil {
		return 0, fmt.Errorf("pg: 读取当天写入的嵌入条目失败: %w", err)
	}
	keys := make([]vectorKey, 0, len(rows))
	for _, row := range rows {
		keys = append(keys, vectorKey{row.Model, row.TextHash})
	}
	return c.verifyObjects(ctx, keys)
}

// ReconcileFull 是每周一次的核对：全部条目逐个核对对象，再列出 chunks/ 与
// embeddings/ 两个前缀，把超过宽限期且没有元数据的孤儿对象移入隔离前缀，并在满 7 天
// 后清理（Z10）。库为空时跳过。
func (c *EmbeddingCache) ReconcileFull(ctx context.Context) (int, error) {
	if !c.reconcileEnabled {
		return 0, nil
	}
	log := c.logger()
	ok, err := c.store.HasInstallMarker(ctx)
	if err != nil {
		return 0, fmt.Errorf("pg: 检查建库标记失败: %w", err)
	}
	if !ok {
		log.Warn("skipping object reconcile: install marker missing", slog.String("scope", "embedding_pool"))
		return 0, nil
	}
	rows, err := c.store.q.AllEmbeddingVectors(ctx)
	if err != nil {
		return 0, fmt.Errorf("pg: 读取全部嵌入条目失败: %w", err)
	}
	if len(rows) == 0 {
		hasUsers, err := c.store.HasAnyUser(ctx)
		if err != nil {
			return 0, fmt.Errorf("pg: 核对账号表是否为空失败: %w", err)
		}
		if !hasUsers {
			log.Warn("skipping object reconcile: database is empty", slog.String("scope", "embedding_pool"))
			return 0, nil
		}
	}
	keys := make([]vectorKey, 0, len(rows))
	known := make(map[string]bool, 2*len(rows))
	hashes := make(map[string]bool, len(rows))
	for _, row := range rows {
		keys = append(keys, vectorKey{row.Model, row.TextHash})
		known[objectstore.EmbeddingKey(row.Model, row.TextHash)] = true
		hashes[row.TextHash] = true
	}
	for hash := range hashes {
		known[objectstore.ChunkKey(hash)] = true
	}
	removed, err := c.verifyObjects(ctx, keys)
	if err != nil {
		return removed, err
	}
	now := c.now().UTC()
	cutoff := now.Add(-cacheReconcileGrace)
	orphans := 0
	for _, prefix := range []string{objectstore.ChunkObjectPrefix, objectstore.EmbeddingObjectPrefix} {
		count, err := objectstore.QuarantineOrphans(ctx, c.store.objects, prefix, known, cutoff, now, log)
		orphans += count
		if err != nil {
			return removed + orphans, err
		}
	}
	purged, err := objectstore.PurgeQuarantine(ctx, c.store.objects,
		[]string{objectstore.ChunkObjectPrefix, objectstore.EmbeddingObjectPrefix}, now, log)
	return removed + orphans + purged, err
}

// cacheReconcileGrace 是遗留对象要超过多久才会被对账删除。写入先写对象、后写
// 元数据，这段窗口里的对象可能属于一次正在进行的写入。一小时与备份对账一致。
const cacheReconcileGrace = time.Hour

// verifyObjects 核对条目对应的原文与向量对象是否都在，缺一个就删掉这一行元数据
// 与链接，返回删掉的条数。
func (c *EmbeddingCache) verifyObjects(ctx context.Context, keys []vectorKey) (int, error) {
	if len(keys) == 0 {
		return 0, nil
	}
	sem := make(chan struct{}, cacheLookupConcurrency)
	var wg sync.WaitGroup
	var mu sync.Mutex
	var missing []vectorKey
	var firstErr error
	for _, key := range keys {
		wg.Add(1)
		go func() {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			ok, err := c.objectsPresent(ctx, key)
			mu.Lock()
			defer mu.Unlock()
			if err != nil {
				if firstErr == nil {
					firstErr = err
				}
				return
			}
			if !ok {
				missing = append(missing, key)
			}
		}()
	}
	wg.Wait()
	if firstErr != nil {
		return 0, firstErr
	}
	if len(missing) == 0 {
		return 0, nil
	}
	models, hashes := splitKeys(missing)
	if _, err := c.store.q.DeleteEmbeddingCacheLinksByKeys(ctx, db.DeleteEmbeddingCacheLinksByKeysParams{Models: models, Hashes: hashes}); err != nil {
		return 0, fmt.Errorf("pg: 对账时删除嵌入链接失败: %w", err)
	}
	if _, err := c.store.q.DeleteEmbeddingVectorsByKeys(ctx, db.DeleteEmbeddingVectorsByKeysParams{Models: models, Hashes: hashes}); err != nil {
		return 0, fmt.Errorf("pg: 对账时删除嵌入元数据失败: %w", err)
	}
	if err := c.removeVectorObjects(ctx, missing); err != nil {
		return len(missing), err
	}
	return len(missing), nil
}

// objectsPresent 核对一条条目的两个对象是否都在。
func (c *EmbeddingCache) objectsPresent(ctx context.Context, key vectorKey) (bool, error) {
	for _, object := range []string{objectstore.ChunkKey(key.hash), objectstore.EmbeddingKey(key.model, key.hash)} {
		if _, err := c.store.objects.Stat(ctx, object); errors.Is(err, objectstore.ErrNotFound) {
			return false, nil
		} else if err != nil {
			return false, fmt.Errorf("pg: 对账读取嵌入对象失败: %w", err)
		}
	}
	return true, nil
}
