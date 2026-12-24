package llmproxy

import (
	"bytes"
	"crypto/rand"
	"encoding/json"
	"net/url"
	"regexp"
	"strings"
)

const (
	dsmlMarker   = "｜" + "DSML" + "｜"
	dsmlOpen     = "<" + dsmlMarker
	dsmlClose    = "</" + dsmlMarker
	maxDSMLBytes = maxStreamEventBytes / 4
)

var (
	dsmlInvoke   = regexp.MustCompile("^invoke\\s+name=\"([^\"]+)\"$")
	dsmlParam    = regexp.MustCompile("^" + dsmlOpen + "\\s*parameter\\s+name=\"([^\"]+)\"(?:\\s+string=\"(true|false)\")?\\s*>")
	dsmlParamEnd = regexp.MustCompile(dsmlClose + "\\s*parameter\\s*>")
)

type dsmlObject = map[string]any

// 每个响应独占一个适配器。只恢复本次请求允许的函数，原生调用优先。
type dsmlAdapter struct {
	allowed    map[string]bool
	seen       map[string]bool
	calls      []dsmlObject
	native     bool
	size       int
	parts      map[[2]int]*dsmlText
	nextOutput int
	finished   bool
	renumber   bool
}

func newDSMLAdapter(route liveRoute, fields map[string]json.RawMessage) *dsmlAdapter {
	endpoint, _ := url.Parse(route.Provider.BaseURL)
	model := strings.ToLower(route.UpstreamModel)
	official := endpoint != nil && strings.EqualFold(endpoint.Hostname(), "api.deepseek.com")
	if !official && !strings.HasPrefix(model, "deepseek-") && !strings.HasPrefix(model, "deepseek/") {
		return nil
	}
	a := &dsmlAdapter{allowed: map[string]bool{}, seen: map[string]bool{}, parts: map[[2]int]*dsmlText{}}
	var tools []struct{ Type, Name string }
	if json.Unmarshal(fields["tools"], &tools) != nil || len(tools) == 0 {
		return a
	}
	var choice string
	var forced struct{ Type, Name string }
	if raw := fields["tool_choice"]; len(raw) > 0 {
		if json.Unmarshal(raw, &choice) != nil {
			if json.Unmarshal(raw, &forced) != nil || forced.Type != "function" || forced.Name == "" {
				return a
			}
		} else if choice != "auto" && choice != "required" {
			return a
		}
	}
	for _, tool := range tools {
		if tool.Type == "function" && tool.Name != "" && (forced.Name == "" || forced.Name == tool.Name) {
			a.allowed[tool.Name] = true
		}
	}
	return a
}

// 普通正文只暂留可能组成标签的尾部。已确认的调用逐段累积，避免每次增量重扫全文。
type dsmlText struct {
	pending      string
	wrapper      string
	wrapped      []dsmlInvocation
	wrappedBytes int
	name         string
	body         strings.Builder
	overflow     bool
	itemID       string
}

type dsmlInvocation struct{ name, body string }

// 包裹多条调用时，外层标签闭合后才采纳其中的调用。
func (s *dsmlText) finishInvoke(a *dsmlAdapter) {
	if !s.overflow && a.allowed[s.name] {
		if s.wrapper == "" {
			a.add(s.name, s.body.String())
		} else {
			s.wrappedBytes += len(s.name) + s.body.Len() + 64
			if s.wrappedBytes <= maxDSMLBytes {
				s.wrapped = append(s.wrapped, dsmlInvocation{s.name, s.body.String()})
			}
		}
	}
	s.resetInvoke()
}

func (s *dsmlText) feed(a *dsmlAdapter, text string, final bool) string {
	text = s.pending + text
	s.pending = ""
	var out strings.Builder
	write := func(chunk string) {
		if s.name != "" || s.overflow {
			if s.body.Len()+len(chunk) > maxDSMLBytes {
				s.overflow = true
			}
			if !s.overflow {
				s.body.WriteString(chunk)
			}
		} else if s.wrapper == "" {
			out.WriteString(chunk)
		}
	}
	const bar = "｜"
	for len(text) > 0 {
		// 普通的 DSML 标记即使没有尖括号标签也要从正文里去掉；参数值里的
		// 同名文字保留给 add 校验并拒绝损坏的调用。
		if s.wrapper == "" && s.name == "" && !s.overflow {
			barAt := strings.Index(text, bar)
			lt := strings.IndexByte(text, '<')
			if barAt >= 0 && (lt < 0 || barAt < lt) {
				write(text[:barAt])
				rest := text[barAt:]
				if strings.HasPrefix(rest, dsmlMarker) {
					text = rest[len(dsmlMarker):]
					continue
				}
				if !final && strings.HasPrefix(dsmlMarker, rest) {
					s.pending = strings.Clone(rest)
					break
				}
				write(bar)
				text = rest[len(bar):]
				continue
			}
		}
		i := strings.IndexByte(text, '<')
		if i < 0 {
			write(text)
			break
		}
		write(text[:i])
		text = text[i:]
		closing := strings.HasPrefix(text, dsmlClose)
		if !closing && !strings.HasPrefix(text, dsmlOpen) {
			if !final && (strings.HasPrefix(dsmlOpen, text) || strings.HasPrefix(dsmlClose, text)) {
				s.pending = strings.Clone(text)
				break
			}
			write("<")
			text = text[1:]
			continue
		}
		end := strings.IndexByte(text, '>')
		if end < 0 || end > 1024 {
			if len(text) > 1024 {
				if s.name != "" || s.overflow {
					s.overflow = true
				} else {
					// 普通正文里的超长“标签”不是可解析的 DSML，只丢掉
					// 标签前缀后继续处理后面的文字，不能吞掉整段正文。
					prefixLen := len(dsmlOpen)
					if closing {
						prefixLen = len(dsmlClose)
					}
					text = text[prefixLen:]
					continue
				}
			} else if !final {
				s.pending = strings.Clone(text)
			}
			break
		}
		tag := text[:end+1]
		text = text[end+1:]
		prefix := dsmlOpen
		if closing {
			prefix = dsmlClose
		}
		label := strings.TrimSpace(tag[len(prefix) : len(tag)-1])
		switch {
		case label == "calls" || label == "tool_calls" || label == "function_calls":
			if closing && s.wrapper == label {
				if s.wrappedBytes <= maxDSMLBytes {
					for _, call := range s.wrapped {
						a.add(call.name, call.body)
					}
				}
				s.wrapper = ""
			} else if !closing {
				s.wrapper = strings.Clone(label)
			}
			s.wrapped = nil
			s.wrappedBytes = 0
			s.resetInvoke()
		case closing && label == "invoke":
			s.finishInvoke(a)
		case !closing && strings.HasPrefix(label, "invoke"):
			s.resetInvoke()
			if m := dsmlInvoke.FindStringSubmatch(label); m != nil {
				s.name = strings.Clone(m[1])
			} else {
				s.overflow = true
			}
		case s.name != "" || s.overflow:
			write(tag)
			// 未知或畸形标签在普通正文中只丢掉标签本身，不改变后续正文。
		}
	}
	return out.String()
}

func (s *dsmlText) resetInvoke() {
	s.name = ""
	s.overflow = false
	s.body.Reset()
}

func decodeDSMLJSON(raw string) any {
	if !json.Valid([]byte(raw)) {
		return nil
	}
	d := json.NewDecoder(strings.NewReader(raw))
	d.UseNumber()
	var v any
	if d.Decode(&v) != nil {
		return nil
	}
	return v
}

func dsmlInput(value string) dsmlObject {
	v := decodeDSMLJSON(value)
	if entries, ok := v.([]any); ok {
		var texts []string
		for _, entry := range entries {
			obj, _ := entry.(dsmlObject)
			text, ok := obj["text"].(string)
			if !ok {
				return nil
			}
			texts = append(texts, text)
		}
		v = decodeDSMLJSON(strings.Join(texts, "\n"))
	}
	obj, _ := v.(dsmlObject)
	return obj
}

// 不将缺少闭合标签、参数重名或 JSON 损坏的片段推测为可执行调用。
func (a *dsmlAdapter) add(name, body string) {
	args := dsmlObject{}
	for body = strings.TrimSpace(body); body != ""; {
		m := dsmlParam.FindStringSubmatch(body)
		if m == nil {
			return
		}
		body = body[len(m[0]):]
		end := dsmlParamEnd.FindStringIndex(body)
		if end == nil {
			return
		}
		value := strings.TrimSpace(body[:end[0]])
		if value == "" || strings.Contains(value, dsmlMarker) {
			return
		}
		body = strings.TrimSpace(body[end[1]:])
		key := m[1]
		if key == "input" {
			nested := dsmlInput(value)
			if len(nested) == 0 {
				return
			}
			for k, v := range nested {
				if _, exists := args[k]; exists {
					return
				}
				args[k] = v
			}
			continue
		}
		if _, exists := args[key]; exists {
			return
		}
		if m[2] == "false" {
			v := decodeDSMLJSON(value)
			if v == nil && value != "null" {
				return
			}
			args[key] = v
		} else {
			args[key] = value
		}
	}
	if len(args) == 0 {
		return
	}
	encoded, err := marshalDSMLJSON(args)
	if err != nil {
		return
	}
	key := name + "\x00" + string(encoded)
	if a.seen[key] || a.size+len(key)+512 > maxDSMLBytes {
		return
	}
	a.size += len(key) + 512
	a.seen[key] = true
	id := rand.Text()
	a.calls = append(a.calls, dsmlObject{"type": "function_call", "status": "completed", "name": name, "arguments": string(encoded), "id": "fc_" + id, "call_id": "call_" + id})
}

func (a *dsmlAdapter) cleanPart(part dsmlObject) bool {
	if part["type"] != "output_text" {
		return false
	}
	text, _ := part["text"].(string)
	if !strings.Contains(text, dsmlMarker) {
		return false
	}
	part["text"] = new(dsmlText).feed(a, text, true)
	delete(part, "logprobs")
	return true
}

func (a *dsmlAdapter) cleanItem(item dsmlObject) bool {
	if item["type"] == "function_call" {
		a.native = true
	}
	parts, _ := item["content"].([]any)
	changed := false
	for _, v := range parts {
		part, _ := v.(dsmlObject)
		changed = a.cleanPart(part) || changed
	}
	return changed
}

func (a *dsmlAdapter) cleanResponse(response dsmlObject, completed bool) bool {
	output, _ := response["output"].([]any)
	a.nextOutput = max(a.nextOutput, len(output))
	changed := false
	for _, v := range output {
		item, _ := v.(dsmlObject)
		changed = a.cleanItem(item) || changed
	}
	if completed && !a.native && len(a.calls) > 0 && response != nil {
		for _, call := range a.calls {
			output = append(output, call)
		}
		response["output"] = output
		changed = true
	}
	return changed
}

func (a *dsmlAdapter) response(body []byte) []byte {
	data, _ := a.responseLimited(body, 0)
	return data
}

func (a *dsmlAdapter) mayRewrite(body []byte) bool {
	if a == nil {
		return false
	}
	hasBar := bytes.Contains(body, []byte("｜")) || containsFoldASCII(body, `\uff5c`)
	if !hasBar {
		return false
	}
	return bytes.Contains(body, []byte("DSML")) ||
		containsFoldASCII(body, `\u0044`) ||
		containsFoldASCII(body, `\u0053`) ||
		containsFoldASCII(body, `\u004d`) ||
		containsFoldASCII(body, `\u004c`)
}

func containsFoldASCII(body []byte, lowerNeedle string) bool {
	n := len(lowerNeedle)
	for i := 0; i+n <= len(body); i++ {
		if body[i] != lowerNeedle[0] {
			continue
		}
		match := true
		for j := 1; j < n; j++ {
			c := body[i+j]
			if c >= 'A' && c <= 'Z' {
				c += 'a' - 'A'
			}
			if c != lowerNeedle[j] {
				match = false
				break
			}
		}
		if match {
			return true
		}
	}
	return false
}

// responseLimited 返回清理后的响应体，并把改写后的字节数限制在上限内。
func (a *dsmlAdapter) responseLimited(body []byte, maxBytes int64) ([]byte, error) {
	if !a.mayRewrite(body) {
		return body, nil
	}
	obj, _ := decodeDSMLJSON(string(body)).(dsmlObject)
	if !a.cleanResponse(obj, obj["status"] == "completed" || obj["status"] == nil) {
		return body, nil
	}
	data, err := marshalDSMLJSON(obj)
	if err != nil {
		return body, nil
	}
	if maxBytes > 0 && int64(len(data)) > maxBytes {
		return nil, errResponseTooLarge
	}
	return data, nil
}

// marshalDSMLJSON 保留正文里的普通小于号等字符，不按 HTML 规则转义。
func marshalDSMLJSON(value any) ([]byte, error) {
	var buf bytes.Buffer
	encoder := json.NewEncoder(&buf)
	encoder.SetEscapeHTML(false)
	if err := encoder.Encode(value); err != nil {
		return nil, err
	}
	return bytes.TrimSuffix(buf.Bytes(), []byte("\n")), nil
}
