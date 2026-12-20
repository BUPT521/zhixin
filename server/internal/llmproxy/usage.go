package llmproxy

import (
	"context"
)

// CacheUsage 是嵌入池按自然日与对外模型汇总的计数：查找命中的条数与写入的条数
// （ADR-0030 实施方案第 5 节第 8 条）。它不含账号、文本与哈希，只让后台看出
// 命中比例，重建慢时能分辨是没命中还是对象存储慢。
//
// 路由用量已经改走结构化日志（ADR-0156 决定 2），这里只剩嵌入池的计数。
type CacheUsage struct {
	Day    string
	Model  string
	Hits   int64
	Writes int64
}

// CacheUsageStore 是记录嵌入池计数的出口。装配处注入的用量存储不一定提供这两个
// 方法，处理器按可选能力使用。
type CacheUsageStore interface {
	AddEmbeddingCacheUsage(context.Context, CacheUsage) error
	EmbeddingCacheUsage(ctx context.Context, from, to string) ([]CacheUsage, error)
}

// UsageStore 是 token 用量统计的出口。路由用量已经改走结构化日志，目前只剩
// 嵌入池的命中与写入计数，由 SetUsageStore 注入；嵌入池随 ADR-0156 决定 1
// 移除之后这一层一并删除。
type UsageStore interface {
	CacheUsageStore
}

// SetUsageStore is called during server assembly, before serving requests.
func (p *Proxy) SetUsageStore(store UsageStore) { p.usage = store }
