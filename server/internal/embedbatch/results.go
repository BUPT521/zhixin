package embedbatch

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
)

// maxResultLineBytes 是单行结果的内存保护；正常的 1024 维浮点向量远小于此值。
const maxResultLineBytes = 16 << 20

// ItemFailure 是一项没有产出合法向量的原因。消息只保留提供方的错误摘要。
type ItemFailure struct {
	CustomID string
	Code     string
	Message  string
}

// Embedding 是一项成功的结果，CustomID 与输入文件的序号对应。
type Embedding struct {
	CustomID     string
	Vector       []float32
	PromptTokens int64
	TotalTokens  int64
}

// Report 是一个结果文件的解析结果。Missing 是按输入序号找不到的行；
// 调用方不能把缺少的行当作零向量或重复请求。
type Report struct {
	Embeddings   []Embedding
	Failures     []ItemFailure
	Missing      []string
	PromptTokens int64
	TotalTokens  int64
}

type embeddedItem struct {
	Object    string    `json:"object"`
	Embedding []float32 `json:"embedding"`
	Index     int       `json:"index"`
}

type embeddedBody struct {
	Data  []embeddedItem `json:"data"`
	Usage struct {
		PromptTokens int64 `json:"prompt_tokens"`
		TotalTokens  int64 `json:"total_tokens"`
	} `json:"usage"`
	Error json.RawMessage `json:"error"`
}

type resultLine struct {
	CustomID string `json:"custom_id"`
	Response *struct {
		StatusCode int             `json:"status_code"`
		RequestID  string          `json:"request_id"`
		Body       json.RawMessage `json:"body"`
	} `json:"response"`
	Error json.RawMessage `json:"error"`
}

type providerError struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

type parsedItem struct {
	embedding Embedding
	failure   *ItemFailure
}

// ParseOutput 解析输出 JSONL，按 expectedIDs 校验唯一性、顺序对应、响应状态、
// 向量维度与有限性。行级的提供方拒绝进入 Failures；整个文件无法解析时才返回
// 非 nil error，避免把文件名错误或格式变化误当成可以重试的单项失败。
func ParseOutput(data []byte, expectedIDs []string, dimensions int) (Report, error) {
	var report Report
	if len(expectedIDs) == 0 {
		return report, errors.New("embed batch: expected ids are empty")
	}
	known := make(map[string]struct{}, len(expectedIDs))
	for _, id := range expectedIDs {
		if id == "" {
			return report, errors.New("embed batch: expected id is empty")
		}
		if _, exists := known[id]; exists {
			return report, fmt.Errorf("embed batch: duplicate expected id %q", id)
		}
		known[id] = struct{}{}
	}
	got := make(map[string]parsedItem, len(expectedIDs))
	reader := bufio.NewReader(bytes.NewReader(data))
	lineNo := 0
	for {
		line, err := reader.ReadBytes('\n')
		if len(line) > maxResultLineBytes {
			return report, fmt.Errorf("embed batch: result line %d exceeds %d bytes", lineNo+1, maxResultLineBytes)
		}
		line = bytes.TrimSpace(line)
		if len(line) > 0 {
			lineNo++
			var raw resultLine
			if decodeErr := json.Unmarshal(line, &raw); decodeErr != nil {
				return report, fmt.Errorf("embed batch: decode result line %d: %w", lineNo, decodeErr)
			}
			if raw.CustomID == "" {
				return report, fmt.Errorf("embed batch: result line %d has no custom_id", lineNo)
			}
			if _, ok := known[raw.CustomID]; !ok {
				return report, fmt.Errorf("embed batch: result line %d has unknown custom_id %q", lineNo, raw.CustomID)
			}
			if _, duplicate := got[raw.CustomID]; duplicate {
				return report, fmt.Errorf("embed batch: duplicate result for %q", raw.CustomID)
			}
			item, parseErr := parseResultItem(raw, dimensions)
			if parseErr != nil {
				got[raw.CustomID] = parsedItem{failure: &ItemFailure{
					CustomID: raw.CustomID, Code: "invalid_result", Message: parseErr.Error(),
				}}
			} else if item.failure != nil {
				got[raw.CustomID] = parsedItem{failure: item.failure}
			} else {
				got[raw.CustomID] = parsedItem{embedding: item.embedding}
			}
		}
		if err != nil {
			if errors.Is(err, io.EOF) {
				break
			}
			return report, fmt.Errorf("embed batch: read result file: %w", err)
		}
	}
	for _, id := range expectedIDs {
		item, ok := got[id]
		if !ok {
			report.Missing = append(report.Missing, id)
			continue
		}
		if item.failure != nil {
			report.Failures = append(report.Failures, *item.failure)
			continue
		}
		report.Embeddings = append(report.Embeddings, item.embedding)
		report.PromptTokens += item.embedding.PromptTokens
		report.TotalTokens += item.embedding.TotalTokens
	}
	return report, nil
}

func parseResultItem(raw resultLine, dimensions int) (parsedItem, error) {
	var parsed parsedItem
	fail := func(code, message string) (parsedItem, error) {
		parsed.failure = &ItemFailure{CustomID: raw.CustomID, Code: code, Message: truncateRunes(message, 300)}
		return parsed, nil
	}
	if providerFailure(raw.Error) {
		code, message := providerErrorInfo(raw.Error)
		return fail(code, message)
	}
	if raw.Response == nil {
		return fail("missing_response", "result line has neither response nor error")
	}
	if raw.Response.StatusCode != 200 {
		code, message := "http_"+fmt.Sprint(raw.Response.StatusCode), "provider returned a non-200 response"
		if body := bytes.TrimSpace(raw.Response.Body); len(body) > 0 && body[0] == '{' {
			if bodyCode, bodyMessage := providerErrorInfo(raw.Response.Body); bodyMessage != "" {
				if bodyCode != "" {
					code = bodyCode
				}
				message = bodyMessage
			}
		}
		return fail(code, message)
	}
	var body embeddedBody
	if err := json.Unmarshal(raw.Response.Body, &body); err != nil {
		return parsed, fmt.Errorf("decode embedding response body: %w", err)
	}
	if providerFailure(body.Error) {
		code, message := providerErrorInfo(body.Error)
		return fail(code, message)
	}
	if len(body.Data) != 1 {
		return parsed, fmt.Errorf("embedding response has %d items, want 1", len(body.Data))
	}
	item := body.Data[0]
	if item.Index != 0 {
		return parsed, fmt.Errorf("embedding index is %d, want 0", item.Index)
	}
	if len(item.Embedding) == 0 {
		return parsed, errors.New("embedding vector is empty")
	}
	if dimensions > 0 && len(item.Embedding) != dimensions {
		return parsed, fmt.Errorf("embedding has %d dimensions, want %d", len(item.Embedding), dimensions)
	}
	for i, value := range item.Embedding {
		if math.IsNaN(float64(value)) || math.IsInf(float64(value), 0) {
			return parsed, fmt.Errorf("embedding value %d is not finite", i)
		}
	}
	parsed.embedding = Embedding{
		CustomID:     raw.CustomID,
		Vector:       append([]float32(nil), item.Embedding...),
		PromptTokens: body.Usage.PromptTokens,
		TotalTokens:  body.Usage.TotalTokens,
	}
	return parsed, nil
}

func providerFailure(raw json.RawMessage) bool {
	trimmed := bytes.TrimSpace(raw)
	return len(trimmed) > 0 && !bytes.Equal(trimmed, []byte("null"))
}

func providerErrorInfo(raw json.RawMessage) (string, string) {
	return providerErrorInfoDepth(raw, 0)
}

func providerErrorInfoDepth(raw json.RawMessage, depth int) (string, string) {
	trimmed := bytes.TrimSpace(raw)
	if !providerFailure(trimmed) {
		return "", ""
	}
	if depth < 2 {
		var nested struct {
			Error json.RawMessage `json:"error"`
		}
		if err := json.Unmarshal(trimmed, &nested); err == nil && providerFailure(nested.Error) {
			return providerErrorInfoDepth(nested.Error, depth+1)
		}
	}
	var one providerError
	if err := json.Unmarshal(trimmed, &one); err == nil && (one.Code != "" || one.Message != "") {
		code := one.Code
		if code == "" {
			code = "provider_error"
		}
		message := one.Message
		if message == "" {
			message = "provider returned an item error without a message"
		}
		return code, truncateRunes(message, 300)
	}
	var text string
	if err := json.Unmarshal(trimmed, &text); err == nil && text != "" {
		return "provider_error", truncateRunes(text, 300)
	}
	return "provider_error", truncateRunes(string(trimmed), 300)
}
