package llmproxy

import (
	"context"
	"encoding/json"
	"maps"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/BUPT521/zhixin/server/internal/auth"
)

// delivery tracks the content forwarded after protocol adaptation. Counts are
// independent of SSE chunk boundaries and provider-specific reasoning tokens.
type delivery struct {
	ascii, other, arguments int64
	text, query, tool       bool
	standard, refused       bool
	skipGrade               bool
	calls                   map[int]deliveredCall
	callsOverflow           bool
}

type deliveredCall struct {
	id             string
	gradeArguments int64
}

func newDelivery(ctx context.Context) delivery {
	principal, _ := auth.PrincipalFrom(ctx)
	task, _ := ctx.Value(priceKey{}).(*pricedTask)
	return delivery{standard: principal.KeyID != "", skipGrade: task != nil && task.Purpose != "grade"}
}

// Dart String.trim treats the byte order mark as white space too.
func trimAppString(s string) string {
	return strings.TrimFunc(s, func(r rune) bool { return r == '\uFEFF' || unicode.IsSpace(r) })
}

func (d *delivery) addText(value string) {
	if (d.standard && strings.TrimSpace(value) != "") || (!d.standard && trimAppString(value) != "") {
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

// Keep this in sync with _gradeAttemptSchema in app/lib/ai/buddy_tools.dart.
// A valid result alone is insufficient: the app rejects the entire call when
// an optional field is invalid, then asks for a correction in the same task.
func validGradeArguments(args string) bool {
	var fields map[string]json.RawMessage
	if json.Unmarshal([]byte(args), &fields) != nil {
		return false
	}
	switch decodeString(fields["model_result"]) {
	case "correct", "partial", "wrong", "uncertain":
	default:
		return false
	}
	for key, raw := range fields {
		switch key {
		case "model_result":
			continue
		case "model_basis", "first_error_point":
			var value string
			if json.Unmarshal(raw, &value) != nil ||
				(key == "model_basis" && utf8.RuneCountInString(trimAppString(value)) > 120) {
				return false
			}
		case "error_line":
			var line *int64
			if json.Unmarshal(raw, &line) != nil || (line != nil && *line < 1) {
				return false
			}
		case "suggested_mastery":
			if string(raw) == "null" {
				continue
			}
			switch decodeString(raw) {
			case "unmastered", "vague", "basic", "mastered":
			default:
				return false
			}
		case "suggested_tags":
			var tags []string
			if json.Unmarshal(raw, &tags) != nil || len(tags) > 5 {
				return false
			}
			for _, tag := range tags {
				if trimAppString(tag) == "" {
					return false
				}
			}
		default:
			return false
		}
	}
	return true
}

func (d *delivery) recordCall(name, args, id string, index *int) {
	d.recordCallWithStatus(name, args, id, "", index)
}

func (d *delivery) recordCallWithStatus(name, args, id, status string, index *int) {
	if !d.standard {
		name = trimAppString(name)
	}
	if name == "" {
		return
	}
	var size int64
	zeroArgComplete := d.standard && args == "" && status != "incomplete" && status != "in_progress"
	if json.Valid([]byte(args)) || zeroArgComplete {
		d.tool = true
		size = estimateLlmTextTokens(name)
		if args != "" {
			size += estimateLlmTextTokens(args)
		}
		d.arguments += size
	}
	if d.standard {
		return
	}
	// The app returns a query error to the model even for malformed JSON.
	switch name {
	case "get_attempts", "read_material_page", "search_sources", "search_memories":
		d.query = true
	}
	if d.skipGrade {
		return
	}
	// A conflicting ID can invalidate a later grade. Keep only bounded
	// metadata, never the argument text. Unverifiable grades are not billed.
	if d.callsOverflow || len(id) > 512 || len(d.calls) >= 128 {
		d.callsOverflow = true
		return
	}
	if d.calls == nil {
		d.calls = make(map[int]deliveredCall)
	}
	pos := 0
	if index != nil {
		pos = *index
	} else {
		for {
			if _, used := d.calls[pos]; !used {
				break
			}
			pos++
		}
	}
	call := deliveredCall{id: id}
	if name == "grade_attempt" && size > 0 && validGradeArguments(args) {
		call.gradeArguments = size
	}
	d.calls[pos] = call
}

// The app processes calls in output order, which can differ from SSE finish
// order. An earlier invalid call still claims its nonempty ID for this step.
func (d delivery) firstGradeArguments() int64 {
	if d.callsOverflow {
		return 0
	}
	seen := make(map[string]bool)
	for _, pos := range slices.Sorted(maps.Keys(d.calls)) {
		call := d.calls[pos]
		if call.id != "" && seen[call.id] {
			continue
		}
		seen[call.id] = true
		if call.gradeArguments > 0 {
			return call.gradeArguments
		}
	}
	return 0
}

func (d *delivery) message(content json.RawMessage) (refused bool) {
	var parts []struct{ Type, Text, Refusal string }
	if json.Unmarshal(content, &parts) != nil {
		return false
	}
	for _, p := range parts {
		switch {
		case p.Type == "output_text" || (d.standard && p.Type == ""):
			d.addText(p.Text)
		case p.Type == "refusal":
			if d.standard {
				d.addText(p.Refusal)
			} else if p.Refusal != "" {
				refused = true
			}
		}
	}
	return refused
}

func (d *delivery) output(items []map[string]json.RawMessage) {
	var refused bool
	for index, item := range items {
		switch typ := decodeString(item["type"]); {
		case typ == "function_call":
			d.recordCallWithStatus(decodeString(item["name"]), decodeString(item["arguments"]), decodeString(item["call_id"]), decodeString(item["status"]), &index)
		case typ == "message" || (d.standard && typ == ""):
			if d.message(item["content"]) {
				refused = true
			}
		case !d.standard && typ == "refusal" && decodeString(item["refusal"]) != "":
			refused = true
		}
	}
	// Whole responses can contain a refusal next to usable output_text.
	d.refused = refused && d.ascii == 0 && d.other == 0
}

func (d *delivery) forwarded(block []byte) {
	var event struct {
		Type     string
		Delta    string
		Index    json.RawMessage `json:"output_index"`
		Item     map[string]json.RawMessage
		Response struct{ Output []map[string]json.RawMessage }
	}
	if json.Unmarshal(streamEventData(block), &event) != nil {
		return
	}
	switch event.Type {
	case "response.output_text.delta":
		d.addText(event.Delta)
	case "response.refusal.delta":
		if d.standard {
			d.addText(event.Delta)
		} else {
			d.refused = true
		}
	case "response.output_item.done":
		switch decodeString(event.Item["type"]) {
		case "function_call":
			var index *int
			if json.Unmarshal(event.Index, &index) != nil || index == nil {
				if json.Unmarshal(event.Item["output_index"], &index) != nil {
					index = nil
				}
			}
			d.recordCallWithStatus(decodeString(event.Item["name"]), decodeString(event.Item["arguments"]), decodeString(event.Item["call_id"]), decodeString(event.Item["status"]), index)
		case "message":
			// LlmStream only reads a complete message when it saw no text delta.
			if !d.standard && d.ascii == 0 && d.other == 0 {
				d.message(event.Item["content"])
			}
		}
	case "response.completed", "response.incomplete":
		// For the app these events carry status, not new text or tool calls.
		if !d.standard {
			return
		}
		full := delivery{standard: true}
		full.output(event.Response.Output)
		if !d.text && full.text {
			d.text = true
			d.ascii = full.ascii
			d.other = full.other
		}
		if !d.tool && full.tool {
			d.tool = true
			d.query = full.query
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
			input, _ := billedInput(kind, est.Input, r.usage, r.estimated)
			return "success", customerUnits(prices.prices, kind, input, 0, 0, false)
		}
		return "failed", 0
	}
	if !standard {
		if d.refused {
			return "failed", 0
		}
		// The app discards all tool calls on truncation or a user stop.
		// Only a complete grade can end a grading task without answer text.
		var gradeArguments int64
		if r.outputLimited || r.userStopped {
			d.arguments, d.tool = 0, false
		} else if a.Purpose == "grade" {
			gradeArguments = d.firstGradeArguments()
		}
		switch {
		case gradeArguments > 0:
			d.arguments = gradeArguments
		case d.query:
			return "step", 0
		case a.Purpose == "grade":
			return "failed", 0
		case d.tool && !d.text:
			// An emit-only step without text still needs a follow-up request.
			return "step", 0
		}
	}
	if !d.text && !d.tool {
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
	input, cached := billedInput(kind, est.Input, r.usage, r.estimated)
	return outcome, customerUnits(prices.prices, kind, input, cached, d.units(), prices.peak)
}

// billedInput returns the input and cached-input tokens billed to the user.
// When upstream reports input tokens, billing uses min(est.Input, usage.Input)
// so estimator inflation is never charged (especially at the uncached rate on
// cached turns) while keeping est.Input as an upper bound against abnormal
// upstream reports. Partial embedding batches add unreported-chunk estimates
// before clamping to est.Input.
func billedInput(kind Kind, estInput int64, usage Usage, unreportedEst int64) (input, cached int64) {
	input = max(estInput, 0)
	if usage.Input <= 0 {
		return input, 0
	}
	reported := usage.Input
	if kind == KindEmbedding && unreportedEst > 0 {
		reported += unreportedEst
	}
	input = min(input, reported)
	if kind != KindEmbedding {
		cached = min(max(usage.Cached, 0), input)
	}
	return input, cached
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
