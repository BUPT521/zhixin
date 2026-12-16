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
// 时由 Proxy 注入。
type cacheLimits interface {
	SetEmbeddingCacheLimit(bytes int64)
}

// textHash 返回片段文本按 UTF-8 字节计算的 SHA-256 小写十六进制。客户端与服务端
// 对同一段文本使用同一口径：切片与规范化只在客户端做一次，两边不再额外处理。
func textHash(text string) string {
	sum := sha256.Sum256([]byte(text))
	return hex.EncodeToString(sum[:])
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
