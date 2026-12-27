package llmproxy

import (
	"context"
	"io"
	"math"
	"time"
)

// roundDeadline 把客户端带来的本轮剩余预算换成截止时间：客户端不给值时返回零
// 时间，只按本机时限执行；超过 RoundBudgetMax 的值按上限截断；值为 0 时截止
// 时间就是现在。传递的是一段时长而不是绝对时间，两端时钟不一致也不受影响。
func (p *Proxy) roundDeadline(raw *int64) time.Time {
	if raw == nil {
		return time.Time{}
	}
	// 先限制毫秒数，避免合法的 int64 在换算纳秒时溢出。
	ms := min(max(*raw, 0), math.MaxInt64/int64(time.Millisecond))
	left := time.Duration(ms) * time.Millisecond
	if limit := p.cfg.RoundBudgetMax; limit > 0 && left > limit {
		left = limit
	}
	return p.now().Add(left)
}

// responseTimeout 是整段回答在服务端这一侧的时限：取 StreamTotalTimeout 与本轮
// 剩余预算中较小的一个，没有客户端预算时只按 StreamTotalTimeout。第二个返回值表示
// 这个时限是不是取自客户端预算，超时后的说明据此区分“这一轮预算用完”与“服务端
// 上限到点”。
func (p *Proxy) responseTimeout(deadline time.Time) (time.Duration, bool) {
	limit := p.cfg.StreamTotalTimeout
	if deadline.IsZero() {
		return limit, false
	}
	if left := deadline.Sub(p.now()); limit <= 0 || left < limit {
		return left, true
	}
	return limit, false
}

// roundExpiredError 让首字与整轮的超时都能区分预算耗尽和服务端超时。
type roundExpiredError struct{}

func (roundExpiredError) Error() string { return context.DeadlineExceeded.Error() }
func (roundExpiredError) Unwrap() error { return context.DeadlineExceeded }

var errRoundExpired error = roundExpiredError{}

// 两种响应共用截止原因。即使首字时限、整轮预算和客户端取消先后接近，
// 仍可以从上游请求的上下文分清是何种时限先到。
func (p *Proxy) responseContext(ctx context.Context, deadline time.Time) (context.Context, context.CancelFunc) {
	total, fromBudget := p.responseTimeout(deadline)
	if fromBudget {
		return context.WithTimeoutCause(ctx, total, errRoundExpired)
	}
	if total > 0 {
		return context.WithTimeout(ctx, total)
	}
	return ctx, func() {}
}

// 空闲时限只约束一次等待上游字节的时间。读完之后等待队列腾出空间或按节奏
// 写回正文时不计空闲，否则已经从上游收齐的回答仍会在写回途中被截断。
type idleReader struct {
	body    io.Reader
	timeout time.Duration
	timer   *time.Timer
	cancel  context.CancelCauseFunc
}

func (r *idleReader) Read(b []byte) (int, error) {
	if r.timer == nil {
		r.timer = time.AfterFunc(r.timeout, func() { r.cancel(context.DeadlineExceeded) })
	} else {
		r.timer.Reset(r.timeout)
	}
	n, err := r.body.Read(b)
	r.timer.Stop()
	return n, err
}

// firstOutputBudget 给这一次流式尝试分到等待首个有效输出的时间：不超过
// FirstOutputTimeout（没有配置时退回 HeaderTimeout），也不超过本轮剩余预算按
// 还能尝试的候选数平分的份额，首发与备用因此都落在同一轮预算内。返回的第二个值
// 表示这个时限取自本轮剩余预算、而且这是最后一次允许的尝试，它到点就等于预算
// 用完，调用方据此回 504 而不是把来源的首字超时当成来源故障。没有配置任何时限、
// 也没有客户端预算时返回 0，表示不设这个期限；本轮预算是否已经用完由 dispatch
// 在发起尝试之前核对。
func (p *Proxy) firstOutputBudget(plan *attemptPlan, index int, deadline time.Time) (time.Duration, bool) {
	limit := p.cfg.FirstOutputTimeout
	if limit <= 0 {
		limit = p.cfg.HeaderTimeout
	}
	if deadline.IsZero() {
		return limit, false
	}
	left := deadline.Sub(p.now())
	if left <= 0 {
		return 0, false
	}
	remaining := len(plan.candidates) - index
	if p.cfg.MaxAttempts > 0 {
		if room := p.cfg.MaxAttempts - plan.started; room < remaining {
			remaining = room
		}
	}
	if remaining < 1 {
		remaining = 1
	}
	share := left / time.Duration(remaining)
	if limit <= 0 || share < limit {
		return share, remaining <= 1
	}
	return limit, false
}
