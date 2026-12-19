package llmproxy

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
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

// SSE 同一事件的多行 data 按换行拼接，只解析拼接结果，转发仍使用原始行。
func streamEventData(lines [][]byte) []byte {
	var data []byte
	var joined bytes.Buffer
	for _, line := range lines {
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
