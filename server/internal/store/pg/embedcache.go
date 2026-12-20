package pg

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"sync"
	"time"

	"github.com/jackc/pgx/v5"

	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/store/db"
)

// EmbeddingCache 是 llmproxy.EmbeddingCache 的 PostgreSQL 实现：元数据与链接在
// 关系库里，原文与向量在对象存储里（ADR-0030 决定第 3 条）。
//
// 单独一个类型而不是把方法挂在 Store 上，与 BlobStore 同理：Store 已经有其他
// 存储接口的 Put、DeleteModel 与 DeleteUser，语义各不相同，同名方法在同一个
// 类型上无法共存。
type EmbeddingCache struct {
	store *Store
	// limit 是实例级的池字节上限，由 llmproxy 装配时经 SetEmbeddingCacheLimit
	// 注入一次，运行期间不再修改，因此不加锁。
	limit            int64
	reconcileEnabled bool
	now              func() time.Time
}

// NewEmbeddingCache 建立共享嵌入池；对象存储与 Store 用的是同一份，装配处保证
// 两者都指向同一个 bucket。它不访问网络，连通性由 Store 的 Ping 负责。
func NewEmbeddingCache(store *Store) *EmbeddingCache {
	return &EmbeddingCache{
		store:            store,
		reconcileEnabled: true,
		now:              time.Now,
	}
}

// SetReconcileEnabled 控制嵌入池对账开关（Z10），默认开启。
func (c *EmbeddingCache) SetReconcileEnabled(on bool) { c.reconcileEnabled = on }

func (c *EmbeddingCache) logger() *slog.Logger {
	if c.store != nil && c.store.log != nil {
		return c.store.log
	}
	return slog.Default()
}

var (
	_ llmproxy.EmbeddingCache = (*EmbeddingCache)(nil)
	_ interface {
		SetEmbeddingCacheLimit(bytes int64)
	} = (*EmbeddingCache)(nil)
)

const (
	// cacheRowBatch 是一次上限清理最多读取与删除的元数据行数。清理按字节算出
	// 确切要删的行数，删完重新求和，不会一次删掉远超所需的条目。
	cacheRowBatch = 1024
	// cacheObjectBatch 是删除对象时一批的键数：对象存储没有批量删除接口，
	// 按一千个键一轮逐条删除，避免一次发起几万个请求。
	cacheObjectBatch = 1000
	// cacheLookupConcurrency 是一次查找同时打开的对象数。单批最多 256 条，按
	// 32 并发大约四轮，一批 80 至 160 ms（ADR-0030 代价与边界）。
	cacheLookupConcurrency = 32
	// cacheWriteConcurrency 是一次写入同时上传的对象数。每条要写原文与向量两个
	// 对象，串行时一批 256 条要几百次往返。
	cacheWriteConcurrency = 8
	// maxVectorObjectBytes 是一个向量对象允许的最大字节数：模型维度上限 8192 的
	// FP16。超过它的对象按损坏处理，当作未命中。
	maxVectorObjectBytes = 8192 * 2
)

// embeddingCacheLockPrefix 是缓存事务的 advisory lock 键前缀：写入与清除都用
// 同一把账号级事务锁，同一账号的两类事务因此排队执行（ADR-0037）。
const embeddingCacheLockPrefix = "embedding_cache:"

// embeddingPoolLockKey 是池级事务锁的键：元数据写入与对象删除在同一把锁下
// 排队，写入方在锁内复核向量对象仍在、缺失就补传，删除方在锁内复核元数据确实
// 不在了才删对象。没有这把锁，写入在事务外查“对象已存在”之后，另一个请求的
// 淘汰或删模型可以把对象删掉，留下有元数据与链接、没有向量对象的行。
const embeddingPoolLockKey = "embedding_pool"

// SetEmbeddingCacheLimit 注入实例级的池字节上限（ADR-0030）。
func (c *EmbeddingCache) SetEmbeddingCacheLimit(bytes int64) { c.limit = bytes }

// vectorKey 标识池里的一条：对外模型与文本哈希。
type vectorKey struct{ model, hash string }

// Lookup 按模型与文本哈希查找向量：一条 SQL 取出命中的元数据与字节数，再按哈希
// 并发打开对象存储里对应的向量。查找按池返回，不按账号过滤。
//
// 对象缺失按未命中处理，并把那一行元数据与它的链接删掉：下一次嵌入重新计算、
// 重新写对象。别的读取错误向上返回，由处理器回 500。
func (c *EmbeddingCache) Lookup(ctx context.Context, model string, hashes []string) ([]llmproxy.CachedVector, error) {
	if len(hashes) == 0 {
		return nil, nil
	}
	rows, err := c.store.q.LookupEmbeddingVectors(ctx, db.LookupEmbeddingVectorsParams{Model: model, Hashes: hashes})
	if err != nil {
		return nil, fmt.Errorf("pg: 查找嵌入池失败: %w", err)
	}
	if len(rows) == 0 {
		return nil, nil
	}
	type opened struct {
		vec  []byte
		dim  int
		gone bool
	}
	results := make([]opened, len(rows))
	sem := make(chan struct{}, cacheLookupConcurrency)
	var wg sync.WaitGroup
	var mu sync.Mutex
	var firstErr error
	for i, row := range rows {
		wg.Add(1)
		go func() {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			vec, err := c.readVectorObject(ctx, model, row.TextHash, int(row.Dim))
			switch {
			case errors.Is(err, errObjectGone):
				results[i] = opened{gone: true}
				return
			case err != nil:
				mu.Lock()
				if firstErr == nil {
					firstErr = err
				}
				mu.Unlock()
				return
			}
			results[i] = opened{vec: vec, dim: int(row.Dim)}
		}()
	}
	wg.Wait()
	if firstErr != nil {
		return nil, firstErr
	}
	out := make([]llmproxy.CachedVector, 0, len(rows))
	var gone []vectorKey
	var touch []string
	touchBefore := time.Now().UTC().Add(-24 * time.Hour)
	for i, r := range results {
		if r.gone {
			gone = append(gone, vectorKey{model, rows[i].TextHash})
			continue
		}
		out = append(out, llmproxy.CachedVector{Hash: rows[i].TextHash, Dim: r.dim, Vector: r.vec})
		if rows[i].LastUsedAt.Valid && rows[i].LastUsedAt.Time.Before(touchBefore) {
			touch = append(touch, rows[i].TextHash)
		}
	}
	// 最近使用时间与失效行清理都是维护性写入：失败只影响淘汰顺序或让失效行多留
	// 一轮，已经读到的向量是有效的，不能因此让查找回 500。
	if len(touch) > 0 {
		if err := c.store.q.TouchEmbeddingVectors(ctx, db.TouchEmbeddingVectorsParams{Model: model, Hashes: touch}); err != nil {
			c.logger().Warn("update embedding last-used time", "error", err)
		}
	}
	if len(gone) > 0 {
		if err := c.forget(ctx, gone); err != nil {
			c.logger().Warn("forget embedding rows whose object is missing", "error", err)
		}
	}
	return out, nil
}

// errObjectGone 表示对象存储里没有这个条目对应的向量对象：元数据已经过期，
// 按未命中处理。
var errObjectGone = errors.New("embedding object is missing")

// readVectorObject 打开一条向量的对象并读出字节。对象不存在时返回 errObjectGone，
// 别的错误原样返回。
func (c *EmbeddingCache) readVectorObject(ctx context.Context, model, hash string, dim int) ([]byte, error) {
	rc, info, err := c.store.objects.Open(ctx, objectstore.EmbeddingKey(model, hash))
	if errors.Is(err, objectstore.ErrNotFound) {
		return nil, errObjectGone
	}
	if err != nil {
		return nil, fmt.Errorf("pg: 读取嵌入向量对象失败: %w", err)
	}
	defer rc.Close()
	if info.Size > maxVectorObjectBytes || dim <= 0 {
		return nil, errObjectGone
	}
	b, err := io.ReadAll(io.LimitReader(rc, maxVectorObjectBytes+1))
	if err != nil {
		return nil, fmt.Errorf("pg: 读取嵌入向量对象失败: %w", err)
	}
	if len(b) != dim*2 {
		return nil, errObjectGone
	}
	return b, nil
}

// forget 删掉对象已经缺失的元数据行与链接。
func (c *EmbeddingCache) forget(ctx context.Context, keys []vectorKey) error {
	models, hashes := splitKeys(keys)
	q := c.store.q
	if _, err := q.DeleteEmbeddingCacheLinksByKeys(ctx, db.DeleteEmbeddingCacheLinksByKeysParams{Models: models, Hashes: hashes}); err != nil {
		return fmt.Errorf("pg: 删除失效的嵌入链接失败: %w", err)
	}
	if _, err := q.DeleteEmbeddingVectorsByKeys(ctx, db.DeleteEmbeddingVectorsByKeysParams{Models: models, Hashes: hashes}); err != nil {
		return fmt.Errorf("pg: 删除失效的嵌入元数据失败: %w", err)
	}
	return nil
}

// Put 写入一批条目：先写原文与向量对象，再在同一个事务里写元数据、链接并按实例
// 级上限淘汰。重复写入由 ON CONFLICT DO NOTHING 跳过，已经算过的条目保持原值。
//
// 锁住账号之后先读当前的代次：与调用方在请求开始时读到的 expectedGeneration 不
// 一致，说明期间清空过云端数据，这次算出的向量属于清除之前的数据，放弃写入并
// 返回 nil（ADR-0037）。清除在同一把锁里加代次并删链接，所以比较与插入之间没有
// 窗口。
func (c *EmbeddingCache) Put(ctx context.Context, userID, model string, items []llmproxy.CachedVector, expectedGeneration int64) error {
	writeable := make([]llmproxy.CachedVector, 0, len(items))
	hashes := make([]string, 0, len(items))
	for _, item := range items {
		if cacheableRow(item) {
			writeable = append(writeable, item)
			hashes = append(hashes, item.Hash)
		}
	}
	if len(writeable) == 0 {
		return nil
	}
	// 池里已经有元数据的条目不再写对象：同一模型与同一文本的字节相同，重复上传
	// 只会白花几次往返；先查一次也避免并发写入或坏数据改写已有的向量。
	present, err := c.store.q.EmbeddingVectorsPresent(ctx, db.EmbeddingVectorsPresentParams{Model: model, Hashes: hashes})
	if err != nil {
		return fmt.Errorf("pg: 查找已有的嵌入条目失败: %w", err)
	}
	known := make(map[string]bool, len(present))
	for _, hash := range present {
		known[hash] = true
	}
	fresh := make([]llmproxy.CachedVector, 0, len(writeable))
	for _, item := range writeable {
		if !known[item.Hash] {
			fresh = append(fresh, item)
		}
	}
	if len(fresh) > 0 {
		if err := c.writeObjects(ctx, model, fresh); err != nil {
			return err
		}
	}

	tx, err := c.store.pool.Begin(ctx)
	if err != nil {
		return fmt.Errorf("pg: 开始嵌入池事务失败: %w", err)
	}
	defer func() { _ = tx.Rollback(ctx) }()
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtext($1))`, embeddingCacheLockPrefix+userID); err != nil {
		return fmt.Errorf("pg: 锁定账号的嵌入池失败: %w", err)
	}
	q := c.store.q.WithTx(tx)
	generation, err := q.EmbeddingCacheGeneration(ctx, userID)
	if err != nil {
		return fmt.Errorf("pg: 读取嵌入缓存代次失败: %w", err)
	}
	if generation != expectedGeneration {
		return nil // 代次对不上，放弃写入；defer 会回滚这个空事务
	}
	// 池级锁在账号锁之后：写入与删除都按“账号锁 → 池锁”的顺序，删除方不会
	// 拿着池锁等账号锁。锁内先复核元数据与对象，再写元数据，删除方因此看不到
	// 中间状态。
	if err := lockEmbeddingPool(ctx, tx); err != nil {
		return err
	}
	presentNow, err := q.EmbeddingVectorsPresent(ctx, db.EmbeddingVectorsPresentParams{Model: model, Hashes: hashes})
	if err != nil {
		return fmt.Errorf("pg: 查找已有的嵌入条目失败: %w", err)
	}
	knownNow := make(map[string]bool, len(presentNow))
	for _, hash := range presentNow {
		knownNow[hash] = true
	}
	needObjects := make([]llmproxy.CachedVector, 0, len(writeable))
	for _, item := range writeable {
		if !knownNow[item.Hash] {
			needObjects = append(needObjects, item)
		}
	}
	if err := c.ensureObjects(ctx, model, needObjects); err != nil {
		return err
	}
	params := db.InsertEmbeddingVectorsParams{Model: model}
	for _, item := range writeable {
		params.Hashes = append(params.Hashes, item.Hash)
		params.Dims = append(params.Dims, int32(item.Dim))
		params.Bytes = append(params.Bytes, cacheBytes(item))
	}
	if err := q.InsertEmbeddingVectors(ctx, params); err != nil {
		return fmt.Errorf("pg: 写入嵌入元数据失败: %w", err)
	}
	if err := q.InsertEmbeddingCacheLinks(ctx, db.InsertEmbeddingCacheLinksParams{
		UserID: userID, Model: model, Hashes: hashes,
	}); err != nil {
		return fmt.Errorf("pg: 写入嵌入链接失败: %w", err)
	}
	trimmed, err := trimEmbeddingPool(ctx, q, c.limit)
	if err != nil {
		return err
	}
	if err := tx.Commit(ctx); err != nil {
		return fmt.Errorf("pg: 提交嵌入池事务失败: %w", err)
	}
	// 对象在事务提交之后删：中途失败只会留下孤儿对象，由每周的对账回收，不会出现
	// 元数据还在、对象已经删掉的那种子。
	if len(trimmed) > 0 {
		if err := c.removeVectorObjects(ctx, trimmed); err != nil {
			return err
		}
	}
	return nil
}

// lockEmbeddingPool 取池级事务锁，锁随事务提交或回滚释放。
func lockEmbeddingPool(ctx context.Context, tx pgx.Tx) error {
	if _, err := tx.Exec(ctx, `SELECT pg_advisory_xact_lock(hashtext($1))`, embeddingPoolLockKey); err != nil {
		return fmt.Errorf("pg: 锁定嵌入池失败: %w", err)
	}
	return nil
}

// ensureObjects 在池锁内复核这批条目的对象是否齐全：向量对象或原文对象有一个
// 不在就补传。写入流程在事务外已经上传过一遍，这里只处理上传之后、拿到池锁
// 之前被并发删除的对象；常见情况下每个键只多做两次 Stat。
func (c *EmbeddingCache) ensureObjects(ctx context.Context, model string, items []llmproxy.CachedVector) error {
	if len(items) == 0 {
		return nil
	}
	sem := make(chan struct{}, cacheWriteConcurrency)
	var wg sync.WaitGroup
	var mu sync.Mutex
	var missing []llmproxy.CachedVector
	var firstErr error
	for _, item := range items {
		wg.Add(1)
		go func(item llmproxy.CachedVector) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			need := false
			if _, err := c.store.objects.Stat(ctx, objectstore.EmbeddingKey(model, item.Hash)); errors.Is(err, objectstore.ErrNotFound) {
				need = true
			} else if err != nil {
				mu.Lock()
				if firstErr == nil {
					firstErr = fmt.Errorf("pg: 复核嵌入向量对象失败: %w", err)
				}
				mu.Unlock()
				return
			}
			if item.Text != "" {
				if _, err := c.store.objects.Stat(ctx, objectstore.ChunkKey(item.Hash)); errors.Is(err, objectstore.ErrNotFound) {
					need = true
				} else if err != nil {
					mu.Lock()
					if firstErr == nil {
						firstErr = fmt.Errorf("pg: 复核嵌入原文对象失败: %w", err)
					}
					mu.Unlock()
					return
				}
			}
			if need {
				mu.Lock()
				missing = append(missing, item)
				mu.Unlock()
			}
		}(item)
	}
	wg.Wait()
	if firstErr != nil {
		return firstErr
	}
	return c.writeObjects(ctx, model, missing)
}

// writeObjects 写一批条目的原文与向量对象。原文按内容寻址，已经存在时跳过；
// 向量对象重复上传覆盖同一个键，因为同一模型与同一文本的字节相同。
func (c *EmbeddingCache) writeObjects(ctx context.Context, model string, items []llmproxy.CachedVector) error {
	sem := make(chan struct{}, cacheWriteConcurrency)
	var wg sync.WaitGroup
	var mu sync.Mutex
	var firstErr error
	fail := func(err error) {
		mu.Lock()
		if firstErr == nil {
			firstErr = err
		}
		mu.Unlock()
	}
	for _, item := range items {
		wg.Add(1)
		go func() {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			chunk := objectstore.ChunkKey(item.Hash)
			if item.Text != "" {
				if _, err := c.store.objects.Stat(ctx, chunk); errors.Is(err, objectstore.ErrNotFound) {
					if err := c.store.objects.Put(ctx, chunk, bytes.NewReader([]byte(item.Text)),
						objectstore.Info{Size: int64(len(item.Text)), ContentType: "text/plain; charset=utf-8"}); err != nil {
						fail(fmt.Errorf("pg: 写入嵌入原文对象失败: %w", err))
						return
					}
				} else if err != nil {
					fail(fmt.Errorf("pg: 读取嵌入原文对象失败: %w", err))
					return
				}
			}
			if err := c.store.objects.Put(ctx, objectstore.EmbeddingKey(model, item.Hash),
				bytes.NewReader(item.Vector),
				objectstore.Info{Size: int64(len(item.Vector)), ContentType: "application/octet-stream"}); err != nil {
				fail(fmt.Errorf("pg: 写入嵌入向量对象失败: %w", err))
			}
		}()
	}
	wg.Wait()
	return firstErr
}

// trimEmbeddingPool 按 last_used_at 删除最久未用的条目，直到池里的字节回到实例
// 级上限之内，返回删掉的条目。删除元数据之前先删链接，不会留下指向空条目的链接。
func trimEmbeddingPool(ctx context.Context, q *db.Queries, limit int64) ([]vectorKey, error) {
	if limit <= 0 {
		return nil, nil
	}
	var removed []vectorKey
	for {
		used, err := q.EmbeddingPoolBytes(ctx)
		if err != nil {
			return removed, fmt.Errorf("pg: 读取嵌入池字节失败: %w", err)
		}
		if used <= limit {
			return removed, nil
		}
		sizes, err := q.OldestEmbeddingVectors(ctx, cacheRowBatch)
		if err != nil {
			return removed, fmt.Errorf("pg: 读取最久未用的嵌入条目失败: %w", err)
		}
		if len(sizes) == 0 {
			return removed, nil // 池已经空了，退出而不是空转
		}
		excess := used - limit
		var planned int64
		rows := 0
		for _, size := range sizes {
			rows++
			planned += size.Bytes
			if planned >= excess {
				break
			}
		}
		models, hashes := make([]string, 0, rows), make([]string, 0, rows)
		for _, size := range sizes[:rows] {
			models = append(models, size.Model)
			hashes = append(hashes, size.TextHash)
		}
		if _, err := q.DeleteEmbeddingCacheLinksByKeys(ctx, db.DeleteEmbeddingCacheLinksByKeysParams{Models: models, Hashes: hashes}); err != nil {
			return removed, fmt.Errorf("pg: 删除嵌入链接失败: %w", err)
		}
		deleted, err := q.DeleteEmbeddingVectorsByKeys(ctx, db.DeleteEmbeddingVectorsByKeysParams{Models: models, Hashes: hashes})
		if err != nil {
			return removed, fmt.Errorf("pg: 清理嵌入池失败: %w", err)
		}
		if len(deleted) == 0 {
			return removed, nil
		}
		for _, row := range deleted {
			removed = append(removed, vectorKey{row.Model, row.TextHash})
		}
	}
}

// Generation 返回账号当前的缓存代次；还没有清空过时是 0。嵌入请求在调用来源
// 之前读一次，写入时由 Put 在事务里再读一次比较（ADR-0037）。
func (c *EmbeddingCache) Generation(ctx context.Context, userID string) (int64, error) {
	generation, err := c.store.q.EmbeddingCacheGeneration(ctx, userID)
	if err != nil {
		return 0, fmt.Errorf("pg: 读取嵌入缓存代次失败: %w", err)
	}
	return generation, nil
}

// splitKeys 把条目拆成 sqlc 需要的两个等长数组。
func splitKeys(keys []vectorKey) (models, hashes []string) {
	models = make([]string, 0, len(keys))
	hashes = make([]string, 0, len(keys))
	for _, key := range keys {
		models = append(models, key.model)
		hashes = append(hashes, key.hash)
	}
	return models, hashes
}

// cacheableRow 只写形状正确的行：维度为正、向量长度等于维度乘二、哈希长度与
// SHA-256 的十六进制表示一致。处理器已经保证这些条件，这里再挡一次，坏数据
// 不会让整批写入失败。
func cacheableRow(item llmproxy.CachedVector) bool {
	return len(item.Hash) == 64 && item.Dim > 0 && len(item.Vector) == item.Dim*2
}

// cacheBytes 是一条条目在池里占用的字节：原文与向量两个对象合计。
func cacheBytes(item llmproxy.CachedVector) int64 {
	return int64(len(item.Text)) + int64(len(item.Vector))
}

// AddEmbeddingCacheUsage 累加嵌入池当天的查找命中与写入计数（ADR-0030 实施
// 方案第 5 节第 8 条）。路由用量改走结构化日志之后，这里是唯一还落库的用量计数。
func (s *Store) AddEmbeddingCacheUsage(ctx context.Context, usage llmproxy.CacheUsage) error {
	day, err := pgDate(usage.Day)
	if err != nil {
		return err
	}
	return s.q.AddEmbeddingCacheUsage(ctx, db.AddEmbeddingCacheUsageParams{
		Day: day, Model: usage.Model, Hits: usage.Hits, Writes: usage.Writes,
	})
}

// EmbeddingCacheUsage 返回区间内按自然日与模型汇总的嵌入池计数。
func (s *Store) EmbeddingCacheUsage(ctx context.Context, from, to string) ([]llmproxy.CacheUsage, error) {
	start, err := pgDate(from)
	if err != nil {
		return nil, err
	}
	end, err := pgDate(to)
	if err != nil {
		return nil, err
	}
	rows, err := s.q.ListEmbeddingCacheUsage(ctx, db.ListEmbeddingCacheUsageParams{FromDay: start, ToDay: end})
	if err != nil {
		return nil, err
	}
	out := make([]llmproxy.CacheUsage, 0, len(rows))
	for _, row := range rows {
		out = append(out, llmproxy.CacheUsage{
			Day: row.Day.Time.Format("2006-01-02"), Model: row.Model, Hits: row.Hits, Writes: row.Writes,
		})
	}
	return out, nil
}
