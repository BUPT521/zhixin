package llmproxy

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

type chatRequest struct {
	fields   map[string]json.RawMessage
	model    *liveModel
	purpose  string
	stream   bool
	standard bool
	deadline time.Time
	output   int64
}

func (p *Proxy) readChatRequest(w http.ResponseWriter, r *http.Request, opts RequestOptions) *chatRequest {
	deadline := p.roundDeadline(opts.RoundBudgetMs)
	fields, ok := p.readBody(w, r)
	if !ok {
		return nil
	}
	model := p.findModel(w, r, fields, KindChat)
	if model == nil {
		return nil
	}
	// 接入密钥用于形状各异的第三方请求，只转发支持的字段。应用内请求严格校验。
	lenient := auth.MustPrincipal(r.Context()).KeyID != ""
	if lenient {
		normalizeClientResponses(fields)
	}
	if !allowFields(w, r, fields, lenient, chatFields, clientHintFields) {
		return nil
	}
	req := &chatRequest{fields: fields, model: model, purpose: "chat", standard: opts.Standard, deadline: deadline}
	if err := req.validate(lenient); err != nil {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, err.Error())
		return nil
	}
	if !opts.Standard {
		switch name := r.Header.Get("X-Zhixin-Purpose"); name {
		case "hint", "explain":
			req.purpose = name
		case "grade":
			// 批改按有效判定收费，普通对话不能靠用途头改变计量方式。
			if !hasGradeTool(fields["tools"]) {
				httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "grading requires grade_attempt")
				return nil
			}
			req.purpose = name
		}
	}
	return req
}

func (req *chatRequest) validate(lenient bool) error {
	fields := req.fields
	if !normalizeChatInput(fields) {
		return errors.New("input must be a list of input items")
	}
	if raw, ok := fields["instructions"]; ok && !isJSONString(raw) {
		return errors.New("instructions must be a string")
	}
	if raw, ok := fields["tools"]; ok && !functionToolsOnly(raw) {
		return errors.New("tools must be a list of functions")
	}
	if raw, ok := fields["stream"]; ok && json.Unmarshal(raw, &req.stream) != nil {
		return errors.New("stream must be a boolean")
	}
	output, err := responsesOutputLimit(fields, lenient)
	req.output = output
	return err
}

// chatFields 是转发前允许经过的 Responses 请求字段。客户端不发
// `previous_response_id`，服务端也不保存会话；`temperature` 与 `top_p` 仍然
// 放行，供管理端自测与排查使用，客户端不再发送这两个字段。
//
// `store` 放行但取值不由客户端决定：Responses 创建接口默认 `store: true`，
// 上游会把用户内容保存在模型来源一侧。转发前一律改写成 false。
var chatFields = map[string]bool{
	"model": true, "instructions": true, "input": true,
	"max_output_tokens": true, "temperature": true, "top_p": true,
	"stream": true, "tools": true, "tool_choice": true, "parallel_tool_calls": true,
	"reasoning": true, "text": true, "store": true,
}

// clientHintFields 是第三方 Responses 客户端常见、接受但不原样转发的字段。
// prompt_cache_key 参与会话调度，其他提示字段由服务端与来源决定。
var clientHintFields = map[string]bool{
	"prompt_cache_key": true, "prompt_cache_retention": true, "prompt_cache_options": true,
	"service_tier": true, "include": true,
}

func functionToolsOnly(raw json.RawMessage) bool {
	var tools []struct {
		Type string `json:"type"`
	}
	if json.Unmarshal(raw, &tools) != nil || tools == nil {
		return false
	}
	for _, tool := range tools {
		if tool.Type != "function" {
			return false
		}
	}
	return true
}

// stripClientHints 删掉接受但不转发的字段，剩下的才是交给来源的请求体。
func stripClientHints(fields map[string]json.RawMessage) {
	for name := range clientHintFields {
		delete(fields, name)
	}
}

// responsesOutputLimit 确定用于预留和转发的输出上限。访问令牌省略时使用 4096，
// 接入密钥省略或提供无效值时使用上限 32768，整数越界时取最近的边界。
func responsesOutputLimit(fields map[string]json.RawMessage, lenient bool) (int64, error) {
	raw, ok := fields["max_output_tokens"]
	var output int64
	switch {
	case lenient && (!ok || bytes.Equal(bytes.TrimSpace(raw), []byte("null"))):
		output = maxOutputTokens
	case !ok:
		output = defaultOutputTokens
	case json.Unmarshal(raw, &output) != nil:
		if !lenient {
			return 0, fmt.Errorf("max_output_tokens must be between %d and %d", minOutputTokens, maxOutputTokens)
		}
		output = maxOutputTokens
	}
	if output < minOutputTokens || output > maxOutputTokens {
		if !lenient {
			return 0, fmt.Errorf("max_output_tokens must be between %d and %d", minOutputTokens, maxOutputTokens)
		}
		if output < minOutputTokens {
			output = minOutputTokens
		} else {
			output = maxOutputTokens
		}
	}
	fields["max_output_tokens"] = json.RawMessage(strconv.FormatInt(output, 10))
	return output, nil
}

// 对话输出上限的三个数字，单位是 token。客户端按上下文上限的四分之一计算，
// 最高取到 maxOutputTokens，服务端对访问令牌按同一组数字校验（ADR-0055）。
const (
	minOutputTokens     = 16
	maxOutputTokens     = 32768
	defaultOutputTokens = 4096
)

func isJSONArray(raw json.RawMessage) bool {
	trimmed := bytes.TrimSpace(raw)
	return len(trimmed) > 0 && trimmed[0] == '['
}

func isJSONString(raw json.RawMessage) bool {
	var s string
	return json.Unmarshal(raw, &s) == nil
}

// normalizeClientResponses 在校验与额度估算之前转换接入密钥请求。
// 客户端同时发送两种写法时，以对应的 Responses 字段为准。
func normalizeClientResponses(fields map[string]json.RawMessage) {
	if raw := fields["input"]; bytes.HasPrefix(bytes.TrimSpace(raw), []byte(`"`)) {
		fields["input"] = bytes.Join([][]byte{
			[]byte(`[{"type":"message","role":"user","content":`), raw, []byte(`}]`),
		}, nil)
	}
	if _, ok := fields["max_output_tokens"]; !ok {
		for _, alias := range []string{"max_completion_tokens", "max_tokens"} {
			if raw, ok := fields[alias]; ok {
				fields["max_output_tokens"] = raw
				break
			}
		}
	}
	var format struct {
		Type string `json:"type"`
	}
	if json.Unmarshal(fields["response_format"], &format) == nil && (format.Type == "text" || format.Type == "json_object") {
		value, _ := json.Marshal(format)
		fillResponseOption(fields, "text", "format", value)
	}
	if effort := clientReasoningEffort(fields["reasoning_effort"], fields["thinking"]); effort != "" {
		value, _ := json.Marshal(effort)
		fillResponseOption(fields, "reasoning", "effort", value)
	}
}

func clientReasoningEffort(rawEffort, rawThinking json.RawMessage) string {
	effort := decodeString(rawEffort)
	switch effort {
	case "none", "minimal", "low", "medium", "high", "xhigh", "max":
	default:
		effort = ""
	}
	var thinking struct {
		Type string `json:"type"`
	}
	if json.Unmarshal(rawThinking, &thinking) == nil {
		switch thinking.Type {
		case "disabled":
			return "none"
		case "enabled":
			if effort == "" || effort == "none" {
				return "high"
			}
		}
	}
	return effort
}

func fillResponseOption(fields map[string]json.RawMessage, field, option string, value json.RawMessage) {
	options := make(map[string]json.RawMessage)
	if raw, ok := fields[field]; ok {
		if json.Unmarshal(raw, &options) != nil || options == nil {
			return
		}
	}
	if _, exists := options[option]; !exists {
		options[option] = value
		fields[field], _ = json.Marshal(options)
	}
}

// requestFieldsWithModel 复制请求字段，供每次尝试分别转换。
// Responses 接口可能默认保存响应，因此转发时显式关闭保存。
func requestFieldsWithModel(fields map[string]json.RawMessage, model string) map[string]json.RawMessage {
	out := maps.Clone(fields)
	out["model"], _ = json.Marshal(model)
	out["store"] = json.RawMessage("false")
	return out
}

func responsesUpstreamBody(fields map[string]json.RawMessage, route liveRoute, session string) ([]byte, error) {
	out := requestFieldsWithModel(fields, route.UpstreamModel)
	if endpoint, err := url.Parse(route.Provider.BaseURL); err == nil {
		switch strings.ToLower(endpoint.Hostname()) {
		case "api.commandcode.ai":
			if session != "" {
				out["prompt_cache_key"], _ = json.Marshal(session)
			}
		case "api.deepseek.com":
			delete(out, "parallel_tool_calls")
			adaptDeepSeekObject(out, "reasoning", "summary")
			adaptDeepSeekObject(out, "text", "verbosity")
		}
	}
	return json.Marshal(out)
}

// adaptDeepSeekObject 移除 DeepSeek 接受但忽略的提示，并换算推理强度。
func adaptDeepSeekObject(fields map[string]json.RawMessage, field, ignored string) {
	var options map[string]json.RawMessage
	if json.Unmarshal(fields[field], &options) != nil || options == nil {
		return
	}
	delete(options, ignored)
	if field == "reasoning" {
		switch decodeString(options["effort"]) {
		case "minimal":
			options["effort"] = json.RawMessage(`"low"`)
		case "medium", "xhigh":
			options["effort"] = json.RawMessage(`"high"`)
		}
	}
	if len(options) == 0 {
		delete(fields, field)
		return
	}
	fields[field], _ = json.Marshal(options)
}

// maxSessionIDBytes 是客户端讨论标识的长度上限。超长或为空的标识按没有处理，
// 不让它影响路由选择，也不写进日志。
const maxSessionIDBytes = 64

// 第三方会话标识可以带前缀，例如 OpenCode 的 ses_ 加 64 位十六进制字符。
const maxClientSessionIDBytes = 128

// sessionKey 按账号散列讨论标识，供知新调度与来源的缓存亲和使用。
func sessionKey(userID string, raw *string, maxBytes int) string {
	if raw == nil {
		return ""
	}
	id := strings.TrimSpace(*raw)
	if id == "" || len(id) > maxBytes {
		return ""
	}
	sum := sha256.Sum256([]byte(userID + "\x00" + id))
	return hex.EncodeToString(sum[:16])
}

// routingSessionKey 依次取知新标识、第三方会话头、缓存键和首条用户消息。
func routingSessionKey(userID string, explicit *string, headers http.Header, cacheKey, input json.RawMessage) string {
	if key := sessionKey(userID, explicit, maxSessionIDBytes); key != "" {
		return key
	}
	for _, name := range []string{
		"X-OpenCode-Session", "X-Session-Affinity", "X-Session-Id",
		"X-DeepSeek-Harness-Session-Id", "X-OpenCode-Session-Id",
	} {
		id := headers.Get(name)
		if key := sessionKey(userID, &id, maxClientSessionIDBytes); key != "" {
			return key
		}
	}
	var id string
	if len(cacheKey) > 0 && json.Unmarshal(cacheKey, &id) == nil {
		if key := sessionKey(userID, &id, maxClientSessionIDBytes); key != "" {
			return key
		}
	}
	// 缺少标识时，只要保留首条用户消息，追加消息和变动的 instructions 都不影响调度。
	decoder := json.NewDecoder(bytes.NewReader(input))
	if start, err := decoder.Token(); err != nil || start != json.Delim('[') {
		return ""
	}
	for decoder.More() {
		var item struct {
			Type    string          `json:"type"`
			Role    string          `json:"role"`
			Content json.RawMessage `json:"content"`
		}
		if err := decoder.Decode(&item); err != nil {
			return ""
		}
		if item.Role != "user" || (item.Type != "" && item.Type != "message") {
			continue
		}
		content := item.Content
		if isJSONString(content) {
			var text string
			if json.Unmarshal(content, &text) != nil || strings.TrimSpace(text) == "" {
				return ""
			}
		} else if !isJSONArray(content) {
			return ""
		}
		var compact bytes.Buffer
		if json.Compact(&compact, content) != nil || compact.Len() <= 2 {
			return ""
		}
		// 独立的命名空间避免显式标识与消息派生的键重合。
		hash := sha256.New()
		hash.Write([]byte("first-user-message\x00" + userID + "\x00"))
		hash.Write(compact.Bytes())
		return "input:" + hex.EncodeToString(hash.Sum(nil)[:16])
	}
	return ""
}
