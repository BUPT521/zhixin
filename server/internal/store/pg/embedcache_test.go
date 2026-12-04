package pg

import (
	"bytes"
	"context"
	"fmt"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

// cacheHash 生成一个 64 位小写十六进制的测试哈希，与 schema 的 CHECK 约束一致。
func cacheHash(n int) string { return fmt.Sprintf("%064x", n) }

// cacheVector 生成一段 FP16 字节；测试只核对原样往返，不关心数值。
func cacheVector(dim int, seed byte) []byte {
	v := make([]byte, dim*2)
	for i := range v {
		v[i] = seed
	}
	return v
}

// cacheItem 组装一条写入项：原文与向量一起进池。
func cacheItem(hash, text string, dim int, seed byte) llmproxy.CachedVector {
	return llmproxy.CachedVector{Hash: hash, Text: text, Dim: dim, Vector: cacheVector(dim, seed)}
}

// statObject 报告对象存储里有没有这个键。
func statObject(t *testing.T, st *Store, key string) bool {
	t.Helper()
	_, err := st.objects.Stat(context.Background(), key)
	return err == nil
}

// linkCount 数一条条目下有几行链接，用来核对删除先删链接。
func linkCount(t *testing.T, st *Store, model, hash string) int {
	t.Helper()
	var n int
	if err := st.pool.QueryRow(context.Background(),
		`SELECT count(*) FROM embedding_cache_link WHERE model = $1 AND text_hash = $2`, model, hash).Scan(&n); err != nil {
		t.Fatalf("数链接：%v", err)
	}
	return n
}

// vectorRows 数池里有几行元数据，用来核对淘汰与回收。
func vectorRows(t *testing.T, st *Store) int {
	t.Helper()
	var n int
	if err := st.pool.QueryRow(context.Background(), `SELECT count(*) FROM embedding_vector`).Scan(&n); err != nil {
		t.Fatalf("数元数据：%v", err)
	}
	return n
}

// TestPostgresEmbeddingPool 覆盖共享池的存储行为：写入与查找、原文与向量进对象
// 存储、重复写入不覆盖、跨账号命中、按模型删除与删号、清除云端数据时的代次，
// 以及实例级上限按最久未用淘汰。ADR-0030 决定第 3 条与实施方案第 5 节。
func TestPostgresEmbeddingPool(t *testing.T) {
	st := newTestStore(t)
	cache := NewEmbeddingCache(st)
	cache.SetEmbeddingCacheLimit(1 << 20)
	ctx := context.Background()

	for _, id := range []string{"u1", "u2"} {
		if err := createAccount(ctx, st, auth.User{ID: id, PasswordHash: "h"}, id+"@b.cn"); err != nil {
			t.Fatalf("create user %s: %v", id, err)
		}
	}
	h1, h2, h3 := cacheHash(1), cacheHash(2), cacheHash(3)
	genU1, err := cache.Generation(ctx, "u1")
	if err != nil || genU1 != 0 {
		t.Fatalf("u1 新账号的代次应是 0：%d %v", genU1, err)
	}
	genU2, _ := cache.Generation(ctx, "u2")

	items := []llmproxy.CachedVector{
		cacheItem(h1, "one", 2, 1),
		cacheItem(h2, "two", 2, 2),
	}
	if err := cache.Put(ctx, "u1", "m", items, genU1); err != nil {
		t.Fatalf("put: %v", err)
	}
	// 原文与向量各一个对象，同一段文本写两次得到同一个键。
	for _, key := range []string{
		objectstore.ChunkKey(h1), objectstore.ChunkKey(h2),
		objectstore.EmbeddingKey("m", h1), objectstore.EmbeddingKey("m", h2),
	} {
		if !statObject(t, st, key) {
			t.Fatalf("对象 %s 应存在", key)
		}
	}
	if n := linkCount(t, st, "", ""); n != 0 {
		t.Fatalf("空模型不应有链接：%d", n)
	}
	if n := linkCount(t, st, "m", h1); n != 1 {
		t.Fatalf("u1 写入之后应有一行链接：%d", n)
	}

	// 命中两个、未命中一个：未命中不是错误，也不会出现在结果里。查找不按账号
	// 过滤，u2 也能命中 u1 存过的文本。
	rows, err := cache.Lookup(ctx, "m", []string{h1, h2, h3})
	if err != nil || len(rows) != 2 {
		t.Fatalf("lookup: %d %v", len(rows), err)
	}
	got := map[string]llmproxy.CachedVector{}
	for _, r := range rows {
		got[r.Hash] = r
	}
	if !bytes.Equal(got[h1].Vector, items[0].Vector) || got[h1].Dim != 2 {
		t.Fatalf("h1 往返不对：%+v", got[h1])
	}

	// 重复写入不覆盖：同一哈希换一个维度写入，读到的还是第一份；第二个账号的
	// 链接照常记上，元数据只有一行。
	if err := cache.Put(ctx, "u2", "m", []llmproxy.CachedVector{{Hash: h1, Dim: 1, Vector: []byte{9, 9}}}, genU2); err != nil {
		t.Fatalf("duplicate put: %v", err)
	}
	rows, err = cache.Lookup(ctx, "m", []string{h1})
	if err != nil || len(rows) != 1 || rows[0].Dim != 2 || !bytes.Equal(rows[0].Vector, cacheVector(2, 1)) {
		t.Fatalf("重复写入覆盖了已有的条目：%+v %v", rows, err)
	}
	if n := linkCount(t, st, "m", h1); n != 2 {
		t.Fatalf("两个账号各有一行链接：%d", n)
	}
	if n := vectorRows(t, st); n != 2 {
		t.Fatalf("同一段文本只有一行元数据：%d", n)
	}

	// 按模型隔离：删模型只清这个模型的条目与对象，别的模型与共用的原文都保留。
	if err := cache.Put(ctx, "u1", "m2", []llmproxy.CachedVector{cacheItem(h1, "one", 2, 3)}, genU1); err != nil {
		t.Fatalf("put m2: %v", err)
	}
	if err := cache.DeleteModel(ctx, "m"); err != nil {
		t.Fatalf("delete model: %v", err)
	}
	if rows, _ := cache.Lookup(ctx, "m", []string{h1}); len(rows) != 0 {
		t.Fatalf("删模型之后仍有残留：%+v", rows)
	}
	if rows, _ := cache.Lookup(ctx, "m2", []string{h1}); len(rows) != 1 {
		t.Fatalf("删模型误伤了别的模型：%d", len(rows))
	}
	if statObject(t, st, objectstore.EmbeddingKey("m", h2)) {
		t.Fatal("删模型之后向量对象应删掉")
	}
	if !statObject(t, st, objectstore.ChunkKey(h1)) {
		t.Fatal("别的模型还在用的原文应保留")
	}

	// 清除云端数据：先删链接，再回收只被这个账号用过的条目；共用条目保留。
	if err := cache.PurgeUser(ctx, "u2"); err != nil {
		t.Fatalf("purge user: %v", err)
	}
	if after, err := cache.Generation(ctx, "u2"); err != nil || after != genU2+1 {
		t.Fatalf("清除之后代次应加一：%d %v", after, err)
	}
	if n := linkCount(t, st, "m", h1); n != 0 {
		t.Fatalf("清除之后链接应删掉：%d", n)
	}
	if rows, _ := cache.Lookup(ctx, "m", []string{h1}); len(rows) != 0 {
		t.Fatal("没有链接的条目应一起回收")
	}
	// u1 在 m2 的那一条还在，删号不能把它带走。
	if rows, _ := cache.Lookup(ctx, "m2", []string{h1}); len(rows) != 1 {
		t.Fatalf("清除只应回收这一账号独占的条目：%d", len(rows))
	}
	// 过期代次的写入不落库，按新代次写入正常（ADR-0037）。
	stale := []llmproxy.CachedVector{cacheItem(h1, "one", 2, 7)}
	if err := cache.Put(ctx, "u2", "m", stale, genU2); err != nil {
		t.Fatalf("过期代次的写入不应报错：%v", err)
	}
	if n := linkCount(t, st, "m", h1); n != 0 {
		t.Fatalf("过期代次的写入不应落链接：%d", n)
	}
	if err := cache.Put(ctx, "u2", "m", stale, genU2+1); err != nil {
		t.Fatalf("新代次写入：%v", err)
	}
	if rows, err := cache.Lookup(ctx, "m", []string{h1}); err != nil || len(rows) != 1 {
		t.Fatalf("新代次写入后应命中：%d %v", len(rows), err)
	}

	// 删号：装配处的删号清理先调缓存实现的 DeleteUser（先删链接，再回收只被它
	// 用过的条目与对象），再由 auth 删账号行；这里按同样的顺序核一遍。
	if err := cache.DeleteUser(ctx, "u2"); err != nil {
		t.Fatalf("delete user cache: %v", err)
	}
	if n := linkCount(t, st, "m", h1); n != 0 {
		t.Fatalf("删号之后链接应清空：%d", n)
	}
	if statObject(t, st, objectstore.EmbeddingKey("m", h1)) {
		t.Fatal("删号之后它独占的向量对象应回收")
	}
	if err := st.DeleteUser(ctx, "u2"); err != nil {
		t.Fatalf("delete user: %v", err)
	}
}

// TestPostgresEmbeddingPoolDeletionRechecksMetadata 守住对象回收前的复核：拿到待删
// 列表之后，同一键可能在并发写入里重新有了元数据与链接，这时不能再删对象；元数据
// 确实不在了才删，原文对象也只在没有别的模型引用时删。
func TestPostgresEmbeddingPoolDeletionRechecksMetadata(t *testing.T) {
	st := newTestStore(t)
	cache := NewEmbeddingCache(st)
	cache.SetEmbeddingCacheLimit(1 << 20)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "recheck@b.cn"); err != nil {
		t.Fatalf("create user: %v", err)
	}
	h := cacheHash(1)
	if err := cache.Put(ctx, "u1", "m", []llmproxy.CachedVector{cacheItem(h, "text", 2, 1)}, 0); err != nil {
		t.Fatalf("put: %v", err)
	}

	// 元数据与链接还在：回收必须跳过，向量与原文对象都保留。
	if err := cache.removeVectorObjects(ctx, []vectorKey{{"m", h}}); err != nil {
		t.Fatalf("recheck reclaim: %v", err)
	}
	if !statObject(t, st, objectstore.EmbeddingKey("m", h)) || !statObject(t, st, objectstore.ChunkKey(h)) {
		t.Fatal("元数据还在时不应删对象")
	}

	// 删掉元数据与链接之后再回收，对象才删。
	if _, err := st.pool.Exec(ctx, `DELETE FROM embedding_cache_link WHERE user_id = $1`, "u1"); err != nil {
		t.Fatalf("delete links: %v", err)
	}
	if _, err := st.pool.Exec(ctx, `DELETE FROM embedding_vector WHERE model = 'm' AND text_hash = $1`, h); err != nil {
		t.Fatalf("delete vector: %v", err)
	}
	if err := cache.removeVectorObjects(ctx, []vectorKey{{"m", h}}); err != nil {
		t.Fatalf("reclaim: %v", err)
	}
	if statObject(t, st, objectstore.EmbeddingKey("m", h)) || statObject(t, st, objectstore.ChunkKey(h)) {
		t.Fatal("元数据删除之后对象应回收")
	}
}

// TestPostgresEmbeddingPoolLimit 覆盖实例级上限：按元数据里的字节求和，超出时
// 删最久未用的条目，链接与对象都不留孤儿。
func TestPostgresEmbeddingPoolLimit(t *testing.T) {
	st := newTestStore(t)
	cache := NewEmbeddingCache(st)
	// 每条是 1 字节原文加 4 字节向量，上限 10 只能放两条。
	cache.SetEmbeddingCacheLimit(10)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "limit@b.cn"); err != nil {
		t.Fatalf("create user: %v", err)
	}
	h1, h2, h3 := cacheHash(1), cacheHash(2), cacheHash(3)
	for _, item := range []llmproxy.CachedVector{
		cacheItem(h1, "a", 2, 1),
		cacheItem(h2, "b", 2, 2),
		cacheItem(h3, "c", 2, 3),
	} {
		if err := cache.Put(ctx, "u1", "m", []llmproxy.CachedVector{item}, 0); err != nil {
			t.Fatalf("put %s: %v", item.Hash, err)
		}
	}
	rows, err := cache.Lookup(ctx, "m", []string{h1, h2, h3})
	if err != nil || len(rows) != 2 {
		t.Fatalf("上限清理之后应剩两条：%d %v", len(rows), err)
	}
	found := map[string]bool{}
	for _, r := range rows {
		found[r.Hash] = true
	}
	if !found[h2] || !found[h3] {
		t.Fatalf("应保留刚写入的两条：%+v", found)
	}
	if statObject(t, st, objectstore.EmbeddingKey("m", h1)) || statObject(t, st, objectstore.ChunkKey(h1)) {
		t.Fatal("淘汰的条目应把对象一起删掉")
	}
	if n := linkCount(t, st, "m", h1); n != 0 {
		t.Fatalf("淘汰的条目不应留链接：%d", n)
	}
	// 命中会把 last_used_at 往后排，刚命中的条目不被删。
	if err := cache.Put(ctx, "u1", "m", []llmproxy.CachedVector{cacheItem(cacheHash(4), "d", 2, 4)}, 0); err != nil {
		t.Fatalf("put after lookup: %v", err)
	}
	if n := vectorRows(t, st); n != 2 {
		t.Fatalf("池里应始终只有两条：%d", n)
	}
}

// TestPostgresEmbeddingPoolMissingObject 覆盖对象缺失：查找按未命中处理，并删掉
// 那一行元数据与链接，下一次嵌入重新建立。
func TestPostgresEmbeddingPoolMissingObject(t *testing.T) {
	st := newTestStore(t)
	cache := NewEmbeddingCache(st)
	cache.SetEmbeddingCacheLimit(1 << 20)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "gone@b.cn"); err != nil {
		t.Fatalf("create user: %v", err)
	}
	h := cacheHash(1)
	if err := cache.Put(ctx, "u1", "m", []llmproxy.CachedVector{cacheItem(h, "text", 2, 1)}, 0); err != nil {
		t.Fatalf("put: %v", err)
	}
	if err := st.objects.Remove(ctx, objectstore.EmbeddingKey("m", h)); err != nil {
		t.Fatalf("remove object: %v", err)
	}
	rows, err := cache.Lookup(ctx, "m", []string{h})
	if err != nil || len(rows) != 0 {
		t.Fatalf("对象缺失应按未命中处理：%d %v", len(rows), err)
	}
	if n := vectorRows(t, st); n != 0 {
		t.Fatalf("对象缺失的元数据应删掉：%d", n)
	}
	if n := linkCount(t, st, "m", h); n != 0 {
		t.Fatalf("对象缺失的链接应删掉：%d", n)
	}
}

// TestPostgresEmbeddingPoolReconcile 覆盖对账：当天范围只比当天写入的条目，缺对象
// 的那一行被删；全量对账删掉早于宽限期、没有元数据的孤儿对象。
func TestPostgresEmbeddingPoolReconcile(t *testing.T) {
	st := newTestStore(t)
	cache := NewEmbeddingCache(st)
	cache.SetEmbeddingCacheLimit(1 << 20)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "reconcile@b.cn"); err != nil {
		t.Fatalf("create user: %v", err)
	}
	h1, h2 := cacheHash(1), cacheHash(2)
	items := []llmproxy.CachedVector{cacheItem(h1, "one", 2, 1), cacheItem(h2, "two", 2, 2)}
	for i := 3; i <= 21; i++ {
		items = append(items, cacheItem(cacheHash(i), fmt.Sprintf("item-%d", i), 2, byte(i)))
	}
	if err := cache.Put(ctx, "u1", "m", items, 0); err != nil {
		t.Fatalf("put: %v", err)
	}
	// 删掉一条的原文对象：对账按“对象不齐”删掉这一行。
	if err := st.objects.Remove(ctx, objectstore.ChunkKey(h1)); err != nil {
		t.Fatalf("remove chunk: %v", err)
	}
	removed, err := cache.Reconcile(ctx, time.Now().UTC().Add(-time.Hour))
	if err != nil || removed != 1 {
		t.Fatalf("当天对账应删一条：%d %v", removed, err)
	}
	if n := vectorRows(t, st); n != 20 {
		t.Fatalf("对账之后应剩 20 条：%d", n)
	}
	// 早于宽限期、没有元数据的孤儿对象在每周的全量对账里移入隔离区（1 / 21 <= 5%）。
	mem, ok := st.objects.(*objectstore.Memory)
	if !ok {
		t.Fatalf("测试库应使用内存对象存储")
	}
	orphan := objectstore.EmbeddingKey("m", cacheHash(99))
	if err := mem.PutAt(ctx, orphan, bytes.NewReader([]byte{1, 2}), objectstore.Info{Size: 2}, time.Now().Add(-2*time.Hour)); err != nil {
		t.Fatalf("put orphan: %v", err)
	}
	if _, err := cache.ReconcileFull(ctx); err != nil {
		t.Fatalf("全量对账：%v", err)
	}
	if statObject(t, st, orphan) {
		t.Fatal("超过宽限期的孤儿对象应从原前缀移走")
	}
	qKey := objectstore.QuarantineKey(time.Now().UTC().Format("2006-01-02"), orphan)
	if !statObject(t, st, qKey) {
		t.Fatalf("孤儿对象应移入隔离区 %s", qKey)
	}
	if rows, err := cache.Lookup(ctx, "m", []string{h2}); err != nil || len(rows) != 1 {
		t.Fatalf("全量对账不应误删正常的条目：%d %v", len(rows), err)
	}
}

// TestPostgresEmbeddingPoolReconcileFullPages 核对每周全量对账分页读取超过一页时
// 仍然逐条核对、不误删正常对象。
func TestPostgresEmbeddingPoolReconcileFullPages(t *testing.T) {
	st := newTestStore(t)
	cache := NewEmbeddingCache(st)
	cache.SetEmbeddingCacheLimit(1 << 20)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "pages@b.cn"); err != nil {
		t.Fatalf("create user: %v", err)
	}
	items := make([]llmproxy.CachedVector, 0, cacheReconcileRows+10)
	for i := 0; i < cacheReconcileRows+10; i++ {
		items = append(items, cacheItem(cacheHash(i+1000), fmt.Sprintf("text-%d", i), 2, byte(i)))
	}
	if err := cache.Put(ctx, "u1", "m", items, 0); err != nil {
		t.Fatalf("put: %v", err)
	}
	removed, err := cache.ReconcileFull(ctx)
	if err != nil || removed != 0 {
		t.Fatalf("全量对账不应删正常条目: %d %v", removed, err)
	}
	if n := vectorRows(t, st); n != len(items) {
		t.Fatalf("全量对账之后条目数应保持 %d，得到 %d", len(items), n)
	}
	if rows, err := cache.Lookup(ctx, "m", []string{items[len(items)-1].Hash}); err != nil || len(rows) != 1 {
		t.Fatalf("最后一页的条目应仍然命中: %d %v", len(rows), err)
	}
}

// TestPostgresEmbeddingPoolReconcileProtections 守住 Z10 在嵌入池对账上的保护：
// 空库不删、超 5% 上限不移动、隔离区满 7 天后清理、开关关闭时不运行。
func TestPostgresEmbeddingPoolReconcileProtections(t *testing.T) {
	st := newTestStore(t)
	cache := NewEmbeddingCache(st)
	ctx := context.Background()
	mem := st.objects.(*objectstore.Memory)
	day0 := time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)
	cache.now = func() time.Time { return day0 }

	orphan := objectstore.EmbeddingKey("m", cacheHash(77))
	if err := mem.PutAt(ctx, orphan, bytes.NewReader([]byte{1, 2}), objectstore.Info{Size: 2}, day0.Add(-2*time.Hour)); err != nil {
		t.Fatalf("put orphan: %v", err)
	}
	// 空库跳过。
	if n, err := cache.ReconcileFull(ctx); err != nil || n != 0 || !statObject(t, st, orphan) {
		t.Fatalf("空库应跳过嵌入池对账: n=%d err=%v exists=%v", n, err, statObject(t, st, orphan))
	}

	// 有账号但 1 个孤儿占 100% > 5%，应拦截不移动。
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "embcap@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	if n, err := cache.ReconcileFull(ctx); err != nil || n != 0 || !statObject(t, st, orphan) {
		t.Fatalf("超过 5%% 应拦截: n=%d err=%v exists=%v", n, err, statObject(t, st, orphan))
	}

	// 开关关闭时跳过。
	cache.SetReconcileEnabled(false)
	qKey := objectstore.QuarantineKey("2026-12-01", orphan)
	if err := mem.PutAt(ctx, qKey, bytes.NewReader([]byte{1, 2}), objectstore.Info{Size: 2}, day0); err != nil {
		t.Fatalf("put quarantine: %v", err)
	}
	cache.now = func() time.Time { return day0.Add(8 * 24 * time.Hour) }
	if n, err := cache.ReconcileFull(ctx); err != nil || n != 0 || !statObject(t, st, qKey) {
		t.Fatalf("开关关闭不应清理隔离区: n=%d err=%v", n, err)
	}

	// 开关开启且满 7 天时清理隔离区。
	cache.SetReconcileEnabled(true)
	if n, err := cache.ReconcileFull(ctx); err != nil || n != 1 || statObject(t, st, qKey) {
		t.Fatalf("满 7 天应清理隔离区对象: n=%d err=%v", n, err)
	}
}

// TestPostgresEmbeddingPoolLookupSkipsRecentTimestampUpdate 守住 Z14 第三项：一天内
// 命中的条目不再写 last_used_at，超过一天的条目会更新，且两者都正常返回。
func TestPostgresEmbeddingPoolLookupSkipsRecentTimestampUpdate(t *testing.T) {
	st := newTestStore(t)
	cache := NewEmbeddingCache(st)
	cache.SetEmbeddingCacheLimit(1 << 20)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "touch@b.cn"); err != nil {
		t.Fatalf("create user: %v", err)
	}
	hRecent, hOld := cacheHash(11), cacheHash(12)
	if err := cache.Put(ctx, "u1", "m", []llmproxy.CachedVector{
		cacheItem(hRecent, "recent", 2, 1),
		cacheItem(hOld, "old", 2, 2),
	}, 0); err != nil {
		t.Fatalf("put: %v", err)
	}
	recentAt := time.Now().UTC().Add(-2 * time.Hour).Truncate(time.Microsecond)
	oldAt := time.Now().UTC().Add(-48 * time.Hour).Truncate(time.Microsecond)
	if _, err := st.pool.Exec(ctx, `UPDATE embedding_vector SET last_used_at = $1 WHERE model = 'm' AND text_hash = $2`, recentAt, hRecent); err != nil {
		t.Fatalf("set recent: %v", err)
	}
	if _, err := st.pool.Exec(ctx, `UPDATE embedding_vector SET last_used_at = $1 WHERE model = 'm' AND text_hash = $2`, oldAt, hOld); err != nil {
		t.Fatalf("set old: %v", err)
	}

	rows, err := cache.Lookup(ctx, "m", []string{hRecent, hOld})
	if err != nil || len(rows) != 2 {
		t.Fatalf("lookup 应同时返回新旧两条: %d %v", len(rows), err)
	}

	var gotRecent, gotOld time.Time
	if err := st.pool.QueryRow(ctx, `SELECT last_used_at FROM embedding_vector WHERE model = 'm' AND text_hash = $1`, hRecent).Scan(&gotRecent); err != nil {
		t.Fatalf("read recent: %v", err)
	}
	if err := st.pool.QueryRow(ctx, `SELECT last_used_at FROM embedding_vector WHERE model = 'm' AND text_hash = $1`, hOld).Scan(&gotOld); err != nil {
		t.Fatalf("read old: %v", err)
	}
	if !gotRecent.UTC().Equal(recentAt) {
		t.Fatalf("一天内命中的条目不应更新 last_used_at: got %v, want %v", gotRecent, recentAt)
	}
	if !gotOld.After(oldAt.Add(time.Hour)) {
		t.Fatalf("超过一天命中的条目应更新 last_used_at: got %v, old %v", gotOld, oldAt)
	}
}

// TestPostgresEmbeddingPoolReconcileRequiresInstallMarker 守住 Z10 建库标记保护：
// 即使账号表与嵌入表都非空，删掉 server_install 标记后对账也会跳过。
func TestPostgresEmbeddingPoolReconcileRequiresInstallMarker(t *testing.T) {
	st := newTestStore(t)
	cache := NewEmbeddingCache(st)
	ctx := context.Background()
	mem := st.objects.(*objectstore.Memory)
	day0 := time.Date(2026, 12, 1, 12, 0, 0, 0, time.UTC)
	cache.now = func() time.Time { return day0 }

	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "marker@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	orphan := objectstore.EmbeddingKey("m", cacheHash(88))
	if err := mem.PutAt(ctx, orphan, bytes.NewReader([]byte{1, 2}), objectstore.Info{Size: 2}, day0.Add(-2*time.Hour)); err != nil {
		t.Fatalf("put orphan: %v", err)
	}
	if _, err := st.pool.Exec(ctx, `DELETE FROM server_install`); err != nil {
		t.Fatalf("delete marker: %v", err)
	}
	if n, err := cache.ReconcileFull(ctx); err != nil || n != 0 || !statObject(t, st, orphan) {
		t.Fatalf("缺少建库标记时不应清理对象: n=%d err=%v exists=%v", n, err, statObject(t, st, orphan))
	}
}
