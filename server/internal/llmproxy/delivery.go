package llmproxy

import (
	"encoding/json"
	"strings"
)

// delivery tracks the content forwarded after protocol adaptation. Counts are
// independent of SSE chunk boundaries and provider-specific reasoning tokens.
type delivery struct {
	ascii, other, arguments  int64
	text, query, grade, tool bool
}

func (d *delivery) addText(value string) {
	if strings.TrimSpace(value) != "" {
		d.text = true
	}
	for _, r := range value {
		switch {
		case r < 128:
			d.ascii++
		case r > 0xffff:
			d.other += 2
		default:
			d.other++
		}
	}
}
func (d delivery) units() int64 { return (d.ascii+2)/3 + d.other + d.arguments }
func (d *delivery) function(name, args string) {
	if name == "" || !json.Valid([]byte(args)) {
		return
	}
	d.tool = true
	switch name {
	case "grade_attempt":
		var v struct {
			Result string `json:"model_result"`
		}
		if json.Unmarshal([]byte(args), &v) == nil {
			switch v.Result {
			case "correct", "partial", "wrong", "uncertain":
				d.grade = true
			}
		}
	case "get_attempts", "read_material_page", "search_sources", "search_memories":
		d.query = true
	}
	d.arguments += estimateLlmTextTokens(name) + estimateLlmTextTokens(args)
}
func (d *delivery) output(items []map[string]json.RawMessage) {
	for _, item := range items {
		if decodeString(item["type"]) == "function_call" {
			d.function(decodeString(item["name"]), decodeString(item["arguments"]))
			continue
		}
		if typ := decodeString(item["type"]); typ != "" && typ != "message" {
			continue
		}
		var parts []struct{ Type, Text, Refusal string }
		if json.Unmarshal(item["content"], &parts) == nil {
			for _, p := range parts {
				switch p.Type {
				case "output_text", "":
					d.addText(p.Text)
				case "refusal":
					d.addText(p.Refusal)
				}
			}
		}
	}
}
func (d *delivery) forwarded(block []byte) {
	var event struct {
		Type     string
		Delta    string
		Item     map[string]json.RawMessage
		Response struct{ Output []map[string]json.RawMessage }
	}
	if json.Unmarshal(streamEventData(block), &event) != nil {
		return
	}
	switch event.Type {
	case "response.output_text.delta", "response.refusal.delta":
		d.addText(event.Delta)
	case "response.output_item.done":
		if decodeString(event.Item["type"]) == "function_call" {
			d.function(decodeString(event.Item["name"]), decodeString(event.Item["arguments"]))
		}
	case "response.completed", "response.incomplete":
		var full delivery
		full.output(event.Response.Output)
		if !d.text && full.text {
			d.text = true
			d.ascii = full.ascii
			d.other = full.other
		}
		if !d.tool && full.tool {
			d.tool = true
			d.query = full.query
			d.grade = full.grade
			d.arguments = full.arguments
		}
	}
}

func billDelivery(kind Kind, a Accounting, standard bool, est Usage, r attemptResult, prices *pricedTask) (string, int64) {
	d := r.delivered
	switch {
	case r.notSent:
		return "failed", 0
	case !r.success && !r.outputLimited && !r.userStopped:
		if d.text || d.tool {
			return "interrupted", 0
		}
		if r.clientCanceled {
			return "canceled", 0
		}
		return "failed", 0
	case kind == KindEmbedding:
		if r.success {
			return "success", customerUnits(prices.prices, kind, est.Input, 0)
		}
		return "failed", 0
	case !standard && d.query && !d.grade:
		return "step", 0
	case !standard && a.Purpose == "grade" && !d.grade:
		return "failed", 0
	case !d.text && !d.tool:
		if r.clientCanceled {
			return "canceled", 0
		}
		return "failed", 0
	}
	outcome := "success"
	if r.userStopped {
		outcome = "canceled"
	} else if r.outputLimited {
		outcome = "truncated"
	}
	return outcome, customerUnits(prices.prices, kind, est.Input, d.units())
}

func hasGradeTool(raw json.RawMessage) bool {
	var tools []struct{ Type, Name string }
	if json.Unmarshal(raw, &tools) != nil {
		return false
	}
	for _, tool := range tools {
		if tool.Type == "function" && tool.Name == "grade_attempt" {
			return true
		}
	}
	return false
}
