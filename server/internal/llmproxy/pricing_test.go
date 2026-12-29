package llmproxy

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
)

func (d *delivery) function(name, args string) {
	d.recordCall(name, args, "", nil)
}

func peakMult(t time.Time) int64 {
	if isPeakTime(t, beijingZone) {
		return 2
	}
	return 1
}

func TestIsPeakTime(t *testing.T) {
	for _, tc := range []struct {
		ts   string
		want bool
	}{
		{"2026-12-29T08:59:59+08:00", false}, // 周二高峰前
		{"2026-12-29T09:00:00+08:00", true},  // 周二上午开始
		{"2026-12-29T11:59:59+08:00", true},  // 周二上午结束前
		{"2026-12-29T12:00:00+08:00", false}, // 午休空闲
		{"2026-12-29T13:59:59+08:00", false}, // 下午开始前
		{"2026-12-29T14:00:00+08:00", true},  // 周二下午开始
		{"2026-12-29T17:59:59+08:00", true},  // 周二下午结束前
		{"2026-12-29T18:00:00+08:00", false}, // 晚间空闲
		{"2026-12-26T10:00:00+08:00", false}, // 周六全天空闲
		{"2026-12-27T15:00:00+08:00", false}, // 周日全天空闲
	} {
		at, err := time.Parse(time.RFC3339, tc.ts)
		if err != nil {
			t.Fatal(err)
		}
		if got := isPeakTime(at, beijingZone); got != tc.want {
			t.Errorf("isPeakTime(%s) = %v, want %v", tc.ts, got, tc.want)
		}
	}
}

func TestDeliveryBillingIndependentOfSupplierAndStreamBoundaries(t *testing.T) {
	rates := &pricedTask{prices: defaultTariff()}
	peakRates := &pricedTask{prices: defaultTariff(), peak: true}
	var text, stream, grade, query delivery
	text.addText("abc中文")
	for _, chunk := range []string{"a", "bc", "中", "文"} {
		stream.forwarded([]byte(`data: {"type":"response.output_text.delta","delta":"` + chunk + `"}` + "\n\n"))
	}
	stream.forwarded([]byte(`data: {"type":"response.completed","response":{"output":[{"type":"message","content":[{"type":"output_text","text":"abc中文"}]}]}}` + "\n\n"))
	if !reflect.DeepEqual(text, stream) || stream.units() != 3 {
		t.Fatalf("stream=%+v text=%+v", stream, text)
	}
	grade.function("grade_attempt", `{"model_result":"correct"}`)
	query.function("search_sources", `{"query":"练习"}`)
	for _, tc := range []struct {
		name, purpose string
		result        attemptResult
		task          *pricedTask
		state         string
		want          int64
	}{
		{"missing usage", "chat", attemptResult{success: true, delivered: text}, rates, "success", 112},
		{"partial cached and hidden output", "chat", attemptResult{success: true, delivered: stream, usage: Usage{Input: 100, Cached: 50, Output: 2000}}, rates, "success", 63},
		{"cached clamped to estimate", "chat", attemptResult{success: true, delivered: stream, usage: Usage{Input: 900, Cached: 890, Output: 2000}}, rates, "success", 14},
		{"peak doubles chat rates", "chat", attemptResult{success: true, delivered: text}, peakRates, "success", 224},
		{"discarded", "chat", attemptResult{usage: Usage{Input: 900, Output: 2000}}, rates, "failed", 0},
		{"interruption", "chat", attemptResult{delivered: stream}, rates, "interrupted", 0},
		{"stop", "chat", attemptResult{userStopped: true, clientCanceled: true, delivered: stream}, rates, "canceled", 112},
		{"no decision", "grade", attemptResult{success: true, delivered: text}, rates, "failed", 0},
		{"valid grade", "grade", attemptResult{success: true, delivered: grade}, rates, "success", 100 + 4*grade.units()},
		{"read tool", "chat", attemptResult{success: true, delivered: query}, rates, "step", 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			state, got := billDelivery(KindChat, Accounting{Purpose: tc.purpose}, false, Usage{Input: 100}, tc.result, tc.task)
			if state != tc.state || got != tc.want {
				t.Fatalf("%s %d, want %s %d", state, got, tc.state, tc.want)
			}
		})
	}
	if n := customerUnits(rates.prices, KindEmbedding, 100, 0, 10000, true); n != 25 || pageUnits(rates.prices) != 50000 {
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

func TestGradeDeliveryMatchesAppSchema(t *testing.T) {
	for _, args := range []string{
		`{"model_result":"correct"}`,
		`{"model_result":"partial","error_line":1,"model_basis":"符号","first_error_point":"第一行","suggested_mastery":"basic","suggested_tags":["函数"]}`,
		`{"model_result":"uncertain","error_line":null,"model_basis":null,"first_error_point":null,"suggested_mastery":null,"suggested_tags":null}`,
		`{"model_result":"wrong","model_basis":" ` + strings.Repeat("𠀀", 120) + ` "}`,
	} {
		if !validGradeArguments(args) {
			t.Errorf("有效批改被拒绝 %s", args)
		}
	}
	for _, args := range []string{
		`{}`, `null`, `{"model_result":true}`, `{"model_result":"unknown"}`,
		`{"MODEL_RESULT":"correct"}`, `{"model_result":"correct","extra":null}`,
		`{"model_result":"correct","error_line":0}`,
		`{"model_result":"correct","error_line":1.5}`,
		`{"model_result":"correct","model_basis":"` + strings.Repeat("字", 121) + `"}`,
		`{"model_result":"correct","model_basis":false}`,
		`{"model_result":"correct","first_error_point":1}`,
		`{"model_result":"correct","suggested_mastery":"unrated"}`,
		`{"model_result":"correct","suggested_tags":[" "]}`,
		`{"model_result":"correct","suggested_tags":["\ufeff"]}`,
		`{"model_result":"correct","suggested_tags":[null]}`,
		`{"model_result":"correct","suggested_tags":"函数"}`,
		`{"model_result":"correct","suggested_tags":["a","b","c","d","e","f"]}`,
	} {
		var d delivery
		d.function("grade_attempt", args)
		if d.firstGradeArguments() > 0 {
			t.Errorf("客户端会拒绝的批改不能结算 %s", args)
		}
	}
}

func TestDeliveryMatchesAppStream(t *testing.T) {
	delta := sseEvent(`{"type":"response.output_text.delta","delta":"答"}`)
	message := sseEvent(`{"type":"response.output_item.done","item":{"type":"message","content":[{"type":"output_text","text":"答"}]}}`)
	staged := sseEvent(`{"type":"response.output_item.done","item":{"type":"function_call","name":"propose_questions","arguments":"{}"}}`)
	probe := sseEvent(`{"type":"response.output_item.done","item":{"type":"function_call","name":"submit_probe","arguments":"{\"ok\":true}"}}`)
	brokenQuery := sseEvent(`{"type":"response.output_item.done","item":{"type":"function_call","name":"search_sources","arguments":"{"}}`)
	refusal := sseEvent(`{"type":"response.refusal.delta","delta":"拒"}`)
	summary := sseEvent(`{"type":"response.completed","response":{"output":[{"type":"message","content":[{"type":"output_text","text":"汇总"}]}]}}`)
	complete := sseEvent(`{"type":"response.completed"}`)
	limited := sseEvent(`{"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"}}}`)
	failed := sseEvent(`{"type":"response.failed"}`)
	for _, tc := range []struct {
		name, stream, state string
		want                int64
		personal            bool
	}{
		{"message without deltas", message + complete, "success", 104, false},
		{"no duplicate body", delta + message + summary, "success", 104, false},
		{"missing delivered text", staged + summary, "step", 0, false},
		{"tool-only probe", probe + complete, "step", 0, false},
		{"query correction", delta + brokenQuery + complete, "step", 0, false},
		{"refusal", refusal + complete, "failed", 0, false},
		{"refusal after text", delta + refusal + complete, "failed", 0, false},
		{"failure after text", delta + failed, "interrupted", 0, false},
		{"truncated message", message + limited, "truncated", 104, false},
		{"personal API refusal", refusal + complete, "success", 104, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			principal := auth.Principal{UserID: "synthetic"}
			if tc.personal {
				principal.KeyID = "synthetic-key"
			}
			ctx := auth.WithPrincipal(t.Context(), principal)
			ctx = context.WithValue(ctx, priceKey{}, &pricedTask{Accounting: Accounting{Purpose: "chat"}})
			result, end, _, writeFailed := (&Proxy{}).copyStreamContext(ctx, httptest.NewRecorder(), strings.NewReader(tc.stream), nil, time.Time{})
			if result.delivered.calls != nil {
				t.Fatal("聊天无需记录批改调用顺序")
			}
			if writeFailed {
				t.Fatal("模拟流写入失败")
			}
			result.outputLimited = end == responseOutputLimit
			rates := &pricedTask{prices: defaultTariff()}
			state, units := billDelivery(KindChat, Accounting{Purpose: "chat"}, tc.personal, Usage{Input: 100}, result, rates)
			if state != tc.state || units != tc.want {
				t.Errorf("得到 %s，用户 %d，预期 %s，用户 %d", state, units, tc.state, tc.want)
			}
		})
	}
}

func TestDeliveryMatchesAppResponse(t *testing.T) {
	for _, tc := range []struct {
		name, items, purpose, state string
		want                        int64
	}{
		{"refusal", `[{"type":"message","content":[{"type":"refusal","refusal":"拒"}]}]`, "chat", "failed", 0},
		{"refusal voids grade", `[{"type":"message","content":[{"type":"refusal","refusal":"拒"}]},{"type":"function_call","name":"grade_attempt","arguments":"{\"model_result\":\"correct\"}"}]`, "grade", "failed", 0},
		{"conflicting grade id", `[{"type":"function_call","call_id":"same","name":"grade_attempt","arguments":"{"},{"type":"function_call","call_id":"same","name":"grade_attempt","arguments":"{\"model_result\":\"correct\"}"}]`, "grade", "failed", 0},
		{"only valid text", `[{"type":"message","content":[{"type":"refusal","refusal":"拒"},{"type":"output_text","text":"答"},{"text":"未标类型"}]}]`, "chat", "success", 104},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var items []map[string]json.RawMessage
			if err := json.Unmarshal([]byte(tc.items), &items); err != nil {
				t.Fatal(err)
			}
			var d delivery
			d.output(items)
			rates := &pricedTask{prices: defaultTariff()}
			state, units := billDelivery(KindChat, Accounting{Purpose: tc.purpose}, false, Usage{Input: 100}, attemptResult{success: true, delivered: d}, rates)
			if state != tc.state || units != tc.want {
				t.Errorf("得到 %s，用户 %d，预期 %s，用户 %d", state, units, tc.state, tc.want)
			}
		})
	}
}

func TestDeliveryGradeUsesOutputOrder(t *testing.T) {
	later := []byte(sseEvent(`{"type":"response.output_item.done","output_index":2,"item":{"type":"function_call","call_id":"same","name":"grade_attempt","arguments":"{\"model_result\":\"correct\"}"}}`))
	priorInvalid := []byte(sseEvent(`{"type":"response.output_item.done","output_index":1,"item":{"type":"function_call","call_id":"same","name":"grade_attempt","arguments":"{}"}}`))
	first := []byte(sseEvent(`{"type":"response.output_item.done","item":{"output_index":0,"type":"function_call","call_id":"other","name":"grade_attempt","arguments":"{\"model_result\":\"partial\",\"error_line\":1}"}}`))
	ctx := context.WithValue(t.Context(), priceKey{}, &pricedTask{Accounting: Accounting{Purpose: "grade"}})
	d := newDelivery(ctx)
	d.forwarded(later)
	d.forwarded(priorInvalid)
	if d.firstGradeArguments() != 0 {
		t.Fatal("调用编号冲突，先完成也不能计入")
	}
	d.forwarded(first)
	want := estimateLlmTextTokens("grade_attempt") + estimateLlmTextTokens(`{"model_result":"partial","error_line":1}`)
	if d.firstGradeArguments() != want {
		t.Fatal("应按调用序号接受第一项有效批改")
	}
	for i := 3; i < 130; i++ {
		d.recordCall("grade_attempt", "{}", "", &i)
	}
	if len(d.calls) > 128 || d.firstGradeArguments() != 0 {
		t.Fatal("无法核对完整顺序时不能按有效批改结算")
	}
}

type deliveryQuota struct {
	stubPDFQuota
	receipt Accounting
}

func (q *deliveryQuota) Settle(ctx context.Context, _, _ string, _ Kind, _ string, _, actual int64, _ Usage, _ SettleAttempt) error {
	q.settled = actual
	q.receipt, _ = AccountingFrom(ctx)
	return nil
}

func TestDeliveryToolsOnlyBillCompletedAppResults(t *testing.T) {
	const valid = `{"model_result":"correct"}`
	var grade, invalid, staged, streamed, summaryOnly, withText, mixed delivery
	grade.function("grade_attempt", valid)
	invalid.addText("请核对")
	invalid.function("grade_attempt", `{"model_result":"correct","error_line":0}`)
	staged.function("propose_questions", `{"items":["写出条件"]}`)
	withText = staged
	withText.addText("请核对")
	mixed.function("grade_attempt", valid)
	mixed.function("grade_attempt", valid)
	mixed.function("search_sources", `{"query":"约分"}`)
	terminal := []byte(`data: {"type":"response.completed","response":{"output":[{"type":"function_call","name":"grade_attempt","arguments":"{\"model_result\":\"correct\"}"}]}}` + "\n\n")
	streamed.forwarded([]byte(`data: {"type":"response.output_item.done","item":{"type":"function_call","name":"grade_attempt","arguments":"{\"model_result\":\"correct\"}"}}` + "\n\n"))
	streamed.forwarded(terminal)
	summaryOnly.addText("草稿")
	summaryOnly.forwarded(terminal)
	for _, tc := range []struct {
		name, purpose string
		result        attemptResult
		personal      bool
		state         string
		units         int64
	}{
		{"invalid grade", "grade", attemptResult{success: true, delivered: invalid}, false, "failed", 0},
		{"incomplete grade", "grade", attemptResult{outputLimited: true, delivered: grade}, false, "failed", 0},
		{"stopped grade", "grade", attemptResult{clientCanceled: true, userStopped: true, delivered: grade}, false, "failed", 0},
		{"missing item", "grade", attemptResult{success: true, delivered: summaryOnly}, false, "failed", 0},
		{"streamed grade", "grade", attemptResult{success: true, delivered: streamed}, false, "success", 100 + 4*grade.units()},
		{"only first accepted grade", "grade", attemptResult{success: true, delivered: mixed}, false, "success", 100 + 4*grade.units()},
		{"staged without text", "chat", attemptResult{success: true, delivered: staged}, false, "step", 0},
		{"staged with text", "chat", attemptResult{success: true, delivered: withText}, false, "success", 100 + 4*withText.units()},
		{"discarded staged arguments", "chat", attemptResult{outputLimited: true, delivered: withText}, false, "truncated", 112},
		{"personal function", "chat", attemptResult{success: true, delivered: staged}, true, "success", 100 + 4*staged.units()},
	} {
		t.Run(tc.name, func(t *testing.T) {
			q := &deliveryQuota{}
			p := newUnitPDFProxy(baseConfig(), q)
			p.now = func() time.Time { return time.Date(2026, 12, 29, 20, 0, 0, 0, beijingZone) }
			r := httptest.NewRequest(http.MethodPost, "/v1/llm/responses", nil)
			principal := auth.Principal{UserID: "synthetic"}
			if tc.personal {
				principal.KeyID = "synthetic-key"
			}
			r = r.WithContext(auth.WithPrincipal(r.Context(), principal))
			r, day, ok := p.priceRequest(httptest.NewRecorder(), r, "test", tc.purpose, nil, false)
			if !ok {
				t.Fatal("准备测试价目失败")
			}
			price := ptr64(1_000_000)
			route := liveRoute{Route: Route{InputPrice: price, CachedInputPrice: price, OutputPrice: price}}
			model := &liveModel{ModelRecord: ModelRecord{Kind: KindChat}}
			finish, err := p.budget(r, principal.UserID, day, model)(route, Usage{Input: 100}, true)
			if err != nil {
				t.Fatal(err)
			}
			result := tc.result
			result.usage = Usage{Input: 240, Output: 60}
			finish(result)
			if q.receipt.Outcome != tc.state || q.settled != tc.units || q.receipt.ProviderActual != 300 {
				t.Errorf("得到 %s，用户 %d，采购 %d，预期 %s，用户 %d，采购 300", q.receipt.Outcome, q.settled, q.receipt.ProviderActual, tc.state, tc.units)
			}
		})
	}
}

func TestOpenGateZeroArgFunctionCallBilling(t *testing.T) {
	rates := &pricedTask{prices: defaultTariff()}
	for _, tc := range []struct {
		name     string
		standard bool
		status   string
		state    string
		want     int64
	}{
		{"open completed", true, "completed", "success", 100 + 4*estimateLlmTextTokens("get_time")},
		{"open empty status", true, "", "success", 100 + 4*estimateLlmTextTokens("get_time")},
		{"open incomplete", true, "incomplete", "failed", 0},
		{"open in_progress", true, "in_progress", "failed", 0},
		{"app completed unchanged", false, "completed", "failed", 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			d := delivery{standard: tc.standard}
			d.forwarded([]byte(sseEvent(`{"type":"response.output_item.done","item":{"type":"function_call","name":"get_time","call_id":"c1","status":"` + tc.status + `","arguments":""}}`)))
			state, units := billDelivery(KindChat, Accounting{Purpose: "chat"}, tc.standard, Usage{Input: 100}, attemptResult{success: true, delivered: d}, rates)
			if state != tc.state || units != tc.want {
				t.Fatalf("got (%s, %d), want (%s, %d)", state, units, tc.state, tc.want)
			}
		})
	}
}

func TestBilledInputCapsAtEstimateAndEliminatesOverestimation(t *testing.T) {
	rates := &pricedTask{prices: defaultTariff()}
	var reply delivery
	reply.addText(strings.Repeat("答", 110))
	cases := []struct {
		name      string
		kind      Kind
		estInput  int64
		usage     Usage
		unrepEst  int64
		wantUnits int64
	}{
		{
			name:     "prod chat overestimation eliminated",
			kind:     KindChat,
			estInput: 21698,
			usage:    Usage{Input: 15265, Cached: 4736, Output: 318},
			// miss=10529, cached=4736*0.02=94.72->95, out=110*4=440 => 11064
			wantUnits: 11064,
		},
		{
			name:     "high cache hit chat avoids uncached inflation",
			kind:     KindChat,
			estInput: 21698,
			usage:    Usage{Input: 15265, Cached: 13738, Output: 318},
			// miss=1527, cached=13738*0.02=274.76->275, out=440 => 2242
			wantUnits: 2242,
		},
		{
			name:     "chat upstream inflation capped by estimate",
			kind:     KindChat,
			estInput: 100,
			usage:    Usage{Input: 900, Cached: 50, Output: 10},
			// input clamped to 100, miss=50, cached=50*0.02=1, out=440 => 491
			wantUnits: 491,
		},
		{
			name:     "chat bogus cached clamped to billed input",
			kind:     KindChat,
			estInput: 100,
			usage:    Usage{Input: 80, Cached: 200, Output: 10},
			// input=80, cached=80*0.02=1.6->2, out=440 => 442
			wantUnits: 442,
		},
		{
			name:     "chat missing usage falls back to estimate",
			kind:     KindChat,
			estInput: 100,
			usage:    Usage{},
			// input=100, cached=0, out=440 => 540
			wantUnits: 540,
		},
		{
			name:     "embedding uses smaller reported input",
			kind:     KindEmbedding,
			estInput: 1350,
			usage:    Usage{Input: 1000},
			// 1000 * 25 / 100 = 250
			wantUnits: 250,
		},
		{
			name:     "embedding partial batch adds unreported estimate then caps",
			kind:     KindEmbedding,
			estInput: 1000,
			usage:    Usage{Input: 400},
			unrepEst: 450,
			// reported+est=850 <= 1000 => 850 * 0.25 = 212.5 -> 213
			wantUnits: 213,
		},
		{
			name:     "embedding partial batch capped at estimate",
			kind:     KindEmbedding,
			estInput: 1000,
			usage:    Usage{Input: 700},
			unrepEst: 500,
			// 1200 clamped to 1000 => 250
			wantUnits: 250,
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			res := attemptResult{success: true, usage: tc.usage, estimated: tc.unrepEst}
			if tc.kind == KindChat {
				res.delivered = reply
			}
			state, got := billDelivery(tc.kind, Accounting{Purpose: "chat"}, true, Usage{Input: tc.estInput}, res, rates)
			if state != "success" || got != tc.wantUnits {
				t.Fatalf("got (%s, %d), want (success, %d)", state, got, tc.wantUnits)
			}
		})
	}
}
