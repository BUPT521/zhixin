package llmproxy

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"io"
	"sync"
	"time"
)

const maxStreamQueueBytes = 256 << 10

type streamQueuedEvent struct {
	progress       streamProgress
	lines          [][]byte
	bytes          int
	textRunes      int
	completion     responseCompletion
	outputEstimate int64
}

// streamEventQueue 用有界字节队列分开读取上游与写回客户端：读取侧只在队列
// 装满时用背压暂停读取，单条大事件在队列为空时允许直接入队以免卡死。
type streamEventQueue struct {
	mu       sync.Mutex
	items    []streamQueuedEvent
	bytes    int
	maxBytes int
	closed   bool
	err      error
	wakeR    chan struct{}
	wakeW    chan struct{}
}

func newStreamEventQueue(maxBytes int) *streamEventQueue {
	return &streamEventQueue{
		maxBytes: maxBytes,
		wakeR:    make(chan struct{}, 1),
		wakeW:    make(chan struct{}, 1),
	}
}

func signalQueue(ch chan struct{}) {
	select {
	case ch <- struct{}{}:
	default:
	}
}

func (q *streamEventQueue) push(ctx context.Context, ev streamQueuedEvent) bool {
	for {
		q.mu.Lock()
		if q.closed || ctx.Err() != nil {
			q.mu.Unlock()
			return false
		}
		if len(q.items) == 0 || q.bytes+ev.bytes <= q.maxBytes {
			q.items = append(q.items, ev)
			q.bytes += ev.bytes
			q.mu.Unlock()
			signalQueue(q.wakeW)
			return true
		}
		q.mu.Unlock()
		select {
		case <-ctx.Done():
			return false
		case <-q.wakeR:
		}
	}
}

func (q *streamEventQueue) pop() (ev streamQueuedEvent, ok, done bool, err error) {
	q.mu.Lock()
	defer q.mu.Unlock()
	if len(q.items) > 0 {
		ev = q.items[0]
		q.items[0] = streamQueuedEvent{}
		q.items = q.items[1:]
		if len(q.items) == 0 {
			q.items = nil
		}
		q.bytes -= ev.bytes
		signalQueue(q.wakeR)
		return ev, true, false, nil
	}
	if q.closed {
		return streamQueuedEvent{}, false, true, q.err
	}
	return streamQueuedEvent{}, false, false, nil
}

func (q *streamEventQueue) finish(err error) {
	q.mu.Lock()
	q.closed = true
	q.err = err
	q.mu.Unlock()
	signalQueue(q.wakeW)
}

func (q *streamEventQueue) abort() {
	q.mu.Lock()
	q.closed = true
	q.mu.Unlock()
	signalQueue(q.wakeR)
}

// pump 由唯一的上游读取协程调用。适配器和序号按来源尝试隔离，
// 每个事件附带自己的进度，写回端不必读取共享的可变状态。
func (q *streamEventQueue) pump(ctx context.Context, body io.Reader, stats *streamStats, adapter *dsmlAdapter) (reported Usage, err error) {
	rd := bufio.NewReaderSize(body, 64*1024)
	// 一次只暂存一个事件：先读完这个事件的各行，确认完整后再放入队列，
	// 写出协程因此不会把一个事件拆成半截写给客户端。
	var progress streamProgress
	for {
		block, err := readStreamEvent(rd)
		if len(block) > 0 {
			data := streamEventData(block)
			// 首字前已统计的事件只重放，预读到的后续字节仍按新事件处理。
			if stats.replay > 0 {
				stats.replay -= len(block)
			} else if len(data) > 0 {
				stats.event(time.Now())
			}
			if err != nil {
				if !json.Valid(data) && !bytes.Equal(data, []byte("[DONE]")) {
					return reported, err
				}
				if block[len(block)-1] != '\n' {
					if len(block) == maxStreamEventBytes {
						return reported, errStreamEventTooLarge
					}
					block = append(block, '\n')
				}
				block = append(block, '\n')
			}
			completion, usage := parseStreamData(data, &progress)
			lines, runes, adaptErr := adapter.event(block, data, &progress)
			if adaptErr != nil {
				return reported, adaptErr
			}
			ev := streamQueuedEvent{
				progress:       progress,
				lines:          lines,
				textRunes:      runes,
				completion:     completion,
				outputEstimate: streamOutputTokens(data),
			}
			for _, line := range lines {
				ev.bytes += len(line)
			}
			stats.runes += ev.textRunes
			// 采购记录按已收到的凭证核对，客户端断开时仍可能有事件未出队。
			if len(lines) > 0 && usage.Total() > 0 {
				reported = usage
			}
			if len(lines) > 0 && !q.push(ctx, ev) {
				return reported, ctx.Err()
			}
		}
		if err != nil {
			return reported, err
		}
	}
}

// start 之后，写回端在所有出口调用一次返回的函数。取消时分别唤醒等待
// 队列空间的 push 和等待上游字节的 Read，读端退出后才核对来源用量和统计。
func (q *streamEventQueue) start(ctx context.Context, body io.Reader, closer io.Closer, stats *streamStats, adapter *dsmlAdapter) func() Usage {
	done := make(chan Usage, 1)
	go func() {
		usage, err := q.pump(ctx, body, stats, adapter)
		stats.readEnd = time.Now()
		q.finish(err)
		done <- usage
	}()
	return func() Usage {
		select {
		case usage := <-done:
			return usage
		default:
			q.abort()
			if closer != nil {
				_ = closer.Close()
			}
			return <-done
		}
	}
}
