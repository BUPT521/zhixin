package llmproxy

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"slices"
	"strings"
)

const defaultChatInputError = "input must be a list of input items"

// The same canonical objects are used for capability checks, estimates and forwarding.
// IDs referring to upstream files and previous responses are never accepted.
func normalizeChatInput(fields map[string]json.RawMessage) bool {
	ok, _ := normalizeChatInputWithMode(fields, false)
	return ok
}

// normalizeChatInputWithMode validates and canonicalizes Responses input items.
// In lenient mode (the open gate /v1/open/responses), output-only replay metadata
// is stripped, reasoning items are validated and omitted for stateless cross-provider
// failover, Chat Completions text parts and null content/output are normalized, and
// inline image data URLs tolerate case variations, jpg aliases and base64 whitespace.
// Returned error details identify item indices and constraints without echoing user content.
func normalizeChatInputWithMode(fields map[string]json.RawMessage, lenient bool) (bool, string) {
	if raw, exists := fields["input"]; !exists || len(bytes.TrimSpace(raw)) == 0 || isJSONNull(raw) {
		return false, "input is required"
	}
	input, ok, reason := normalizeInputListWithMode(fields["input"], "input", func(i int, item map[string]json.RawMessage) (keep bool, ok bool, detail string) {
		path := fmt.Sprintf("input[%d]", i)
		if item == nil {
			return false, false, path + " must be a JSON object"
		}
		kind := decodeString(item["type"])
		if kind == "" && item["type"] != nil && (!lenient || !isJSONNull(item["type"])) {
			return false, false, path + ".type must be a string"
		}
		switch kind {
		case "", "message":
			allowed := []string{"role", "content"}
			if lenient {
				allowed = append(allowed, "id", "status", "phase", "created_at")
			}
			if !inputKeys(item, allowed...) {
				return false, false, path + " contains unsupported message field"
			}
			role := decodeString(item["role"])
			if !slices.Contains([]string{"developer", "system", "user", "assistant"}, role) {
				return false, false, path + ".role is invalid"
			}
			if lenient {
				stripKeys(item, "id", "status", "phase", "created_at")
				if isJSONNull(item["type"]) {
					delete(item, "type")
				}
				if raw, exists := item["content"]; !exists || isJSONNull(raw) {
					item["content"] = json.RawMessage(`""`)
				}
			}
			if ok, detail := normalizeContentWithMode(item, "content", path+".content", role, lenient); !ok {
				return false, false, detail
			}
			return true, true, ""
		case "function_call":
			allowed := []string{"name", "arguments", "call_id"}
			if lenient {
				allowed = append(allowed, "id", "status", "namespace", "parsed_arguments")
			}
			if !inputKeys(item, allowed...) {
				return false, false, path + " contains unsupported function_call field"
			}
			if lenient {
				stripKeys(item, "id", "status", "namespace", "parsed_arguments")
				if raw, exists := item["arguments"]; !exists || isJSONNull(raw) {
					item["arguments"] = json.RawMessage(`"{}"`)
				}
			}
			if decodeString(item["call_id"]) == "" || decodeString(item["name"]) == "" || !inputString(item["arguments"]) {
				return false, false, path + " function_call requires non-empty call_id, name and string arguments"
			}
			return true, true, ""
		case "function_call_output":
			allowed := []string{"output", "call_id"}
			if lenient {
				allowed = append(allowed, "id", "status")
			}
			if !inputKeys(item, allowed...) {
				return false, false, path + " contains unsupported function_call_output field"
			}
			if lenient {
				stripKeys(item, "id", "status")
				if raw, exists := item["output"]; !exists || isJSONNull(raw) {
					item["output"] = json.RawMessage(`""`)
				}
			}
			if decodeString(item["call_id"]) == "" {
				return false, false, path + " function_call_output requires non-empty call_id"
			}
			if ok, detail := normalizeContentWithMode(item, "output", path+".output", "tool", lenient); !ok {
				return false, false, detail
			}
			return true, true, ""
		case "reasoning":
			if !lenient {
				return false, false, path + " has unsupported item type"
			}
			if !inputKeys(item, "id", "status", "summary", "content", "encrypted_content") {
				return false, false, path + " contains unsupported reasoning field"
			}
			for _, key := range []string{"id", "status", "encrypted_content"} {
				if raw, exists := item[key]; exists && !isJSONNull(raw) && !inputString(raw) {
					return false, false, path + "." + key + " must be a string"
				}
			}
			for _, key := range []string{"summary", "content"} {
				if raw, exists := item[key]; exists && !isJSONNull(raw) && !isJSONArray(raw) {
					return false, false, path + "." + key + " must be an array"
				}
			}
			// Stateless proxy (store: false) cannot replay provider-scoped reasoning IDs
			// or encrypted blobs across failover routes; validate shape and drop it.
			return false, true, ""
		}
		return false, false, path + " has unsupported item type"
	})
	if ok {
		fields["input"] = input
		return true, ""
	}
	if reason == "" {
		reason = defaultChatInputError
	}
	return false, reason
}

func isJSONNull(raw json.RawMessage) bool {
	return bytes.Equal(bytes.TrimSpace(raw), []byte("null"))
}

func stripKeys(item map[string]json.RawMessage, keys ...string) {
	for _, key := range keys {
		delete(item, key)
	}
}

func inputString(raw json.RawMessage) bool {
	trimmed := bytes.TrimSpace(raw)
	return len(trimmed) > 0 && trimmed[0] == '"'
}

func inputKeys(item map[string]json.RawMessage, allowed ...string) bool {
	for key := range item {
		if key != "type" && !slices.Contains(allowed, key) {
			return false
		}
	}
	return true
}

func normalizeInputListWithMode(raw json.RawMessage, path string, valid func(int, map[string]json.RawMessage) (keep, ok bool, detail string)) (json.RawMessage, bool, string) {
	if !isJSONArray(raw) {
		return nil, false, path + " must be a list"
	}
	d := json.NewDecoder(bytes.NewReader(raw))
	if _, err := d.Token(); err != nil {
		return nil, false, path + " must be a list"
	}
	var buf bytes.Buffer
	buf.WriteByte('[')
	written := 0
	for i := 0; d.More(); i++ {
		if i >= 4096 {
			return nil, false, path + " exceeds 4096 items"
		}
		var item map[string]json.RawMessage
		if d.Decode(&item) != nil {
			return nil, false, fmt.Sprintf("%s[%d] must be a JSON object", path, i)
		}
		keep, ok, detail := valid(i, item)
		if !ok {
			return nil, false, detail
		}
		if !keep {
			continue
		}
		if written > 0 {
			buf.WriteByte(',')
		}
		value, err := json.Marshal(item)
		if err != nil {
			return nil, false, fmt.Sprintf("%s[%d] could not be encoded", path, i)
		}
		buf.Write(value)
		written++
	}
	if _, err := d.Token(); err != nil {
		return nil, false, path + " must be a list"
	}
	buf.WriteByte(']')
	return buf.Bytes(), true, ""
}

func normalizeContentWithMode(item map[string]json.RawMessage, field, path, role string, lenient bool) (bool, string) {
	if inputString(item[field]) {
		return true, ""
	}
	if !isJSONArray(item[field]) {
		return false, path + " must be a string or list of content items"
	}
	parts, ok, reason := normalizeInputListWithMode(item[field], path, func(i int, part map[string]json.RawMessage) (bool, bool, string) {
		partPath := fmt.Sprintf("%s[%d]", path, i)
		if part == nil {
			return false, false, partPath + " must be a JSON object"
		}
		kind := decodeString(part["type"])
		switch kind {
		case "input_text", "output_text":
			allowed := []string{"text"}
			if lenient {
				allowed = append(allowed, "annotations", "logprobs")
			}
			if !inputKeys(part, allowed...) {
				return false, false, partPath + " contains unsupported text field"
			}
			if !inputString(part["text"]) {
				return false, false, partPath + ".text must be a string"
			}
			if lenient {
				stripKeys(part, "annotations", "logprobs")
			}
			return true, true, ""
		case "text":
			if !lenient {
				return false, false, partPath + " has unsupported content type"
			}
			if !inputKeys(part, "text", "annotations", "logprobs") {
				return false, false, partPath + " contains unsupported text field"
			}
			if !inputString(part["text"]) {
				return false, false, partPath + ".text must be a string"
			}
			stripKeys(part, "annotations", "logprobs")
			if role == "assistant" {
				part["type"] = json.RawMessage(`"output_text"`)
			} else {
				part["type"] = json.RawMessage(`"input_text"`)
			}
			return true, true, ""
		case "refusal":
			if !lenient || role != "assistant" {
				return false, false, partPath + " has unsupported content type"
			}
			if !inputKeys(part, "refusal", "annotations", "logprobs") {
				return false, false, partPath + " contains unsupported refusal field"
			}
			if !inputString(part["refusal"]) {
				return false, false, partPath + ".refusal must be a string"
			}
			stripKeys(part, "annotations", "logprobs")
			return true, true, ""
		case "input_image":
			if !inputKeys(part, "image_url", "detail") {
				return false, false, partPath + " contains unsupported input_image field"
			}
			if detail, exists := part["detail"]; exists {
				if lenient && isJSONNull(detail) {
					delete(part, "detail")
				} else if !slices.Contains([]string{"low", "high", "auto", "original"}, decodeString(detail)) {
					return false, false, partPath + ".detail is invalid"
				}
			}
			rawURL, ok := extractImageURL(part["image_url"], lenient)
			if !ok {
				return false, false, partPath + ".image_url must be a base64 image data URL"
			}
			canonical, ok := validateImageDataURL(rawURL, lenient)
			if !ok {
				return false, false, partPath + ".image_url must be a base64 image data URL"
			}
			if lenient {
				encoded, err := json.Marshal(canonical)
				if err != nil {
					return false, false, partPath + ".image_url could not be encoded"
				}
				part["image_url"] = encoded
			}
			return true, true, ""
		}
		return false, false, partPath + " has unsupported content type"
	})
	if ok {
		item[field] = parts
		return true, ""
	}
	return false, reason
}

func extractImageURL(raw json.RawMessage, lenient bool) (string, bool) {
	if inputString(raw) {
		return decodeString(raw), true
	}
	if !lenient {
		return "", false
	}
	var wrapped struct {
		URL json.RawMessage `json:"url"`
	}
	if json.Unmarshal(raw, &wrapped) != nil || !inputString(wrapped.URL) {
		return "", false
	}
	return decodeString(wrapped.URL), true
}

func validateImageDataURL(raw string, lenient bool) (string, bool) {
	if lenient {
		raw = strings.TrimSpace(raw)
	}
	header, data, found := strings.Cut(raw, ",")
	if !found {
		return "", false
	}
	if !lenient {
		switch header {
		case "data:image/png;base64", "data:image/jpeg;base64", "data:image/webp;base64", "data:image/gif;base64":
			n, err := io.Copy(io.Discard, base64.NewDecoder(base64.StdEncoding, strings.NewReader(data)))
			return raw, err == nil && n > 0
		default:
			return "", false
		}
	}
	var canonicalHeader string
	switch strings.ToLower(strings.TrimSpace(header)) {
	case "data:image/png;base64":
		canonicalHeader = "data:image/png;base64"
	case "data:image/jpeg;base64", "data:image/jpg;base64":
		canonicalHeader = "data:image/jpeg;base64"
	case "data:image/webp;base64":
		canonicalHeader = "data:image/webp;base64"
	case "data:image/gif;base64":
		canonicalHeader = "data:image/gif;base64"
	default:
		return "", false
	}
	clean := stripASCIIWhitespace(data)
	if clean == "" {
		return "", false
	}
	n, err := io.Copy(io.Discard, base64.NewDecoder(base64.StdEncoding, strings.NewReader(clean)))
	if err != nil || n == 0 {
		n, err = io.Copy(io.Discard, base64.NewDecoder(base64.RawStdEncoding, strings.NewReader(clean)))
		if err != nil || n == 0 {
			return "", false
		}
		if rem := len(clean) % 4; rem != 0 {
			clean += strings.Repeat("=", 4-rem)
		}
	}
	return canonicalHeader + "," + clean, true
}

func stripASCIIWhitespace(s string) string {
	if !strings.ContainsAny(s, " \t\r\n") {
		return s
	}
	var b strings.Builder
	b.Grow(len(s))
	for i := range len(s) {
		switch s[i] {
		case ' ', '\t', '\r', '\n':
		default:
			b.WriteByte(s[i])
		}
	}
	return b.String()
}
