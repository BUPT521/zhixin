package llmproxy

import (
	"math"
	"math/big"
)

// Usage 是一次调用的用量。Input 与 Cached 是来源报告的输入量与其中命中上下文
// 缓存的部分，Output 是输出量。来源只报总量时 Input 与 Cached 为 0，此时按输入
// 估算加已转出输出或总量结算，具体扣减由路由单价折算成本微元。
//
// CachedReported 记录来源这次有没有给出 cached_tokens。给了而值为 0 表示这次确实
// 没有命中，没有给表示这次拿不到命中数据；后台统计把两者分开，因为把缺报当成
// 零命中会让命中率偏低，据此判断路由好坏就会判断错。它只用于统计，不参与折算。
type Usage struct {
	Input, Cached, Output int64
	CachedReported        bool
}

func (u Usage) Total() int64 { return u.Input + u.Output }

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

// reserveCostMicroYuan 计算一次尝试在预留阶段应当占用的成本微元（ADR-0072）。
// 路由缺价时返回 (0, false)；收费路由的正数 token 至少预留 1 微元，避免极小请求
// 绕过额度检查，零单价路由返回 (0, true)。
func reserveCostMicroYuan(kind Kind, rt Route, estimate Usage) (int64, bool) {
	u := Usage{Input: estimate.Input, Output: estimate.Output}
	if kind == KindEmbedding {
		u = Usage{Input: estimate.Total()}
	}
	cost, priced := CostMicroYuan(kind, rt, u)
	if !priced {
		return 0, false
	}
	if cost == 0 && u.Total() > 0 && hasNonZeroPrice(kind, rt) {
		return 1, true
	}
	return cost, true
}

func hasNonZeroPrice(kind Kind, rt Route) bool {
	if rt.InputPrice != nil && *rt.InputPrice > 0 {
		return true
	}
	if kind == KindEmbedding {
		return false
	}
	return (rt.CachedInputPrice != nil && *rt.CachedInputPrice > 0) ||
		(rt.OutputPrice != nil && *rt.OutputPrice > 0)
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
