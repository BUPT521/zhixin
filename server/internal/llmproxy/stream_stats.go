package llmproxy

import (
	"context"
	"errors"
	"time"
)

// 每次来源尝试独享一份统计。读取协程负责事件间隔，写出协程负责节奏，
// 两者都退出后才记录日志。固定分桶避免长回答按事件数占用内存。
type streamStats struct {
	first, last, readEnd                                time.Time
	replay                                              int
	gaps                                                durationBuckets
	waits                                               durationBuckets
	recoveries, canceled, compactions, overflows, runes int
}

type durationBuckets struct {
	Count   int
	TotalUS int64
	MaxUS   int64
	Bins    [6]int
}

func (b *durationBuckets) add(d time.Duration) {
	us := max(d.Microseconds(), 0)
	b.Count++
	b.TotalUS += us
	b.MaxUS = max(b.MaxUS, us)
	index := 0
	for _, limit := range [...]int64{1000, 10000, 50000, 200000, 1000000} {
		if us <= limit {
			break
		}
		index++
	}
	b.Bins[index]++
}

func (s *streamStats) event(now time.Time) {
	if s.last.IsZero() {
		s.first = now
	} else {
		s.gaps.add(now.Sub(s.last))
	}
	s.last = now
}

func (s *streamStats) gateResult(g prelude) string {
	switch {
	case g.timeout:
		return "first_timeout"
	case errors.Is(g.err, errPreludeTooLarge):
		s.overflows++
		return "prelude_limit"
	case errors.Is(g.err, errReasoningPreludeTooLarge):
		s.overflows++
		return "scan_limit"
	case g.err != nil:
		return "prelude_error"
	case g.failure != nil:
		return "prelude_failed"
	}
	return ""
}

func streamResult(ctx context.Context, end responseCompletion, err error, writeFailed bool) string {
	switch {
	case writeFailed:
		return "write_failed"
	case errors.Is(context.Cause(ctx), errStreamShutdown) && end == responseInterrupted:
		return "shutdown"
	case errors.Is(err, errResponseTooLarge):
		return "response_limit"
	case errors.Is(err, context.DeadlineExceeded):
		return "timeout"
	case errors.Is(err, context.Canceled):
		return "canceled"
	}
	return [...]string{"interrupted", "completed", "output_limit", "incomplete", "failed"}[end]
}

// 仅使用配置中的路由标识和固定结果码，禁止传入来源错误原文。
func (p *Proxy) logStream(model string, rt liveRoute, s *streamStats, result string) {
	var tail *int64
	if !s.readEnd.IsZero() {
		us := time.Since(s.readEnd).Microseconds()
		tail = &us
	}
	p.log.Info("stream_stats", "provider", rt.Provider.ID, "model", model, "upstream_model", rt.UpstreamModel,
		"result", result, "gaps", s.gaps, "waits", s.waits, "recoveries", s.recoveries,
		"wait_canceled", s.canceled, "compactions", s.compactions, "overflows", s.overflows,
		"text_runes", s.runes, "span_us", s.last.Sub(s.first).Microseconds(), "tail_us", tail)
}
