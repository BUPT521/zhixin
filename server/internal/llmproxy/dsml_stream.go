package llmproxy

import (
	"bytes"
	"encoding/json"
	"slices"
	"strings"
	"unicode/utf8"
)

func dsmlIndex(value any) int {
	n, _ := value.(json.Number)
	index, _ := n.Int64()
	if index < 0 || index > 1<<30 {
		return 0
	}
	return int(index)
}

func dsmlEvent(obj dsmlObject) []byte {
	kind, _ := obj["type"].(string)
	data, _ := marshalDSMLJSON(obj)
	if strings.ContainsAny(kind, "\r\n") {
		return []byte("data: " + string(data) + "\n\n")
	}
	return []byte("event: " + kind + "\ndata: " + string(data) + "\n\n")
}

// 上游用量、估算和健康判定仍取原始事件。仅写回客户端的序号与正文随新增事件调整。
func (a *dsmlAdapter) event(block, data []byte, progress *streamProgress) ([][]byte, int, error) {
	if a == nil || len(data) == 0 {
		return [][]byte{block}, streamTextDeltaRunes(data), nil
	}
	if a.finished {
		// 首个终止事件之后的文本不再交付；[DONE] 仍按原样保留为结束标记。
		if bytes.Equal(data, []byte("[DONE]")) {
			return [][]byte{block}, 0, nil
		}
		return nil, 0, nil
	}
	// 常见的正文增量无需解码其余字段，也不重新编码 SSE。
	if !a.renumber && len(a.parts) == 0 && bytes.Contains(data, []byte("response.output_text.delta")) {
		var text struct {
			Type  string
			Delta string
			Index int `json:"output_index"`
		}
		if json.Unmarshal(data, &text) == nil && text.Type == "response.output_text.delta" &&
			text.Index >= 0 && text.Index <= 1<<30 && !strings.ContainsAny(text.Delta, "<｜") {
			a.nextOutput = max(a.nextOutput, text.Index+1)
			return [][]byte{block}, utf8.RuneCountInString(text.Delta), nil
		}
	}
	var runes int
	done := bytes.Equal(data, []byte("[DONE]"))
	obj, _ := decodeDSMLJSON(string(data)).(dsmlObject)
	kind, _ := obj["type"].(string)
	failed := kind == "response.failed" || kind == "error" || kind == "response.error" || obj["error"] != nil
	if !done && kind == "" && !failed {
		return [][]byte{block}, runes, nil
	}
	key := [2]int{dsmlIndex(obj["output_index"]), dsmlIndex(obj["content_index"])}
	if obj["output_index"] != nil || kind == "response.output_text.delta" {
		a.nextOutput = max(a.nextOutput, key[0]+1)
	}
	var lines [][]byte
	changed := false
	seq := progress.next - 1
	if done {
		// [DONE] 不占 Responses 事件序号。
		seq = progress.next
	}
	tooLarge := false
	emit := func(event dsmlObject) {
		if tooLarge {
			return
		}
		event["sequence_number"] = seq
		seq++
		line := dsmlEvent(event)
		if len(line) > maxStreamEventBytes+2 {
			tooLarge = true
			return
		}
		lines = append(lines, line)
	}
	flush := func(k [2]int) {
		s := a.parts[k]
		if s == nil {
			return
		}
		delete(a.parts, k)
		if tail := s.feed(a, "", true); tail != "" {
			emit(dsmlObject{"type": "response.output_text.delta", "output_index": k[0], "content_index": k[1], "item_id": s.itemID, "delta": tail})
			runes += utf8.RuneCountInString(tail)
		}
	}
	terminal := done || kind == "response.completed" || failed || kind == "response.incomplete"
	if terminal || kind == "response.output_item.done" {
		var keys [][2]int
		for k := range a.parts {
			if terminal || k[0] == key[0] {
				keys = append(keys, k)
			}
		}
		slices.SortFunc(keys, func(x, y [2]int) int {
			if x[0] != y[0] {
				return x[0] - y[0]
			}
			return x[1] - y[1]
		})
		for _, k := range keys {
			flush(k)
		}
	}
	switch kind {
	case "response.output_text.delta":
		delta, ok := obj["delta"].(string)
		if !ok {
			break
		}
		runes = utf8.RuneCountInString(delta)
		s := a.parts[key]
		if s == nil {
			if !strings.ContainsAny(delta, "<｜") {
				break
			}
			if len(a.parts) >= 16 {
				return nil, 0, errStreamEventTooLarge
			}
			s = &dsmlText{}
			s.itemID, _ = obj["item_id"].(string)
			a.parts[key] = s
		}
		clean := s.feed(a, delta, false)
		if s.pending == "" && s.wrapper == "" && s.name == "" && !s.overflow {
			delete(a.parts, key)
		}
		if clean != delta {
			obj["delta"] = clean
			changed = true
			delete(obj, "logprobs")
			runes = utf8.RuneCountInString(clean)
		}
	case "response.output_text.done":
		flush(key)
		if text, ok := obj["text"].(string); ok && strings.Contains(text, dsmlMarker) {
			obj["text"] = new(dsmlText).feed(a, text, true)
			delete(obj, "logprobs")
			changed = true
		}
	case "response.content_part.added", "response.content_part.done":
		if kind == "response.content_part.done" {
			flush(key)
		}
		part, _ := obj["part"].(dsmlObject)
		changed = a.cleanPart(part)
	case "response.output_item.added", "response.output_item.done":
		item, _ := obj["item"].(dsmlObject)
		changed = a.cleanItem(item)
	case "response.function_call_arguments.delta", "response.function_call_arguments.done":
		a.native = true
	}
	if terminal {
		a.finished = true
		response, _ := obj["response"].(dsmlObject)
		completed := !failed && (done || kind == "response.completed")
		changed = a.cleanResponse(response, completed)
		if completed && !a.native {
			for i, call := range a.calls {
				index := a.nextOutput + i
				added := dsmlObject{"type": "function_call", "id": call["id"], "call_id": call["call_id"], "name": call["name"], "arguments": "", "status": "in_progress"}
				emit(dsmlObject{"type": "response.output_item.added", "output_index": index, "item": added})
				emit(dsmlObject{"type": "response.function_call_arguments.delta", "output_index": index, "item_id": call["id"], "delta": call["arguments"]})
				emit(dsmlObject{"type": "response.function_call_arguments.done", "output_index": index, "item_id": call["id"], "name": call["name"], "arguments": call["arguments"]})
				emit(dsmlObject{"type": "response.output_item.done", "output_index": index, "item": call})
			}
		}
	}
	if !done && (len(lines) > 0 || a.renumber) {
		obj["sequence_number"] = seq
		changed = true
		a.renumber = true
	}
	progress.next += int64(len(lines))
	if changed {
		block = dsmlEvent(obj)
	}
	if len(block) > maxStreamEventBytes+2 {
		return nil, 0, errStreamEventTooLarge
	}
	if tooLarge {
		return nil, 0, errStreamEventTooLarge
	}
	return append(lines, block), runes, nil
}
