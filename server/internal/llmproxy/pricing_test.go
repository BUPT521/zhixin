package llmproxy

import (
	"encoding/json"
	"github.com/BUPT521/zhixin/server/internal/api"
	"testing"
)

func TestDeliveryBillingIndependentOfSupplierAndStreamBoundaries(t *testing.T) {
	rates := &pricedTask{prices: api.UserTariff{InputPoints: 500, OutputPoints: 1000, EmbeddingPoints: 50, PdfPagePoints: 1}}
	var text, stream, grade, query delivery
	text.addText("abc中文")
	for _, chunk := range []string{"a", "bc", "中", "文"} {
		stream.forwarded([]byte(`data: {"type":"response.output_text.delta","delta":"` + chunk + `"}` + "\n\n"))
	}
	stream.forwarded([]byte(`data: {"type":"response.completed","response":{"output":[{"type":"message","content":[{"type":"output_text","text":"abc中文"}]}]}}` + "\n\n"))
	if text != stream || stream.units() != 3 {
		t.Fatalf("stream=%+v text=%+v", stream, text)
	}
	grade.function("grade_attempt", `{"model_result":"correct"}`)
	query.function("search_sources", `{"query":"练习"}`)
	for _, tc := range []struct {
		name, purpose string
		result        attemptResult
		state         string
		want          int64
	}{
		{"missing usage", "chat", attemptResult{success: true, delivered: text}, "success", 106},
		{"cached and hidden output", "chat", attemptResult{success: true, delivered: stream, usage: Usage{Input: 900, Cached: 890, Output: 2000}}, "success", 106},
		{"discarded", "chat", attemptResult{usage: Usage{Input: 900, Output: 2000}}, "failed", 0},
		{"interruption", "chat", attemptResult{delivered: stream}, "interrupted", 0},
		{"stop", "chat", attemptResult{userStopped: true, clientCanceled: true, delivered: stream}, "canceled", 106},
		{"no decision", "grade", attemptResult{success: true, delivered: text}, "failed", 0},
		{"valid grade", "grade", attemptResult{success: true, delivered: grade}, "success", 100 + 2*grade.units()},
		{"read tool", "chat", attemptResult{success: true, delivered: query}, "step", 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			state, got := billDelivery(KindChat, Accounting{Purpose: tc.purpose}, false, Usage{Input: 100}, tc.result, rates)
			if state != tc.state || got != tc.want {
				t.Fatalf("%s %d, want %s %d", state, got, tc.state, tc.want)
			}
		})
	}
	if n := customerUnits(rates.prices, KindEmbedding, 100, 10000); n != 10 || pageUnits(rates.prices) != 2000 {
		t.Fatalf("embedding=%d pdf=%d", n, pageUnits(rates.prices))
	}
}

func TestGradeRequiresStructuredTool(t *testing.T) {
	if hasGradeTool(nil) || hasGradeTool([]byte(`[{"type":"function","name":"other","description":"grade_attempt"}]`)) || !hasGradeTool([]byte(`[{"type":"function","name":"grade_attempt"}]`)) {
		t.Fatal("incorrect grade capability")
	}
}

func TestStringInputUsesVisibleTextUnits(t *testing.T) {
	if n := estimateChatInput(map[string]json.RawMessage{"input": json.RawMessage(`"abc中文"`)}); n != 35 {
		t.Fatalf("string input units=%d", n)
	}
}
