package llmproxy

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"unicode/utf8"
)

type drainKey struct{}

var errStreamShutdown = errors.New("stream drain deadline reached")

// WithStreamDrain 只给流式模型请求传递停机信号，保留 HTTP 请求本身的写回与结算能力。
func WithStreamDrain(ctx, drain context.Context) context.Context {
	return context.WithValue(ctx, drainKey{}, drain)
}

func streamContext(parent context.Context) (context.Context, func()) {
	drain, ok := parent.Value(drainKey{}).(context.Context)
	if !ok {
		return parent, func() {}
	}
	ctx, cancel := context.WithCancelCause(parent)
	interrupt := func() { cancel(errStreamShutdown) }
	stop := context.AfterFunc(drain, interrupt)
	if drain.Err() != nil {
		interrupt()
	}
	return ctx, func() { stop(); cancel(nil) }
}

// 读取可能领先写回多个事件，补发时只能沿用已经交付的响应标识与序号。
type streamProgress struct {
	id   string
	next int64
}

func (p streamProgress) failure(code, message string) [][]byte {
	response := map[string]any{
		"object": "response", "status": "failed",
		"error": map[string]string{"code": code, "message": message},
	}
	if p.id != "" {
		response["id"] = p.id
	}
	data, _ := json.Marshal(map[string]any{
		"type": "response.failed", "sequence_number": p.next, "response": response,
	})
	return [][]byte{[]byte("event: response.failed\ndata: "), data, []byte("\n\n")}
}

// 单条事件包含各字段行及其换行符，不计末尾空行。分段读取以限制无换行的长行，
// 整条事件共用一块缓冲，避免大量短行各自占用切片和分配空间。
const maxStreamEventBytes = 1 << 20

var errStreamEventTooLarge = errors.New("单条流式事件超过上限")
var errStreamEncoding = errors.New("流式事件不是有效的 UTF-8")

func readStreamEvent(rd *bufio.Reader) ([]byte, error) {
	var block []byte
	lineStart := 0
	for {
		part, err := rd.ReadSlice('\n')
		blank := lineStart == len(block) && (bytes.Equal(part, []byte("\n")) || bytes.Equal(part, []byte("\r\n")))
		if !blank && len(block)+len(part) > maxStreamEventBytes {
			return nil, errStreamEventTooLarge
		}
		block = append(block, part...)
		if err == bufio.ErrBufferFull {
			continue
		}
		if !utf8.Valid(block[lineStart:]) {
			return nil, errStreamEncoding
		}
		if blank || err != nil {
			return block, err
		}
		lineStart = len(block)
	}
}

// SSE 同一事件的多行 data 按换行拼接，转发仍使用原始字节。
func streamEventData(block []byte) []byte {
	var data []byte
	var joined bytes.Buffer
	for line := range bytes.Lines(block) {
		if value, ok := bytes.CutPrefix(line, []byte("data:")); ok {
			value = bytes.TrimRight(value, "\r\n")
			if data == nil {
				data = value
			} else {
				if joined.Len() == 0 {
					joined.Write(data)
				}
				joined.WriteByte('\n')
				joined.Write(value)
			}
		}
	}
	if joined.Len() > 0 {
		data = joined.Bytes()
	}
	return bytes.TrimSpace(data)
}
