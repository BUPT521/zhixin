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

// SplitCost 是当天账号用量按调用凭据拆开的两份成本微元：App 是访问令牌发起的
// 应用门用量，Key 是模型代理密钥发起的开放门用量。两扇门的口径不同：每日免费
// 额度只冲抵 App 这一份，Key 这一份整额由购买积分承担，也不进实例的免费成本
// 预算（llm_instance_usage），见 ADR-0156 决定 4。
type SplitCost struct {
	App, Key int64
	// 已有明细的应用请求按预留和结算时的分配保留免费、购买两部分。
	// 反序结算期间，同一份免费额度可能暂时同时出现在预留和回执中。
	AppFree, AppPaid int64
}

// Total 返回两份之和。
func (s SplitCost) Total() int64 { return s.App + s.Key }

// FreeRemaining 从当天额度中减去已经占用的免费量。调高额度后，已付费的
// 请求不占新增额度；尚无分项明细的旧用量仍按原来的合计口径计算。
func (s SplitCost) FreeRemaining(limit int64) int64 {
	return FreeRemaining(limit, max(s.AppFree, s.App-s.AppPaid))
}

// Chargeable 对有明细的请求保留原分配，调低额度也不向已获免费授权的请求追扣。
// 剩余的未分配量可能来自旧用量或尚待调回的并发预留，仍按当天额度判断。
func (s SplitCost) Chargeable(limit int64, limited bool) int64 {
	app := s.AppPaid
	if limited {
		app = max(app, s.App-max(limit, s.AppFree))
	}
	return app + s.Key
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

// PointsToMicroYuan 沿用旧库字段名称，返回最小积分单位数，perPoint 为每积分的单位数；面值没有配置（测试与
// 内存联调）时按 1 计。调用方保证积分不超过 config.MaxDailyFreePoints 这一量级，
// 乘积不会溢出。
func PointsToMicroYuan(points, perPoint int64) int64 {
	if perPoint <= 0 {
		perPoint = 1
	}
	return points * perPoint
}

// MicroYuanToPoints 把成本微元折成整积分，向上取整：不足一分的用量也占一分，与
// 核销按当天累计向上取整同一方向（docs/积分规则.md 第 5 条）。
func MicroYuanToPoints(microYuan, perPoint int64) int64 {
	if microYuan <= 0 {
		return 0
	}
	if perPoint <= 0 {
		perPoint = 1
	}
	return (microYuan + perPoint - 1) / perPoint
}

// MicroYuanToTenthPoints 把成本微元折成积分并四舍五入到一位小数，供按用途分列的
// 用量展示：两类各自取整之后相加会与合计对不上，保留一位小数时误差看不出来。
func MicroYuanToTenthPoints(microYuan, perPoint int64) float64 {
	if microYuan <= 0 {
		return 0
	}
	if perPoint <= 0 {
		perPoint = 1
	}
	tenths := (microYuan*10 + perPoint/2) / perPoint
	return float64(tenths) / 10
}
