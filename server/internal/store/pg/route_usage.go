package pg

import (
	"context"

	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/store/db"
)

var (
	_ llmproxy.UsageStore      = (*Store)(nil)
	_ llmproxy.CacheUsageStore = (*Store)(nil)
)

func (s *Store) AddRouteUsage(ctx context.Context, row llmproxy.RouteUsage) error {
	day, err := pgDate(row.Day)
	if err != nil {
		return err
	}
	return s.q.AddRouteUsage(ctx, db.AddRouteUsageParams{
		Day: day, Kind: string(row.Kind), Model: row.Model, ProviderID: row.ProviderID,
		UpstreamModel: row.UpstreamModel, Attempts: row.Attempts, FirstAttempts: row.FirstAttempts,
		FailoverAttempts: row.FailoverAttempts, Successes: row.Successes,
		TruncatedAttempts: row.TruncatedAttempts, CanceledAttempts: row.CanceledAttempts,
		Tokens: row.Tokens, EstimatedTokens: row.EstimatedTokens,
		InputTokens: row.InputTokens, CachedTokens: row.CachedTokens,
		FirstInputTokens: row.FirstInputTokens, FirstCachedTokens: row.FirstCachedTokens,
		FailoverInputTokens: row.FailoverInputTokens, FailoverCachedTokens: row.FailoverCachedTokens,
		FirstInputReports: row.FirstInputReports, FirstCachedReports: row.FirstCachedReports,
		FailoverInputReports: row.FailoverInputReports, FailoverCachedReports: row.FailoverCachedReports,
		CostMicroYuan: row.CostMicroYuan,
	})
}

func (s *Store) RouteUsage(ctx context.Context, from, to string) ([]llmproxy.RouteUsage, error) {
	start, err := pgDate(from)
	if err != nil {
		return nil, err
	}
	end, err := pgDate(to)
	if err != nil {
		return nil, err
	}
	rows, err := s.q.ListRouteUsage(ctx, db.ListRouteUsageParams{FromDay: start, ToDay: end})
	if err != nil {
		return nil, err
	}
	out := make([]llmproxy.RouteUsage, 0, len(rows))
	for _, row := range rows {
		out = append(out, llmproxy.RouteUsage{
			Day: row.Day.Time.Format("2006-01-02"),
			RouteUsageKey: llmproxy.RouteUsageKey{
				Kind: llmproxy.Kind(row.Kind), Model: row.Model, ProviderID: row.ProviderID, UpstreamModel: row.UpstreamModel,
			},
			UsageCounts: llmproxy.UsageCounts{
				Attempts: row.Attempts, FirstAttempts: row.FirstAttempts, FailoverAttempts: row.FailoverAttempts,
				TruncatedAttempts: row.TruncatedAttempts, CanceledAttempts: row.CanceledAttempts,
				Successes: row.Successes, Tokens: row.Tokens, EstimatedTokens: row.EstimatedTokens,
				InputTokens: row.InputTokens, CachedTokens: row.CachedTokens,
				FirstInputTokens: row.FirstInputTokens, FirstCachedTokens: row.FirstCachedTokens,
				FailoverInputTokens: row.FailoverInputTokens, FailoverCachedTokens: row.FailoverCachedTokens,
				FirstInputReports: row.FirstInputReports, FirstCachedReports: row.FirstCachedReports,
				FailoverInputReports: row.FailoverInputReports, FailoverCachedReports: row.FailoverCachedReports,
				CostMicroYuan: row.CostMicroYuan,
			},
		})
	}
	return out, nil
}

// AddEmbeddingCacheUsage 累加嵌入池当天的查找命中与写入计数（ADR-0030 实施
// 方案第 5 节第 8 条）。它和路由用量同一个出口，后台在同一个报表里读。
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
