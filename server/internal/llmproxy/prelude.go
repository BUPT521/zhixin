package llmproxy

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"time"
)

// maxPreludeBytes 是首个有效输出之前最多暂存的字节数。思考型模型在正文之前会
// 持续输出 reasoning 增量，超过 1 MiB 时只丢弃思考增量并继续等待首字，非思考
// 开场事件仍然受这个上限约束。
const maxPreludeBytes = 1 << 20

// defaultPreludeScanBytes 是思考增量不占暂存上限时允许扫描的总字节上限，
// 防止无限重复思考流长期占住连接；配置了更大的 MaxResponseBytes 时以它为准。
const defaultPreludeScanBytes = 32 << 20

var (
	errPreludeTooLarge          = errors.New("首个有效输出前的流事件超过上限")
	errReasoningPreludeTooLarge = errors.New("首个有效输出前的思考流超过上限")
)

// prelude 是流式响应在首个有效输出之前读到的事件与读到的结果。
type prelude struct {
	// buf 是已经读到的原始字节，确认可以交付之后原样转发。
	buf []byte
	// ready 表示已经读到可以交付的正文、拒答、完整工具调用或截断事件。
	ready bool
	// failure 是交付之前收到的终止事件，供调用方判断失败类型和结算用量。
	failure []byte
	// err 是读到的错误；上游在首段有效输出之前结束也算错误。
	err error
	// timeout 表示等待首字的时间用完，调用方据此区分来源太慢与本轮预算用完。
	timeout bool
}

type byteRange struct {
	start, end int
}

// compactRanges 从 buf 中剔除指定区间的思考或注释事件，只保留开场等非思考事件。
func compactRanges(buf []byte, drop []byteRange) []byte {
	if len(drop) == 0 {
		return buf
	}
	out := buf[:0]
	cursor := 0
	for _, r := range drop {
		if r.start > cursor {
			out = append(out, buf[cursor:r.start]...)
		}
		cursor = r.end
	}
	if cursor < len(buf) {
		out = append(out, buf[cursor:]...)
	}
	return out
}

// readPrelude 读到第一个可交付事件为止，把经过的非思考开场事件原样存下来。
// 思考增量在 limit 以内同样原样保留；超过 limit 时不再失败或绑定路由，而是
// 清除已暂存的思考增量并把它当作存活事件继续等待，直至首字到达或超过 scanLimit。
func readPrelude(body io.Reader, limit int, scanLimit int64) prelude {
	if scanLimit < int64(limit) {
		scanLimit = int64(limit)
	}
	buf := make([]byte, 0, min(limit, 64<<10))
	pending := make([]byte, 0, 16<<10)
	chunk := make([]byte, 16<<10)
	var evictable []byteRange
	var droppedReasoning bool
	var totalRead int64
	var scanPos int
	var eventHasData, eventHasNonReasoningData bool

	compact := func() {
		if len(evictable) > 0 {
			buf = compactRanges(buf, evictable)
			evictable = nil
		}
		droppedReasoning = true
	}

	for {
		if totalRead >= scanLimit {
			if droppedReasoning || len(evictable) > 0 {
				return prelude{err: errReasoningPreludeTooLarge}
			}
			return prelude{err: errPreludeTooLarge}
		}
		n, err := body.Read(chunk[:min(int64(len(chunk)), scanLimit-totalRead)])
		if n > 0 {
			totalRead += int64(n)
			pending = append(pending, chunk[:n]...)
			for {
				idx := bytes.IndexByte(pending[scanPos:], '\n')
				if idx < 0 {
					if len(pending) > limit {
						return prelude{err: errPreludeTooLarge}
					}
					break
				}
				line := pending[scanPos : scanPos+idx]
				scanPos += idx + 1
				trimmed := bytes.TrimRight(line, "\r")
				if data, ok := bytes.CutPrefix(trimmed, []byte("data:")); ok {
					data = bytes.TrimSpace(data)
					ready, failed := firstOutputStreamEvent(data)
					if ready {
						if len(buf)+len(pending) > limit && len(evictable) > 0 {
							compact()
						}
						buf = append(buf, pending...)
						return prelude{buf: buf, ready: true}
					}
					if failed {
						return prelude{failure: data}
					}
					if len(data) > 0 {
						eventHasData = true
						if !isReasoningPreludeEvent(data) {
							eventHasNonReasoningData = true
						}
					}
				}
				if len(trimmed) == 0 {
					block := pending[:scanPos]
					isEvictable := !eventHasData || !eventHasNonReasoningData
					eventHasData = false
					eventHasNonReasoningData = false
					if isEvictable {
						if !droppedReasoning && len(buf)+len(block) <= limit {
							start := len(buf)
							buf = append(buf, block...)
							evictable = append(evictable, byteRange{start, len(buf)})
						} else if !droppedReasoning {
							compact()
						}
					} else {
						if len(buf)+len(block) > limit && len(evictable) > 0 {
							compact()
						}
						if len(buf)+len(block) > limit {
							return prelude{err: errPreludeTooLarge}
						}
						buf = append(buf, block...)
					}
					copy(pending, pending[scanPos:])
					pending = pending[:len(pending)-scanPos]
					scanPos = 0
				}
			}
		}
		if err != nil {
			if errors.Is(err, io.EOF) {
				buf = append(buf, pending...)
				return prelude{buf: buf, err: io.ErrUnexpectedEOF}
			}
			return prelude{err: err}
		}
	}
}

// isReasoningPreludeEvent 识别正文之前的思考增量与思考条目事件；它们只证明
// 来源仍在推进思考，超过暂存上限时不必为了转发历史而中断首字等待。
func isReasoningPreludeEvent(data []byte) bool {
	if len(data) == 0 {
		return false
	}
	var event struct {
		Type string `json:"type"`
		Item struct {
			Type string `json:"type"`
		} `json:"item"`
		Part struct {
			Type string `json:"type"`
		} `json:"part"`
	}
	if json.Unmarshal(data, &event) != nil {
		return false
	}
	if strings.HasPrefix(event.Type, "response.reasoning") {
		return true
	}
	switch event.Type {
	case "response.output_item.added", "response.output_item.done":
		return event.Item.Type == "reasoning"
	case "response.content_part.added", "response.content_part.done":
		return event.Part.Type == "reasoning" || event.Part.Type == "reasoning_text"
	}
	return false
}

// gateFirstOutput 读到首个有效输出为止，返回暂存的字节与原因。wait 是这一次尝试
// 剩余的首字时间，到点后关闭上游响应体，阻塞中的读取随即返回。这一阶段还没有向
// 客户端写出任何字节，失败时可以换下一条候选。
func (p *Proxy) gateFirstOutput(body io.ReadCloser, wait time.Duration) prelude {
	scanLimit := p.scanLimit
	if scanLimit <= 0 {
		scanLimit = max(p.cfg.MaxResponseBytes, int64(defaultPreludeScanBytes))
	}
	done := make(chan prelude, 1)
	go func() { done <- readPrelude(body, maxPreludeBytes, scanLimit) }()
	if wait <= 0 {
		_ = body.Close()
		got := <-done
		got.timeout = true
		return got
	}
	timer := time.NewTimer(wait)
	defer timer.Stop()
	select {
	case got := <-done:
		return got
	case <-timer.C:
		_ = body.Close()
		got := <-done
		got.timeout = !got.ready && got.failure == nil
		return got
	}
}

// firstOutputStreamEvent 区分可交付事件与交付前的失败。工具参数增量先暂存，
// 收到完整函数条目之后才交付，避免把尚不能执行的参数绑定到当前来源。
func firstOutputStreamEvent(data []byte) (ready, failed bool) {
	if len(data) == 0 {
		return false, false
	}
	if bytes.Equal(data, []byte("[DONE]")) {
		return false, true
	}
	var event struct {
		Type  string          `json:"type"`
		Delta string          `json:"delta"`
		Error json.RawMessage `json:"error"`
		Item  struct {
			Type      string `json:"type"`
			Name      string `json:"name"`
			Arguments string `json:"arguments"`
			Content   []struct {
				Type string `json:"type"`
				Text string `json:"text"`
			} `json:"content"`
		} `json:"item"`
	}
	if err := json.Unmarshal(data, &event); err != nil || (len(event.Error) > 0 && !bytes.Equal(event.Error, []byte("null"))) {
		return false, true
	}
	switch event.Type {
	case "response.output_text.delta", "response.refusal.delta":
		return event.Delta != "", false
	case "response.output_item.done":
		switch event.Item.Type {
		case "function_call":
			return event.Item.Name != "" && json.Valid([]byte(event.Item.Arguments)), false
		case "message":
			for _, part := range event.Item.Content {
				if part.Type == "output_text" && part.Text != "" {
					return true, false
				}
			}
		}
	case "response.incomplete":
		end, _ := streamData(data)
		return end == responseOutputLimit, end != responseOutputLimit
	case "response.completed", "response.failed",
		"error", "response.error":
		return false, true
	}
	return false, false
}

func preludeFailure(data []byte, retryAfter string) (attemptResult, int, healthOutcome) {
	end, used := streamData(data)
	result := attemptResult{usage: used}
	type upstreamError struct {
		Code string `json:"code"`
	}
	var event struct {
		upstreamError
		Error    upstreamError `json:"error"`
		Response struct {
			Error upstreamError `json:"error"`
		} `json:"response"`
	}
	_ = json.Unmarshal(data, &event)
	for _, code := range []string{event.Response.Error.Code, event.Error.Code, event.Code} {
		switch code {
		case "invalid_api_key":
			return result, http.StatusUnauthorized, httpFailure(http.StatusUnauthorized, "")
		case "rate_limit_exceeded":
			return result, http.StatusTooManyRequests, httpFailure(http.StatusTooManyRequests, retryAfter)
		}
	}
	outcome := end.outcome()
	if end == responseCompleted {
		outcome = healthOutcome{reason: "流式响应没有正文或完整工具调用", scope: routeFailure}
	}
	outcome.sourceReached = true
	return result, 0, outcome
}

// prefixed 先返回首个有效输出之前暂存的字节，再接着读上游响应体；关闭时一并
// 关闭上游，连接与取消照常归还。
type prefixed struct {
	head *bytes.Reader
	body io.ReadCloser
}

func (p *prefixed) Read(b []byte) (int, error) {
	if p.head != nil && p.head.Len() > 0 {
		return p.head.Read(b)
	}
	if p.body == nil {
		return 0, io.EOF
	}
	return p.body.Read(b)
}

func (p *prefixed) Close() error {
	if p.body == nil {
		return nil
	}
	err := p.body.Close()
	p.body = nil
	return err
}
