package llmproxy

import (
	"math"
	"math/big"
)

// 计费 token 的折算口径。
//
// 上游按输入是否命中上下文缓存分开计价，命中与未命中的单价差到五十倍（DeepSeek
// 谷价每百万 token：命中输入 0.003、未命中输入 0.15、输出 0.6 美元），所以额度
// 与已购余额不能按“一个 token 顶一个 token”扣，否则全是缓存命中的账号与全是
// 未命中的账号付一样的钱，而前者的成本只有后者的五十分之一。
//
// 权重以“一个未命中输入的 token”为 1：命中缓存的输入记 1/50，输出记 4。乘以
// 分母 50 之后全是整数，按 fiftieths 累加再四舍五入成整 token，单次调用的误差
// 不超过半个 token，相对一次对话的用量可以忽略。
const (
	billedScale    = 50
	billedHitUnit  = 1
	billedMissUnit = billedScale
	billedOutUnit  = 4 * billedScale
)

// Usage 是一次调用的用量。Input 与 Cached 是来源报告的输入量与其中命中上下文
// 缓存的部分，Output 是输出量。来源只报总量时 Input 与 Cached 为 0，此时按原始
// token 记账，见 Billed。
//
// CachedReported 记录来源这次有没有给出 cached_tokens。给了而值为 0 表示这次确实
// 没有命中，没有给表示这次拿不到命中数据；后台统计把两者分开，因为把缺报当成
// 零命中会让命中率偏低，据此判断路由好坏就会判断错。它只用于统计，不参与折算。
type Usage struct {
	Input, Cached, Output int64
	CachedReported        bool
}

func (u Usage) Total() int64 { return u.Input + u.Output }

// Billed 按聊天的缓存与输出权重折算 token；嵌入的原始 token 交给 quotaCost 折算。
// 聊天来源只报总量时也保留原始 token，以免误按输出权重计费。
func (u Usage) Billed(kind Kind) int64 {
	if kind == KindEmbedding || u.Input <= 0 {
		return u.Total()
	}
	cached := min(max(u.Cached, 0), u.Input)
	miss := u.Input - cached
	output := max(u.Output, 0)
	units := miss*billedMissUnit + cached*billedHitUnit + output*billedOutUnit
	return (units + billedScale/2) / billedScale
}

// reserve 是这次用量在预留阶段该占的计费 token 数；标注为估算时按同一口径折算，
// 估算里的输入一律当作未命中缓存，宁可多留一点。
func (u Usage) reserve(kind Kind) int64 {
	if kind == KindEmbedding {
		return u.Total()
	}
	return (u.Input*billedMissUnit + u.Output*billedOutUnit + billedScale/2) / billedScale
}

// quotaCost uses the same embedding rate for reservation and settlement. Round
// positive usage up to one billed token so separate small requests still count.
func (p *Proxy) quotaCost(kind Kind, tokens int64) int64 {
	if kind != KindEmbedding || tokens <= 0 {
		return tokens
	}
	const scale int64 = 1000
	rate := p.cfg.EmbeddingBillingPermille
	if rate == 0 {
		// Handler configurations constructed in code can keep one-to-one accounting.
		return tokens
	}
	whole := tokens / scale
	remainder := (tokens%scale*rate + scale - 1) / scale
	if whole > (math.MaxInt64-remainder)/rate {
		return math.MaxInt64
	}
	return whole*rate + remainder
}

const microYuanScale int64 = 1_000_000

// hasPrices 报告一条路由是否已填写计费所需的全部单价（ADR-0072）。
// 嵌入只要求未命中输入单价，聊天要求未命中输入、命中输入与输出三项齐全。
func hasPrices(kind Kind, rt Route) bool {
	if rt.InputPrice == nil || *rt.InputPrice < 0 {
		return false
	}
	if kind == KindEmbedding {
		return true
	}
	return rt.CachedInputPrice != nil && *rt.CachedInputPrice >= 0 &&
		rt.OutputPrice != nil && *rt.OutputPrice >= 0
}

// CostMicroYuan 按路由单价（微元每百万 token）计算本次用量的成本微元（ADR-0072）。
// 路由缺价时返回 (0, false)；单价齐全时三项用量乘各自单价累加后除以一百万并四舍五入。
func CostMicroYuan(kind Kind, rt Route, u Usage) (int64, bool) {
	if !hasPrices(kind, rt) {
		return 0, false
	}
	if kind == KindEmbedding {
		return costFromTerms([2]int64{max(u.Total(), 0), *rt.InputPrice}), true
	}
	var miss, cached int64
	if u.Input > 0 {
		cached = min(max(u.Cached, 0), u.Input)
		miss = u.Input - cached
	}
	output := max(u.Output, 0)
	return costFromTerms(
		[2]int64{miss, *rt.InputPrice},
		[2]int64{cached, *rt.CachedInputPrice},
		[2]int64{output, *rt.OutputPrice},
	), true
}

func costFromTerms(terms ...[2]int64) int64 {
	total := new(big.Int)
	for _, term := range terms {
		tokens, price := term[0], term[1]
		if tokens <= 0 || price <= 0 {
			continue
		}
		total.Add(total, new(big.Int).Mul(big.NewInt(tokens), big.NewInt(price)))
	}
	if total.Sign() == 0 {
		return 0
	}
	total.Add(total, big.NewInt(microYuanScale/2))
	total.Div(total, big.NewInt(microYuanScale))
	if !total.IsInt64() {
		return math.MaxInt64
	}
	return total.Int64()
}
