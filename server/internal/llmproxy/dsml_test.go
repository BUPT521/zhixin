package llmproxy

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/testutil"
)

const (
	dsmlTools    = "[{\"type\":\"function\",\"name\":\"search\"}]"
	invokeSearch = dsmlOpen + " invoke name=\"search\">"
	endSearch    = dsmlClose + " invoke>"
	queryParam   = dsmlOpen + " parameter name=\"query\">内部参数" + dsmlClose + " parameter>"
	searchBlock  = invokeSearch + queryParam + endSearch
)

func testDSML(choice string) *dsmlAdapter {
	fields := map[string]json.RawMessage{"tools": []byte(dsmlTools), "tool_choice": []byte(choice)}
	return newDSMLAdapter(liveRoute{Provider: &liveProvider{ProviderRecord: ProviderRecord{BaseURL: "https://api.deepseek.com/v1"}}}, fields)
}

func TestDSMLSplit(t *testing.T) {
	for _, wrapper := range []string{"", "calls", "function_calls", "tool_calls"} {
		block := searchBlock
		if wrapper != "" {
			block = dsmlOpen + wrapper + ">" + block + dsmlClose + wrapper + ">"
		}
		raw := "前" + block + "中" + block + "后"
		for i := range raw {
			a := testDSML("\"auto\"")
			var s dsmlText
			first := s.feed(a, raw[:i], false)
			got := first + s.feed(a, raw[i:], true)
			if got != "前中后" || len(a.calls) != 1 || a.calls[0]["arguments"] != "{\"query\":\"内部参数\"}" {
				t.Fatalf("%s at %d: %q %+v", wrapper, i, got, a.calls)
			}
		}
	}
	var s dsmlText
	a := testDSML("")
	want := []string{"x ", "", "< 2", " ", "<x>"}
	for i, part := range []string{"x ", "<", " 2", " <", "x>"} {
		if got := s.feed(a, part, false); got != want[i] {
			t.Fatalf("step %d: %q, want %q", i, got, want[i])
		}
	}
	if len(a.calls) != 0 {
		t.Fatal(a.calls)
	}
}

func TestDSMLArguments(t *testing.T) {
	nested := dsmlOpen + " parameter name=\"input\" string=\"false\">[{\"type\":\"input_text\",\"text\":\"{\\\"limit\\\":9007199254740993}\"}]" + dsmlClose + " parameter>"
	typed := dsmlOpen + "parameter name=\"active\" string=\"false\">true" + dsmlClose + "parameter>"
	a := testDSML("{\"type\":\"function\",\"name\":\"search\"}")
	new(dsmlText).feed(a, invokeSearch+nested+typed+endSearch+searchBlock, true)
	if len(a.calls) != 2 || a.calls[0]["arguments"] != "{\"active\":true,\"limit\":9007199254740993}" || a.calls[0]["call_id"] == a.calls[1]["call_id"] {
		t.Fatal(a.calls)
	}
	for _, tc := range []struct{ choice, block string }{
		{"\"none\"", searchBlock},
		{"{\"type\":\"function\",\"name\":\"other\"}", searchBlock},
		{"", strings.Replace(searchBlock, "search", "other", 1)},
		{"", invokeSearch + queryParam},
		{"", dsmlOpen + "calls>" + searchBlock},
		{"", invokeSearch + queryParam + queryParam + endSearch},
		{"", invokeSearch + strings.Replace(typed, "true", "broken", 1) + endSearch},
		{"", strings.Replace(searchBlock, "内部参数", strings.Repeat("x", maxDSMLBytes), 1)},
	} {
		a := testDSML(tc.choice)
		if got := new(dsmlText).feed(a, "前"+tc.block, true); got != "前" || len(a.calls) != 0 {
			t.Fatalf("got %q calls=%v", got, a.calls)
		}
	}
}

func TestDSMLBareMarkerAndUnknownTag(t *testing.T) {
	for _, tc := range []struct{ raw, want string }{
		{"前a｜DSML｜b后", "前ab后"},
		{"前<｜DSML｜bogus>中</｜DSML｜bogus>后", "前中后"},
	} {
		for i := range tc.raw {
			a := testDSML("")
			var s dsmlText
			got := s.feed(a, tc.raw[:i], false) + s.feed(a, tc.raw[i:], true)
			if got != tc.want || len(a.calls) != 0 {
				t.Fatalf("%q at %d: got %q, calls %v", tc.raw, i, got, a.calls)
			}
		}
	}

	a := testDSML("")
	body, _ := json.Marshal(dsmlObject{"status": "completed", "output": []any{dsmlMessage("a｜DSML｜b")}})
	got := a.response(body)
	if !bytes.Contains(got, []byte(`"text":"ab"`)) || bytes.Contains(got, []byte("DSML")) {
		t.Fatalf("bare marker not removed: %s", got)
	}
}

func TestDSMLResponseLimitAndNoHTMLEscaping(t *testing.T) {
	a := testDSML("")
	text := "前" + strings.Repeat("<", 100) + "中｜DSML｜后"
	body, _ := json.Marshal(dsmlObject{"status": "completed", "output": []any{dsmlMessage(text)}})
	got := a.response(body)
	if !bytes.Contains(got, []byte(strings.Repeat("<", 100))) || bytes.Contains(got, []byte(`\u003c`)) {
		t.Fatalf("text was HTML-escaped or lost: %s", got)
	}
	if _, err := a.responseLimited(body, int64(len(got)-1)); !errors.Is(err, errResponseTooLarge) {
		t.Fatalf("want errResponseTooLarge, got %v", err)
	}
	if out, err := a.responseLimited(body, int64(len(got))); err != nil || !bytes.Equal(out, got) {
		t.Fatalf("exact limit should pass: %v", err)
	}
}

func TestDSMLStreamIgnoresTrailingEvents(t *testing.T) {
	a := testDSML("")
	var progress streamProgress
	seq := 0
	send := func(event dsmlObject) [][]byte {
		event["sequence_number"] = seq
		seq++
		block := dsmlEvent(event)
		data := streamEventData(block)
		parseStreamData(data, &progress)
		lines, _, err := a.event(block, data, &progress)
		if err != nil {
			t.Fatal(err)
		}
		return lines
	}
	delta := send(dsmlObject{"type": "response.output_text.delta", "output_index": 0, "delta": searchBlock})
	completed := send(dsmlObject{
		"type": "response.completed",
		"response": dsmlObject{
			"status": "completed", "usage": dsmlObject{"total_tokens": 120},
			"output": []any{dsmlMessage(searchBlock)},
		},
	})
	all := append(delta, completed...)
	if len(all) != 6 {
		t.Fatalf("want 1 delta and 4 synthesized call events plus completed, got %d", len(all))
	}
	for i, line := range all {
		obj, ok := decodeDSMLJSON(string(streamEventData(line))).(dsmlObject)
		if !ok || dsmlIndex(obj["sequence_number"]) != i {
			t.Fatalf("sequence at %d: %s", i, streamEventData(line))
		}
	}
	if bytes.Contains(bytes.Join(all, nil), []byte("DSML")) {
		t.Fatal("DSML leaked in renumbered events")
	}
	if lines := send(dsmlObject{
		"type":     "response.completed",
		"response": dsmlObject{"status": "completed", "output": []any{dsmlMessage(searchBlock)}},
	}); len(lines) != 0 {
		t.Fatalf("duplicate terminal must be ignored, got %q", lines)
	}
	if lines := send(dsmlObject{"type": "response.output_text.delta", "output_index": 0, "delta": searchBlock}); len(lines) != 0 {
		t.Fatalf("events after terminal must be ignored, got %q", lines)
	}
	done := []byte("data: [DONE]\n\n")
	doneData := streamEventData(done)
	parseStreamData(doneData, &progress)
	lines, _, err := a.event(done, doneData, &progress)
	if err != nil || len(lines) != 1 || !bytes.Equal(lines[0], done) {
		t.Fatalf("[DONE] should still pass through: %q %v", lines, err)
	}
}

func TestDSMLFlushCountsTailRunes(t *testing.T) {
	a := testDSML("")
	var progress streamProgress
	seq := 0
	send := func(event dsmlObject) ([][]byte, int) {
		event["sequence_number"] = seq
		seq++
		block := dsmlEvent(event)
		data := streamEventData(block)
		parseStreamData(data, &progress)
		lines, runes, err := a.event(block, data, &progress)
		if err != nil {
			t.Fatal(err)
		}
		return lines, runes
	}
	if _, runes := send(dsmlObject{"type": "response.output_text.delta", "output_index": 0, "delta": "x <"}); runes != 2 {
		t.Fatalf("delta runes = %d, want 2", runes)
	}
	lines, runes := send(dsmlObject{"type": "response.completed", "response": dsmlObject{"status": "completed"}})
	if runes != 1 || len(lines) != 2 {
		t.Fatalf("terminal flush runes = %d, lines = %d", runes, len(lines))
	}
	tail, _ := decodeDSMLJSON(string(streamEventData(lines[0]))).(dsmlObject)
	if tail["delta"] != "<" {
		t.Fatalf("tail = %v", tail)
	}
}

func dsmlMessage(text string) dsmlObject {
	return dsmlObject{"type": "message", "content": []any{dsmlObject{"type": "output_text", "text": text}}}
}

func TestDSMLNativeAndIncomplete(t *testing.T) {
	for _, status := range []string{"completed", "incomplete", "failed"} {
		output := []any{dsmlMessage(searchBlock)}
		if status == "completed" {
			output = append(output, dsmlObject{"type": "function_call", "name": "search", "call_id": "native"})
		}
		body, _ := json.Marshal(dsmlObject{"status": status, "output": output})
		got := testDSML("").response(body)
		if bytes.Contains(got, []byte("DSML")) || bytes.Contains(got, []byte("fc_")) || (status == "completed" && !bytes.Contains(got, []byte("native"))) {
			t.Fatal(string(got))
		}
	}
	if a := newDSMLAdapter(liveRoute{Provider: &liveProvider{}, Route: Route{UpstreamModel: "other"}}, map[string]json.RawMessage{"tools": []byte(dsmlTools)}); a != nil {
		t.Fatal("unrelated route")
	}
}

func TestDSMLStreamTermination(t *testing.T) {
	for _, end := range []string{"response.failed", "error", "response.error", "response.incomplete", "response.completed", "[DONE]"} {
		t.Run(end, func(t *testing.T) {
			a := testDSML("")
			var progress streamProgress
			send := func(event dsmlObject) [][]byte {
				block := dsmlEvent(event)
				if event == nil {
					block = []byte("data: [DONE]\n\n")
				}
				data := streamEventData(block)
				parseStreamData(data, &progress)
				lines, _, err := a.event(block, data, &progress)
				if err != nil {
					t.Fatal(err)
				}
				return lines
			}
			delta := func(index int, text string) string {
				lines := send(dsmlObject{"type": "response.output_text.delta", "output_index": index, "delta": text})
				obj := decodeDSMLJSON(string(streamEventData(lines[0]))).(dsmlObject)
				return obj["delta"].(string)
			}
			if delta(0, "x <") != "x " || delta(1, invokeSearch) != "" ||
				delta(0, " 3 <") != "< 3 " || delta(1, queryParam+endSearch) != "" {
				t.Fatal("正文与工具调用相互干扰")
			}
			var terminal dsmlObject
			if end != "[DONE]" {
				terminal = dsmlObject{"type": end}
			}
			lines := send(terminal)
			tail := decodeDSMLJSON(string(streamEventData(lines[0]))).(dsmlObject)
			if tail["delta"] != "<" || dsmlIndex(tail["sequence_number"]) != 4 {
				t.Fatal(tail)
			}
			want := 2
			if end == "response.completed" || end == "[DONE]" {
				want += 4
				added := decodeDSMLJSON(string(streamEventData(lines[1]))).(dsmlObject)
				if dsmlIndex(added["output_index"]) != 2 {
					t.Fatal(added)
				}
			}
			if len(lines) != want || len(send(nil)) != 1 {
				t.Fatalf("unexpected events: %s", lines)
			}
		})
	}
}

func TestDSMLProxy(t *testing.T) {
	raw := "前" + searchBlock + "后"
	item := dsmlMessage(raw)
	response := dsmlObject{"id": "resp", "status": "completed", "output": []any{item}, "usage": dsmlObject{"total_tokens": 120}}
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var req struct{ Stream bool }
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			t.Error(err)
			return
		}
		if !req.Stream {
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(response)
			return
		}
		w.Header().Set("Content-Type", "text/event-stream")
		seq := 0
		emit := func(obj dsmlObject) {
			obj["sequence_number"] = seq
			seq++
			_, _ = w.Write(dsmlEvent(obj))
		}
		for _, ch := range raw {
			emit(dsmlObject{"type": "response.output_text.delta", "output_index": 0, "delta": string(ch)})
		}
		emit(dsmlObject{"type": "response.output_text.done", "text": raw})
		emit(dsmlObject{"type": "response.content_part.done", "part": item["content"].([]any)[0]})
		emit(dsmlObject{"type": "response.output_item.done", "item": item})
		emit(dsmlObject{"type": "response.completed", "response": response})
		fmt.Fprint(w, "data: [DONE]\n\n")
	}))
	defer upstream.Close()
	cfg := baseConfig()
	cfg.DailyMicroYuan = 65536
	env := newTestServer(t, cfg, func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "test")
		putModel(t, c, ModelRecord{Name: "chat", Kind: KindChat, Routes: []Route{{ProviderID: "up", UpstreamModel: "deepseek-flash", SupportsTools: true}}})
	})
	token := signIn(t, env.authSvc, "dsml@example.com")
	for _, stream := range []bool{false, true} {
		body, _ := json.Marshal(dsmlObject{"model": "chat", "input": []any{}, "tools": json.RawMessage(dsmlTools), "stream": stream})
		data := testutil.ReadBody(t, env.c.Do(http.MethodPost, "/v1/llm/responses", token, bytes.NewReader(body), nil))
		if bytes.Contains(data, []byte("DSML")) {
			t.Fatalf("marker leaked: %s", data)
		}
		if !stream {
			if !bytes.Contains(data, []byte("前后")) || bytes.Count(data, []byte("function_call")) != 1 || !bytes.Contains(data, []byte("内部参数")) {
				t.Fatal(string(data))
			}
			continue
		}
		rd := bufio.NewReader(bytes.NewReader(data))
		var text, callID string
		var kinds []string
		seq := 0
		for {
			block, err := readStreamEvent(rd)
			if err == io.EOF {
				break
			}
			if err != nil {
				t.Fatal(err)
			}
			payload := streamEventData(block)
			if len(payload) == 0 || string(payload) == "[DONE]" {
				continue
			}
			obj, ok := decodeDSMLJSON(string(payload)).(dsmlObject)
			if !ok || dsmlIndex(obj["sequence_number"]) != seq {
				t.Fatalf("seq %d: %s", seq, payload)
			}
			seq++
			kind := obj["type"].(string)
			if kind == "response.output_text.delta" {
				text += obj["delta"].(string)
				continue
			}
			kinds = append(kinds, kind)
			if kind == "response.output_item.done" && dsmlIndex(obj["output_index"]) == 1 {
				call := obj["item"].(dsmlObject)
				callID = call["call_id"].(string)
				if call["arguments"] != "{\"query\":\"内部参数\"}" {
					t.Fatal(call)
				}
			}
			if kind == "response.completed" && (callID == "" || !bytes.Contains(payload, []byte(callID)) || bytes.Count(payload, []byte("function_call")) != 1) {
				t.Fatal(string(payload))
			}
		}
		if text != "前后" || strings.Join(kinds, ",") != "response.output_text.done,response.content_part.done,response.output_item.done,response.output_item.added,response.function_call_arguments.delta,response.function_call_arguments.done,response.output_item.done,response.completed" {
			t.Fatalf("%q %v", text, kinds)
		}
	}
	var quota struct {
		Used int64 `json:"used_points"`
	}
	want := 186 * peakMult(env.proxy.now())
	if code := env.c.JSON(http.MethodGet, "/v1/llm/quota", token, nil, &quota); code != http.StatusOK || quota.Used != want {
		t.Fatalf("usage: %d %+v (want %d)", code, quota, want)
	}
}

// TestDSMLOpenGateUsesSameAdapter 确认开放门与应用门共用同一台上游适配层：DeepSeek
// 来源偶发的正文 DSML 工具标记在开放门同样由服务端解析为标准 function_call 输出项，
// 外部脚本直接拿到标准 Responses 形状（ADR-0156 决定 5）。
func TestDSMLOpenGateUsesSameAdapter(t *testing.T) {
	raw := "前" + searchBlock + "后"
	item := dsmlMessage(raw)
	response := dsmlObject{"id": "resp", "status": "completed", "output": []any{item}, "usage": dsmlObject{"total_tokens": 120}}
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(response)
	}))
	defer upstream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "test")
		putModel(t, c, ModelRecord{Name: "chat", Kind: KindChat, Routes: []Route{{ProviderID: "up", UpstreamModel: "deepseek-flash", SupportsTools: true}}})
	})
	_, apiKey := newOpenGateAccount(t, env, "dsml-open@example.com")
	body, err := json.Marshal(dsmlObject{"model": "chat", "input": []any{}, "tools": json.RawMessage(dsmlTools)})
	if err != nil {
		t.Fatal(err)
	}
	data := testutil.ReadBody(t, env.c.Do(http.MethodPost, "/v1/open/responses", apiKey, bytes.NewReader(body), nil))
	if bytes.Contains(data, []byte("DSML")) {
		t.Fatalf("标记不应出现在开放门的响应里：%s", data)
	}
	if !bytes.Contains(data, []byte("前后")) || bytes.Count(data, []byte("function_call")) != 1 ||
		!bytes.Contains(data, []byte("内部参数")) {
		t.Fatalf("开放门应拿到改写后的标准 function_call 输出项：%s", data)
	}
}

func TestDSMLMayRewriteAvoidsNormalUnicodeEscapes(t *testing.T) {
	a := testDSML("")
	for _, body := range []string{
		`{"text":"\u003c\u4e2d\u6587\u003e"}`,
		`{"text":"甲｜乙\u003c"}`,
		`{"text":"plain DSML without bar"}`,
	} {
		if a.mayRewrite([]byte(body)) {
			t.Fatalf("mayRewrite should be false for %s", body)
		}
	}
	for _, body := range []string{
		`{"text":"前｜DSML｜后"}`,
		`{"text":"\uff5cDSML\uff5c"}`,
		`{"text":"｜\u0044SML｜"}`,
		`{"text":"\uFF5C\u0044\u0053\u004d\u004c\uFF5C"}`,
	} {
		if !a.mayRewrite([]byte(body)) {
			t.Fatalf("mayRewrite should be true for %s", body)
		}
	}
}
