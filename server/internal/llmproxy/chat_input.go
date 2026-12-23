package llmproxy

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"io"
	"slices"
	"strings"
)

// The same canonical objects are used for capability checks, estimates and forwarding.
// IDs referring to upstream files and previous responses are never accepted.
func normalizeChatInput(fields map[string]json.RawMessage) bool {
	input, ok := normalizeInputList(fields["input"], func(item map[string]json.RawMessage) bool {
		kind := decodeString(item["type"])
		if kind == "" && item["type"] != nil {
			return false
		}
		switch kind {
		case "", "message":
			if !inputKeys(item, "role", "content") || !slices.Contains([]string{"developer", "system", "user", "assistant"}, decodeString(item["role"])) {
				return false
			}
			return normalizeContent(item, "content")
		case "function_call":
			return inputKeys(item, "name", "arguments", "call_id") && decodeString(item["call_id"]) != "" && decodeString(item["name"]) != "" && inputString(item["arguments"])
		case "function_call_output":
			return inputKeys(item, "output", "call_id") && decodeString(item["call_id"]) != "" && normalizeContent(item, "output")
		}
		return false
	})
	if ok {
		fields["input"] = input
	}
	return ok
}

func inputString(raw json.RawMessage) bool {
	return len(raw) > 0 && raw[0] == '"'
}

func inputKeys(item map[string]json.RawMessage, allowed ...string) bool {
	for key := range item {
		if key != "type" && !slices.Contains(allowed, key) {
			return false
		}
	}
	return true
}

func normalizeInputList(raw json.RawMessage, valid func(map[string]json.RawMessage) bool) (json.RawMessage, bool) {
	if !isJSONArray(raw) {
		return nil, false
	}
	d := json.NewDecoder(bytes.NewReader(raw))
	if _, err := d.Token(); err != nil {
		return nil, false
	}
	var buf bytes.Buffer
	buf.WriteByte('[')
	for i := 0; d.More(); i++ {
		var item map[string]json.RawMessage
		if i >= 4096 || d.Decode(&item) != nil || !valid(item) {
			return nil, false
		}
		if i > 0 {
			buf.WriteByte(',')
		}
		value, err := json.Marshal(item)
		if err != nil {
			return nil, false
		}
		buf.Write(value)
	}
	if _, err := d.Token(); err != nil {
		return nil, false
	}
	buf.WriteByte(']')
	return buf.Bytes(), true
}

func normalizeContent(item map[string]json.RawMessage, field string) bool {
	if inputString(item[field]) {
		return true
	}
	parts, ok := normalizeInputList(item[field], func(part map[string]json.RawMessage) bool {
		switch decodeString(part["type"]) {
		case "input_text", "output_text":
			return inputKeys(part, "text") && inputString(part["text"])
		case "input_image":
			if !inputKeys(part, "image_url", "detail") {
				return false
			}
			if detail, exists := part["detail"]; exists && !slices.Contains([]string{"low", "high", "auto", "original"}, decodeString(detail)) {
				return false
			}
			header, data, _ := strings.Cut(decodeString(part["image_url"]), ",")
			switch header {
			case "data:image/png;base64", "data:image/jpeg;base64", "data:image/webp;base64", "data:image/gif;base64":
				n, err := io.Copy(io.Discard, base64.NewDecoder(base64.StdEncoding, strings.NewReader(data)))
				return err == nil && n > 0
			}
		}
		return false
	})
	if ok {
		item[field] = parts
	}
	return ok
}
