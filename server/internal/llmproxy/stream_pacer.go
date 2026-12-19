package llmproxy

import (
	"context"
	"encoding/json"
	"time"
	"unicode/utf8"
)

const (
	// streamTextRate 是流式正文的稳定下发速度，单位是每秒的字符数。按六十帧的
	// 界面计算，每帧约四个字；来源的平均生成速度大多低于这个值，所以它通常只把
	// 一次读回的多个增量摊开，不拖慢正常生成。
	streamTextRate = 240.0
	// streamTextDelayBudget 是连续追赶期间为摊开正文额外等待的总时长上限。来源
	// 很快或者增量很密时，超过这个上限就不再等待，已经转出的正文照常交付；来源
	// 停顿到节奏追上之后额度重新可用，长回答里反复出现的突发因此仍能摊开。
	streamTextDelayBudget = 200 * time.Millisecond
)

// streamPacer 把连续到达的正文增量按字符数摊到同一节奏上，使界面每次拿到的
// 文字不再一次跳出一段。它只决定下一次写出的最早时刻，不改事件的正文、顺序与
// 数量，也不等待思考内容、工具参数与结束事件。
type streamPacer struct {
	stats        *streamStats
	rate         float64
	budget       time.Duration
	now          func() time.Time
	sleepContext func(context.Context, time.Duration) bool

	// next 是下一个正文增量最早可以写出的时刻；每次写出后按这个增量包含的字数
	// 往后推。
	next time.Time
	// spent 是这一轮连续追赶里已经为摊开正文等待的总时长；来源的间隔让节奏追上
	// 之后清零，下一次突发重新获得摊开额度。
	spent time.Duration
	// exhausted 表示这一轮连续追赶的等待额度已经用完，在节奏追上之前不再等待。
	exhausted bool
}

func newStreamPacer(now func() time.Time, sleep func(time.Duration)) *streamPacer {
	if now == nil {
		now = time.Now
	}
	sleepContext := sleepWithContext
	if sleep != nil {
		sleepContext = func(ctx context.Context, d time.Duration) bool {
			if ctx.Err() != nil {
				return false
			}
			sleep(d)
			return ctx.Err() == nil
		}
	}
	return &streamPacer{
		stats:        &streamStats{},
		rate:         streamTextRate,
		budget:       streamTextDelayBudget,
		now:          now,
		sleepContext: sleepContext,
	}
}

func sleepWithContext(ctx context.Context, d time.Duration) bool {
	if d <= 0 {
		return ctx.Err() == nil
	}
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case <-timer.C:
		return true
	case <-ctx.Done():
		return false
	}
}

// wait 在一个包含 runes 个字的正文增量写出之前调用；到了节奏允许的时刻才返回。
// 连续追赶期间的等待总时长超过 budget 时只等到上限，之后不再等待；来源自身
// 间隔让节奏追上后额度恢复，下一次突发重新开始摊开。
func (s *streamPacer) wait(runes int) {
	s.waitContext(context.Background(), runes)
}

// waitContext 在等待节奏时响应取消与期限；等待期间上下文结束时立即返回 false，
// 调用方不再写出尚未发送的事件。
func (s *streamPacer) waitContext(ctx context.Context, runes int) bool {
	if ctx.Err() != nil {
		return false
	}
	if runes <= 0 {
		return true
	}
	now := s.now()
	if !s.next.IsZero() && now.Before(s.next) {
		if !s.exhausted {
			wait := s.next.Sub(now)
			if left := s.budget - s.spent; wait > left {
				wait = left
			}
			if wait > 0 {
				ok := s.sleepContext(ctx, wait)
				after := s.now()
				s.stats.waits.add(after.Sub(now))
				if !ok {
					s.stats.canceled++
					return false
				}
				s.spent += wait
				now = after
			}
			if s.spent >= s.budget {
				s.exhausted = true
			}
		}
	} else {
		if s.spent > 0 {
			s.stats.recoveries++
		}
		s.spent = 0
		s.exhausted = false
	}
	s.next = now.Add(time.Duration(float64(time.Second) * float64(runes) / s.rate))
	return true
}

// streamTextDeltaRunes 返回一条流事件里的正文字符数，不是正文增量时返回零。
// 只认 response.output_text.delta，思考增量与工具参数增量不参与下发节奏。
func streamTextDeltaRunes(data []byte) int {
	if len(data) == 0 {
		return 0
	}
	var event struct {
		Type  string `json:"type"`
		Delta string `json:"delta"`
	}
	if json.Unmarshal(data, &event) != nil || event.Type != "response.output_text.delta" {
		return 0
	}
	return utf8.RuneCountInString(event.Delta)
}
