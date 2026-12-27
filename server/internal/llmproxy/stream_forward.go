package llmproxy

import (
	"context"
	"errors"
	"io"
	"net/http"
	"time"
)

// streamLimit 把一次流式转发限制在 left 字节以内。读满之后它只再从来源读一个
// 字节：读到了说明来源还有内容，以 errResponseTooLarge 结束，调用方据此分清代理
// 自己的上限与来源提前结束；要不到时按正常的 EOF 结束。io.LimitReader 截断之后
// 只回一个普通 EOF，转发代码看不出区别，来源因此会被误记成提前结束、进冷却。
type streamLimit struct {
	body io.Reader
	left int64
}

func (l *streamLimit) Read(p []byte) (int, error) {
	if l.left <= 0 {
		var probe [1]byte
		n, err := l.body.Read(probe[:])
		if n > 0 {
			return 0, errResponseTooLarge
		}
		return 0, err
	}
	if int64(len(p)) > l.left {
		p = p[:l.left]
	}
	n, err := l.body.Read(p)
	l.left -= int64(n)
	return n, err
}

// 每个事件、心跳与收尾刷新都必须受同一个写期限约束。
func (p *Proxy) streamWriter(w http.ResponseWriter, now func() time.Time, deadline time.Time) func([][]byte) error {
	rc := http.NewResponseController(w)
	return func(lines [][]byte) error {
		if timeout := p.streamWriteTimeout(now, deadline); timeout > 0 {
			if err := rc.SetWriteDeadline(now().Add(timeout)); err != nil && !errors.Is(err, http.ErrNotSupported) {
				return err
			}
			defer func() {
				_ = rc.SetWriteDeadline(time.Time{})
			}()
		}
		for _, line := range lines {
			n, err := w.Write(line)
			if err != nil {
				return err
			}
			if n != len(line) {
				return io.ErrShortWrite
			}
		}
		if err := rc.Flush(); err != nil && !errors.Is(err, http.ErrNotSupported) {
			return err
		}
		return nil
	}
}

func (p *Proxy) streamWriteTimeout(now func() time.Time, deadline time.Time) time.Duration {
	d := p.cfg.StreamWriteTimeout
	if d <= 0 {
		return 0
	}
	if !deadline.IsZero() {
		left := deadline.Sub(now())
		if left <= 0 {
			return time.Millisecond
		}
		if left < d {
			return left
		}
	}
	return d
}

// copyStream forwards SSE event by event, flushing at each blank line, and picks
// the last usage object it sees. Text deltas are paced (ADR-0116) so a source
// that returns several increments at once still reaches the client at a steady
// rate; the event content and order stay unchanged. Failed or incomplete
// terminal events take precedence over a trailing [DONE] marker. The returned
// error is the one that ended the read, so the caller can tell a source that
// stopped early from the proxy's own byte limit; a client write failure is
// reported separately and comes with a nil error.
func (p *Proxy) copyStream(w http.ResponseWriter, body io.Reader) (result attemptResult, end responseCompletion, streamErr error, clientWriteFailed bool) {
	closer, _ := body.(io.Closer)
	return p.copyStreamContext(context.Background(), w, body, closer, time.Time{})
}

func (p *Proxy) copyStreamContext(ctx context.Context, w http.ResponseWriter, body io.Reader, closer io.Closer, deadline time.Time) (result attemptResult, end responseCompletion, streamErr error, clientWriteFailed bool) {
	return p.forwardStream(ctx, w, body, closer, deadline, &streamStats{}, nil, true)
}

// paced 为真时正文增量按 stream_pacer 摊开（应用门，ADR-0116）；开放门传 false，
// 原速转发（ADR-0156 决定 3）。
func (p *Proxy) forwardStream(ctx context.Context, w http.ResponseWriter, body io.Reader, closer io.Closer, deadline time.Time, stats *streamStats, adapter *dsmlAdapter, paced bool) (result attemptResult, end responseCompletion, streamErr error, clientWriteFailed bool) {
	result.delivered = newDelivery(ctx)
	now := p.now
	if now == nil {
		now = time.Now
	}
	writeLines := p.streamWriter(w, now, deadline)
	pacer := newStreamPacer(now, nil)
	pacer.stats = stats
	q := newStreamEventQueue(maxStreamQueueBytes)
	finishReading := q.start(ctx, body, closer, stats, adapter)
	var delivered streamProgress
	var deliveredBytes int64
	var deliveredOutput bool
	defer func() {
		// 读端可能已经收到正文，写端却只交付了开场事件或部分工具参数。
		// 没有实际用量时，只有首个有效输出写回成功后才按估算结算。
		result.usage = finishReading()
		result.unbilled = !deliveredOutput && result.usage.Total() <= 0
		if end != responseInterrupted {
			result.terminalDelivered = deliveredOutput
			result.success = deliveredOutput && end == responseCompleted
			return
		}
		if clientWriteFailed || errors.Is(streamErr, errResponseTooLarge) {
			return
		}
		switch {
		case errors.Is(context.Cause(ctx), errStreamShutdown):
			_ = writeLines(delivered.failure("server_shutdown", "Server shutting down before response completed"))
		case ctx.Err() == nil && streamErr != nil:
			_ = writeLines(delivered.failure("upstream_disconnected", "Upstream disconnected before response completed"))
		}
	}()
	heartbeatInterval := p.cfg.StreamHeartbeatInterval
	var hbTimer *time.Timer
	var hbCh <-chan time.Time
	if heartbeatInterval > 0 {
		hbTimer = time.NewTimer(heartbeatInterval)
		defer hbTimer.Stop()
		hbCh = hbTimer.C
	}
	resetHeartbeat := func() {
		if hbTimer != nil {
			hbTimer.Reset(heartbeatInterval)
		}
	}
	heartbeatLine := [][]byte{[]byte(": keepalive\n\n")}
	for {
		if ctx.Err() != nil {
			return result, end, context.Cause(ctx), false
		}
		ev, ok, done, readErr := q.pop()
		if ok {
			if p.cfg.MaxResponseBytes > 0 && deliveredBytes+int64(ev.bytes) > p.cfg.MaxResponseBytes {
				return result, end, errResponseTooLarge, false
			}
			if paced && ev.textRunes > 0 {
				pacer.waitContext(ctx, ev.textRunes)
			}
			if ctx.Err() != nil {
				return result, end, context.Cause(ctx), false
			}
			if err := writeLines(ev.lines); err != nil {
				return result, end, nil, true
			}
			resetHeartbeat()
			delivered = ev.progress
			deliveredBytes += int64(ev.bytes)
			if !deliveredOutput {
				for _, block := range ev.lines {
					if ready, _ := firstOutputStreamEvent(streamEventData(block)); ready {
						deliveredOutput = true
						break
					}
				}
			}
			end = max(end, ev.completion)
			result.outputEstimate += ev.outputEstimate
			for _, line := range ev.lines {
				result.delivered.forwarded(line)
			}
			continue
		}
		if done {
			// 收尾刷新也可能阻塞，沿用每次事件写入的超时与剩余预算。
			if err := writeLines(nil); err != nil {
				return result, end, nil, true
			}
			return result, end, readErr, false
		}
		select {
		case <-ctx.Done():
		case <-q.wakeW:
		case <-hbCh:
			if ctx.Err() != nil {
				continue
			}
			if err := writeLines(heartbeatLine); err != nil {
				return result, end, nil, true
			}
			resetHeartbeat()
		}
	}
}
