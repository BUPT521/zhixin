package llmproxy

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"sync"
)

// EmbeddingCache 是共享的嵌入池（ADR-0030 决定第 3 条）。检索索引由客户端维护，
// 服务端只保存“模型与文本哈希到向量”这一层，用来消掉换机、重建与切换模型时的
// 重复嵌入。池是派生数据：可以从业务库与嵌入服务重建，不进入数据包与整库备份，
// 随清除云端数据与删除账号一起回收。
//
// 键是模型与文本哈希，不含账号：同一段文本在同一个模型下只有一份原文、一个向量
// 与一行元数据，账号维度只留在链接表里。同名模型必须保持同一个向量空间，换部署
// 要换对外模型名，改维度要删掉这个模型的条目，见 ADR-0029。
//
// 清除云端数据与写入之间用账号的代次排除竞争（ADR-0037）：嵌入请求在调用来源
// 之前读一次代次，写入时由实现在自己的事务里再读一次比较，对不上说明期间清空过
// 一次，这次写入丢弃；清除时把代次加一并删链接，两步在同一把账号锁内完成。
type EmbeddingCache interface {
	// Lookup 返回这个模型下池里已有的向量，并按命中更新 last_used_at。查找按池
	// 返回，不按账号过滤：公共教材只付一次嵌入费用。没有命中的哈希不出现在结果
	// 里；顺序由实现决定，调用方按哈希自己对应。
	Lookup(ctx context.Context, model string, hashes []string) ([]CachedVector, error)
	// Put 写入一批条目，已经存在的条目保持原值。Text 是这段文本的原文，写进
	// chunks/ 下的对象，供换模型或改维度之后重算；Vector 写进 embeddings/ 下的
	// 对象。对象写完之后才在同一个事务里写元数据与链接，并按实例级上限淘汰最久
	// 未用的条目。expectedGeneration 是请求开始时读到的代次；事务内当前代次与它
	// 不一致时放弃这次写入并返回 nil，因为这次算出的向量属于清除之前的数据。
	Put(ctx context.Context, userID, model string, items []CachedVector, expectedGeneration int64) error
	// DeleteModel 删除一个对外模型的条目、链接与对象；管理后台删除模型或改变
	// 维度时调用。
	DeleteModel(ctx context.Context, model string) error
	// DeleteUser 删除一个账号的链接，并回收只被它用过的条目与对象；删除账号时
	// 调用。
	DeleteUser(ctx context.Context, userID string) error
	// Generation 返回账号当前的缓存代次；没有清空过时是 0。嵌入请求在调用来源
	// 之前读一次，写入时传回 Put 比较。
	Generation(ctx context.Context, userID string) (int64, error)
	// PurgeUser 原子地删除账号的链接、把代次加一并回收没有链接的条目；
	// 清除云端数据时调用。比较代次的对象是链接：元数据可以与别的账号共用，
	// 代次只决定这次请求能不能写链接。
	PurgeUser(ctx context.Context, userID string) error
}

// CachedVector 是池里的一条：文本哈希、原文、维度与小端序 FP16 的向量。写入时
// Text 是这段文本本身，查找返回的条目不带原文，原文不在热路径上。
type CachedVector struct {
	Hash   string
	Text   string
	Dim    int
	Vector []byte
}

// cacheLimits 是缓存实现接收实例级字节上限的约定：上限只有配置一处来源，装配
// 时由 Proxy 注入。内存与 PostgreSQL 两种实现都实现这个方法。
type cacheLimits interface {
	SetEmbeddingCacheLimit(bytes int64)
}

// textHash 返回片段文本按 UTF-8 字节计算的 SHA-256 小写十六进制。客户端与服务端
// 对同一段文本使用同一口径：切片与规范化只在客户端做一次，两边不再额外处理。
func textHash(text string) string {
	sum := sha256.Sum256([]byte(text))
	return hex.EncodeToString(sum[:])
}

// cacheEntryBytes 是一条条目在池里占用的字节：原文对象与向量对象合计。上限按
// 这个数求和，与元数据表的 bytes 列同一个口径。
func cacheEntryBytes(text string, vector []byte) int64 {
	return int64(len(text)) + int64(len(vector))
}

// encodeVector 把浮点数组转成小端序 FP16。缓存与查找接口都用这个格式，客户端
// 解码之后按现有方式归一化。
func encodeVector(v []float32) []byte {
	out := make([]byte, len(v)*2)
	for i, f := range v {
		binary.LittleEndian.PutUint16(out[i*2:], float32ToFloat16(f))
	}
	return out
}

// float32ToFloat16 按 IEEE 754 把 float32 转成 float16，舍入为就近取偶。溢出按
// 正负无穷处理，下溢到 0；向量的分量在这个范围内，NaN 只在提供方返回坏数据时
// 出现，照实写成 NaN，不悄悄换成 0。
func float32ToFloat16(f float32) uint16 {
	bits := math.Float32bits(f)
	sign := uint16(bits>>16) & 0x8000
	exp := int((bits >> 23) & 0xff)
	mant := bits & 0x7fffff
	switch {
	case exp == 0xff:
		if mant != 0 {
			return sign | 0x7e00 // NaN
		}
		return sign | 0x7c00 // Inf
	}
	e := exp - 127 + 15
	if e >= 0x1f {
		return sign | 0x7c00
	}
	if e <= 0 {
		if e < -10 {
			return sign
		}
		mant |= 0x800000
		shift := uint(14 - e)
		half := mant >> shift
		rem := mant & (1<<shift - 1)
		halfway := uint32(1) << (shift - 1)
		if rem > halfway || (rem == halfway && half&1 == 1) {
			half++
		}
		return sign | uint16(half)
	}
	half := uint16(e)<<10 | uint16(mant>>13)
	rem := mant & 0x1fff
	if rem > 0x1000 || (rem == 0x1000 && half&1 == 1) {
		half++
	}
	return sign | half
}

// parseEmbedding 把提供方返回的一条向量解成浮点数。OpenAI 兼容接口默认返回浮点
// 数组，请求带 encoding_format=base64 时返回小端序 FP32 的 base64；两种都要能
// 写进缓存，因为客户端可以自己指定编码格式。
func parseEmbedding(raw json.RawMessage) ([]float32, error) {
	t := bytes.TrimSpace(raw)
	if len(t) == 0 || bytes.Equal(t, []byte("null")) {
		return nil, errors.New("llmproxy: 向量为空")
	}
	if t[0] == '[' {
		var v []float32
		if err := json.Unmarshal(t, &v); err != nil {
			return nil, fmt.Errorf("llmproxy: 向量不是浮点数组: %w", err)
		}
		return v, nil
	}
	var s string
	if err := json.Unmarshal(t, &s); err != nil {
		return nil, errors.New("llmproxy: 向量既不是浮点数组也不是 base64 字符串")
	}
	b, err := base64.StdEncoding.DecodeString(s)
	if err != nil {
		b, err = base64.RawStdEncoding.DecodeString(s)
	}
	if err != nil {
		return nil, errors.New("llmproxy: 向量的 base64 不合法")
	}
	if len(b) == 0 || len(b)%4 != 0 {
		return nil, errors.New("llmproxy: base64 向量的长度不是 FP32 的整数倍")
	}
	out := make([]float32, len(b)/4)
	for i := range out {
		out[i] = math.Float32frombits(binary.LittleEndian.Uint32(b[i*4:]))
	}
	return out, nil
}

// MemoryEmbeddingCache 是进程内的 EmbeddingCache，用于本地联调与测试。条目按
// 模型与哈希保存，账号维度只留链接表；上限按全部条目的字节合计淘汰最久未用的
// 条目；代次与链接共用同一把锁，清除与写入因此在本进程内是串行的。
type MemoryEmbeddingCache struct {
	mu    sync.Mutex
	limit int64
	seq   uint64
	used  int64
	rows  map[memoryVectorKey]*memoryVectorRow
	// links 是账号到它存过的条目的映射，删除账号与清除云端数据时按它回收只被
	// 这个账号用过的条目。
	links map[string]map[memoryVectorKey]bool
	// gens 是每个账号的缓存代次，清除云端数据时加一。账号 id 不复用，删号清理
	// 不回收这里的键。
	gens map[string]int64
}

type memoryVectorKey struct{ model, hash string }

type memoryVectorRow struct {
	text   string
	dim    int
	vector []byte
	usedAt uint64
}

// NewMemoryEmbeddingCache 建一份空的进程内缓存；上限由装配时的
// SetEmbeddingCacheLimit 注入，0 表示不限制。
func NewMemoryEmbeddingCache() *MemoryEmbeddingCache {
	return &MemoryEmbeddingCache{
		rows:  map[memoryVectorKey]*memoryVectorRow{},
		links: map[string]map[memoryVectorKey]bool{},
		gens:  map[string]int64{},
	}
}

// SetEmbeddingCacheLimit 注入实例级的字节上限；由 Proxy 装配时调用。改为更小的
// 上限时下一次写入才淘汰，读路径不因为改配置而变慢。
func (m *MemoryEmbeddingCache) SetEmbeddingCacheLimit(bytes int64) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.limit = bytes
}

func (m *MemoryEmbeddingCache) Lookup(_ context.Context, model string, hashes []string) ([]CachedVector, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := make([]CachedVector, 0, len(hashes))
	seen := make(map[string]bool, len(hashes))
	for _, h := range hashes {
		if seen[h] {
			continue
		}
		seen[h] = true
		row, ok := m.rows[memoryVectorKey{model, h}]
		if !ok {
			continue
		}
		m.seq++
		row.usedAt = m.seq
		out = append(out, CachedVector{Hash: h, Dim: row.dim, Vector: row.vector})
	}
	return out, nil
}

func (m *MemoryEmbeddingCache) Put(_ context.Context, userID, model string, items []CachedVector, expectedGeneration int64) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	// 代次对不上说明请求开始之后清空过一次，这次算出的向量属于清除之前的数据，
	// 丢掉而不是写回池里。
	if m.gens[userID] != expectedGeneration {
		return nil
	}
	for _, item := range items {
		key := memoryVectorKey{model, item.Hash}
		if _, ok := m.rows[key]; !ok {
			m.seq++
			m.rows[key] = &memoryVectorRow{
				text: item.Text, dim: item.Dim, vector: item.Vector, usedAt: m.seq,
			}
			m.used += cacheEntryBytes(item.Text, item.Vector)
		}
		links := m.links[userID]
		if links == nil {
			links = map[memoryVectorKey]bool{}
			m.links[userID] = links
		}
		links[key] = true
	}
	m.trimLocked()
	return nil
}

// trimLocked 按 last_used_at 淘汰池里最久的条目，直到回到上限之内；条目被淘汰
// 时它的链接一并删掉。调用方必须持有 m.mu。
func (m *MemoryEmbeddingCache) trimLocked() {
	if m.limit <= 0 {
		return
	}
	for m.used > m.limit {
		var oldestKey memoryVectorKey
		var oldest *memoryVectorRow
		for key, row := range m.rows {
			if oldest == nil || row.usedAt < oldest.usedAt {
				oldestKey, oldest = key, row
			}
		}
		if oldest == nil {
			return
		}
		m.removeLocked(oldestKey)
	}
}

// removeLocked 删掉一条条目、它的字节合计与全部指向它的链接。调用方必须持有
// m.mu。
func (m *MemoryEmbeddingCache) removeLocked(key memoryVectorKey) {
	row, ok := m.rows[key]
	if !ok {
		return
	}
	delete(m.rows, key)
	m.used -= cacheEntryBytes(row.text, row.vector)
	for _, links := range m.links {
		delete(links, key)
	}
}

// DeleteModel 删除一个模型的条目与指向它们的链接。
func (m *MemoryEmbeddingCache) DeleteModel(_ context.Context, model string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	for key := range m.rows {
		if key.model == model {
			m.removeLocked(key)
		}
	}
	return nil
}

// DeleteUser 删除一个账号的链接，并回收只被它用过的条目。
func (m *MemoryEmbeddingCache) DeleteUser(_ context.Context, userID string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.removeLinksLocked(userID)
	return nil
}

// Generation 返回账号当前的缓存代次；还没有清空过时是 0。
func (m *MemoryEmbeddingCache) Generation(_ context.Context, userID string) (int64, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.gens[userID], nil
}

// PurgeUser 删除账号的链接并把代次加一；两步在同一把锁内完成，写入方在别处读到
// 的代次与这里加一之间的顺序因此是确定的。没有链接的条目同时回收。
func (m *MemoryEmbeddingCache) PurgeUser(_ context.Context, userID string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.gens[userID]++
	m.removeLinksLocked(userID)
	return nil
}

// removeLinksLocked 删掉一个账号的全部链接，并回收没有链接的条目。调用方必须
// 持有 m.mu。
func (m *MemoryEmbeddingCache) removeLinksLocked(userID string) {
	links := m.links[userID]
	delete(m.links, userID)
	for key := range links {
		still := false
		for _, other := range m.links {
			if other[key] {
				still = true
				break
			}
		}
		if !still {
			m.removeLocked(key)
		}
	}
}

// Bytes 返回池里全部条目的字节合计，供测试核对上限淘汰。
func (m *MemoryEmbeddingCache) Bytes() int64 {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.used
}

// Texts 返回一条条目保存的原文，供测试核对原文与向量一起进池。
func (m *MemoryEmbeddingCache) Texts(model, hash string) (string, bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	row, ok := m.rows[memoryVectorKey{model, hash}]
	if !ok {
		return "", false
	}
	return row.text, true
}

var (
	_ EmbeddingCache = (*MemoryEmbeddingCache)(nil)
	_ cacheLimits    = (*MemoryEmbeddingCache)(nil)
)
