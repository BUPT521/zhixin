package pg

import (
	"context"
	"errors"
	"fmt"
	"hash/fnv"
	"log/slog"
	"sort"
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
	count, err := c.store.q.CountEmbeddingVectors(ctx)
	if err != nil {
		return 0, fmt.Errorf("pg: 统计嵌入条目失败: %w", err)
	}
	if count == 0 {
		hasUsers, err := c.store.HasAnyUser(ctx)
		if err != nil {
			return 0, fmt.Errorf("pg: 核对账号表是否为空失败: %w", err)
		}
		if !hasUsers {
			log.Warn("skipping object reconcile: database is empty", slog.String("scope", "embedding_pool"))
			return 0, nil
		}
	}
	// 已知键只留 64 位哈希：池接近 8 GiB 时条目可达百万级，保留完整键字符串会
	// 让一次对账占用数百 MB。哈希碰撞只会把一个孤儿对象误当成仍在使用、不移动，
	// 方向是保留而不是误删。条目按页读，内存只随页大小增长。
	known := make([]uint64, 0, 2*int(count))
	removed := 0
	afterModel, afterHash := "", ""
	for {
		rows, err := c.store.q.EmbeddingVectorsPage(ctx, db.EmbeddingVectorsPageParams{
			AfterModel: afterModel,
			AfterHash:  afterHash,
			PageSize:   cacheReconcileRows,
		})
		if err != nil {
			return removed, fmt.Errorf("pg: 分页读取嵌入条目失败: %w", err)
		}
		if len(rows) == 0 {
			break
		}
		keys := make([]vectorKey, 0, len(rows))
		for _, row := range rows {
			keys = append(keys, vectorKey{row.Model, row.TextHash})
			known = append(known,
				embeddingKeyHash(objectstore.EmbeddingKey(row.Model, row.TextHash)),
				embeddingKeyHash(objectstore.ChunkKey(row.TextHash)))
		}
		n, err := c.verifyObjects(ctx, keys)
		removed += n
		if err != nil {
			return removed, err
		}
		last := rows[len(rows)-1]
		afterModel, afterHash = last.Model, last.TextHash
		if len(rows) < cacheReconcileRows {
			break
		}
	}
	sort.Slice(known, func(i, j int) bool { return known[i] < known[j] })
	live := func(key string) bool {
		hash := embeddingKeyHash(key)
		i := sort.Search(len(known), func(i int) bool { return known[i] >= hash })
		return i < len(known) && known[i] == hash
	}
	now := c.now().UTC()
	cutoff := now.Add(-cacheReconcileGrace)
	orphans := 0
	for _, prefix := range []string{objectstore.ChunkObjectPrefix, objectstore.EmbeddingObjectPrefix} {
		count, err := objectstore.QuarantineOrphansPaged(ctx, c.store.objects, prefix, live, cutoff, now, log, cacheReconcileRows)
		orphans += count
		if err != nil {
			return removed + orphans, err
		}
	}
	purged, err := objectstore.PurgeQuarantine(ctx, c.store.objects,
		[]string{objectstore.ChunkObjectPrefix, objectstore.EmbeddingObjectPrefix}, now, log)
	return removed + orphans + purged, err
}

// cacheReconcileRows 是全量对账一页读取的条目数与对象数：每页只保留当前页的
// 键，内存占用不随池大小增长。
const cacheReconcileRows = 500

// embeddingKeyHash 返回对象键的 64 位 FNV-1a 哈希，供全量对账在紧凑集合里
// 判断对象是否仍被元数据引用。碰撞方向是“把孤儿当成仍在使用”，不会误删。
func embeddingKeyHash(key string) uint64 {
	h := fnv.New64a()
	_, _ = h.Write([]byte(key))
	return h.Sum64()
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
