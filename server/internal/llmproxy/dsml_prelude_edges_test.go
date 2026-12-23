package llmproxy

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"strings"
	"testing"
	"testing/iotest"
	"time"
)

func TestPrefixedCloseInterruptsRead(t *testing.T) {
	reader, writer := io.Pipe()
	defer writer.Close()
	stream := &prefixed{head: bytes.NewReader([]byte("a")), body: reader}
	done := make(chan error, 1)
	go func() {
		_, err := io.Copy(io.Discard, stream)
		done <- err
	}()
	// 写入成功说明转发已经读完暂存内容，正在读上游。
	if _, err := writer.Write([]byte("b")); err != nil {
		t.Fatal(err)
	}
	if err := stream.Close(); err != nil {
		t.Fatal(err)
	}
	select {
	case err := <-done:
		if err != nil && !errors.Is(err, io.ErrClosedPipe) {
			t.Fatal(err)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("关闭响应体后转发仍在等待上游")
	}
	if err := stream.Close(); err != nil {
		t.Fatal(err)
	}
	if n, err := stream.Read(make([]byte, 1)); n != 0 || !errors.Is(err, io.EOF) {
		t.Fatalf("关闭后读取：(%d, %v)", n, err)
	}
}

func TestDSMLAndStreamEdges(t *testing.T) {
	dsRoute := liveRoute{
		Route:    Route{UpstreamModel: "deepseek-chat"},
		Provider: &liveProvider{ProviderRecord: ProviderRecord{BaseURL: "https://example.com/v1"}},
	}
	// 非 deepseek 返回 nil。
	if newDSMLAdapter(liveRoute{Route: Route{UpstreamModel: "gpt-4"}, Provider: &liveProvider{ProviderRecord: ProviderRecord{BaseURL: "https://example.com/v1"}}}, nil) != nil {
		t.Fatal("非 deepseek 路由应返回 nil 适配器")
	}
	// tool_choice 为 none 或非法对象时 allowed 为空。
	aNone := newDSMLAdapter(dsRoute, map[string]json.RawMessage{
		"tools":       json.RawMessage(`[{"type":"function","name":"fn"}]`),
		"tool_choice": json.RawMessage(`"none"`),
	})
	if len(aNone.allowed) != 0 {
		t.Fatal("tool_choice=none 不应允许函数")
	}
	aBad := newDSMLAdapter(dsRoute, map[string]json.RawMessage{
		"tools":       json.RawMessage(`[{"type":"function","name":"fn"}]`),
		"tool_choice": json.RawMessage(`{"type":"other"}`),
	})
	if len(aBad.allowed) != 0 {
		t.Fatal("非法 tool_choice 对象不应允许函数")
	}

	// feed 覆盖半截标签、超长普通标签、未闭合 invoke 畸形参数与 cleanPart。
	a := newDSMLAdapter(dsRoute, map[string]json.RawMessage{
		"tools": json.RawMessage(`[{"type":"function","name":"fn"}]`),
	})
	s := &dsmlText{}
	if got := s.feed(a, "hi｜DS", false); got != "hi" || s.pending != "｜DS" {
		t.Fatalf("半截标记应暂存: got=%q pending=%q", got, s.pending)
	}
	_ = s.feed(a, "ML｜end", true)
	longTag := dsmlOpen + strings.Repeat("x", 1100) + ">tail"
	if got := (&dsmlText{}).feed(a, longTag, true); !strings.HasSuffix(got, "tail") {
		t.Fatalf("超长普通标签不应吞掉后续正文，得到 %q", got)
	}
	// decodeDSMLJSON 非法 JSON 与 dsmlInput 非文本项。
	if decodeDSMLJSON("{bad") != nil {
		t.Fatal("非法 JSON 应返回 nil")
	}
	if dsmlInput(`[{"not_text":1}]`) != nil {
		t.Fatal("缺少 text 的数组应返回 nil")
	}
	// add 各种拒绝分支。
	before := len(a.calls)
	a.add("fn", "")
	a.add("fn", dsmlOpen+`parameter name="x">val`)
	a.add("fn", dsmlOpen+`parameter name="x">   `+dsmlClose+`parameter>`)
	a.add("fn", dsmlOpen+`parameter name="x">a`+dsmlMarker+`b`+dsmlClose+`parameter>`)
	a.add("fn", dsmlOpen+`parameter name="x">1`+dsmlClose+`parameter>`+dsmlOpen+`parameter name="x">2`+dsmlClose+`parameter>`)
	a.add("fn", dsmlOpen+`parameter name="input">{}`+dsmlClose+`parameter>`)
	a.add("fn", dsmlOpen+`parameter name="x" string="false">{bad`+dsmlClose+`parameter>`)
	if len(a.calls) != before {
		t.Fatalf("损坏参数不应产生调用，新增了 %d 条", len(a.calls)-before)
	}
	if a.cleanPart(dsmlObject{"type": "reasoning", "text": dsmlMarker}) {
		t.Fatal("非 output_text 不应改写")
	}
	// responseLimited 超出 maxBytes。
	body := []byte(`{"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"a` + dsmlMarker + `b"}]}]}`)
	if _, err := a.responseLimited(body, 5); !errors.Is(err, errResponseTooLarge) {
		t.Fatalf("超上限应返回 errResponseTooLarge，得到 %v", err)
	}

	// dsml_stream.go 边界。
	if dsmlIndex(json.Number("-1")) != 0 {
		t.Fatal("负数索引应归零")
	}
	if got := dsmlEvent(dsmlObject{"type": "a\nb"}); !bytes.HasPrefix(got, []byte("data: ")) {
		t.Fatalf("含换行的事件名应省略 event 行: %q", got)
	}
	var prog streamProgress
	if _, _, err := (*dsmlAdapter)(nil).event([]byte("raw\n\n"), nil, &prog); err != nil {
		t.Fatalf("nil adapter 不应报错: %v", err)
	}
	a.finished = true
	if out, _, err := a.event([]byte("data: x\n\n"), []byte("x"), &prog); err != nil || out != nil {
		t.Fatalf("finished 后非 DONE 事件应丢弃: %v %v", out, err)
	}
	if out, _, err := a.event([]byte("data: [DONE]\n\n"), []byte("[DONE]"), &prog); err != nil || len(out) != 1 {
		t.Fatalf("finished 后 DONE 应保留: %v %v", out, err)
	}
	a.finished = false
	if out, _, err := a.event([]byte("data: {}\n\n"), []byte(`{}`), &prog); err != nil || len(out) != 1 {
		t.Fatalf("缺 type 应透传: %v %v", out, err)
	}
	// 超过 16 个分片触发 errStreamEventTooLarge。
	a.parts = make(map[[2]int]*dsmlText)
	for i := range 16 {
		a.parts[[2]int{i, 0}] = &dsmlText{}
	}
	data := []byte(`{"type":"response.output_text.delta","output_index":99,"content_index":0,"delta":"<x"}`)
	if _, _, err := a.event(data, data, &prog); !errors.Is(err, errStreamEventTooLarge) {
		t.Fatalf("超过 16 个暂存分片应返回 errStreamEventTooLarge，得到 %v", err)
	}
	// response.output_text.done 清理 marker。
	a.parts = map[[2]int]*dsmlText{}
	doneEv := []byte(`{"type":"response.output_text.done","text":"hi` + dsmlMarker + `"}`)
	out, _, err := a.event(doneEv, doneEv, &prog)
	if err != nil || len(out) == 0 || bytes.Contains(out[0], []byte(dsmlMarker)) {
		t.Fatalf("output_text.done 应清理 marker: %q %v", out, err)
	}
}

func TestPreludePacerStatsAndTerminationEdges(t *testing.T) {
	// compactRanges。
	if got := compactRanges([]byte("abc"), nil); string(got) != "abc" {
		t.Fatalf("空 drop 应原样返回: %q", got)
	}
	if got := compactRanges([]byte("abcdef"), []byteRange{{1, 3}}); string(got) != "adef" {
		t.Fatalf("compactRanges 不符: %q", got)
	}

	// scanPrelude: reasoning overflow / non-reasoning overflow / EOF / read error。
	reasoning := strings.Repeat(`data: {"type":"response.reasoning.delta","delta":"`+strings.Repeat("x", 60)+`"}`+"\n\n", 4)
	if got := scanPrelude(strings.NewReader(reasoning), 100, 180, &streamStats{}); !errors.Is(got.err, errReasoningPreludeTooLarge) {
		t.Fatalf("思考流超限期望 errReasoningPreludeTooLarge，得到 %v", got.err)
	}
	nonReasoning := `data: {"type":"response.created","pad":"` + strings.Repeat("a", 200) + `"}` + "\n\n"
	if got := scanPrelude(strings.NewReader(nonReasoning), 100, 50, &streamStats{}); !errors.Is(got.err, errPreludeTooLarge) {
		t.Fatalf("非思考超限期望 errPreludeTooLarge，得到 %v", got.err)
	}
	if got := scanPrelude(strings.NewReader(`data: {"type":"response.created"}`+"\n\n"), 1024, 2048, &streamStats{}); !errors.Is(got.err, io.ErrUnexpectedEOF) {
		t.Fatalf("无有效输出 EOF 期望 ErrUnexpectedEOF，得到 %v", got.err)
	}
	if got := scanPrelude(iotest.ErrReader(errors.New("rd")), 1024, 2048, &streamStats{}); got.err == nil {
		t.Fatal("读取失败应返回错误")
	}

	// isReasoningPreludeEvent。
	if isReasoningPreludeEvent(nil) || isReasoningPreludeEvent([]byte("{")) {
		t.Fatal("空或非法 JSON 应返回 false")
	}
	if !isReasoningPreludeEvent([]byte(`{"type":"response.output_item.added","item":{"type":"reasoning"}}`)) {
		t.Fatal("reasoning item 应识别为思考事件")
	}
	if !isReasoningPreludeEvent([]byte(`{"type":"response.content_part.added","part":{"type":"reasoning_text"}}`)) {
		t.Fatal("reasoning_text part 应识别为思考事件")
	}

	// gateFirstOutput: wait<=0 与计时器到期。
	p := &Proxy{}
	pr, pw := io.Pipe()
	got := p.gateFirstOutput(pr, 0, &streamStats{})
	_ = pw.Close()
	if !got.timeout {
		t.Fatal("wait<=0 应标记 timeout=true")
	}
	pr2, pw2 := io.Pipe()
	got2 := p.gateFirstOutput(pr2, 10*time.Millisecond, &streamStats{})
	_ = pw2.Close()
	if !got2.timeout {
		t.Fatal("等待超时应标记 timeout=true")
	}

	// firstOutputStreamEvent 边界。
	if r, f := firstOutputStreamEvent(nil); r || f {
		t.Fatal("空事件应返回 (false,false)")
	}
	if r, f := firstOutputStreamEvent([]byte("[DONE]")); r || !f {
		t.Fatal("[DONE] 应返回 (false,true)")
	}
	if r, f := firstOutputStreamEvent([]byte(`{"error":{"code":"x"}}`)); r || !f {
		t.Fatal("带 error 字段应返回 (false,true)")
	}
	if r, f := firstOutputStreamEvent([]byte(`{"type":"response.output_item.done","item":{"type":"message","content":[{"type":"output_text","text":"hi"}]}}`)); !r || f {
		t.Fatal("完整消息项应返回 (true,false)")
	}
	if r, f := firstOutputStreamEvent([]byte(`{"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"}}}`)); !r || f {
		t.Fatal("max_output_tokens incomplete 应可交付")
	}
	if r, f := firstOutputStreamEvent([]byte(`{"type":"response.incomplete","response":{"incomplete_details":{"reason":"other"}}}`)); r || !f {
		t.Fatal("其他 incomplete 应视为失败")
	}

	// preludeFailure 错误码分支。
	if _, st, out := preludeFailure([]byte(`{"error":{"code":"invalid_api_key"}}`), ""); st != 401 || out.scope != sourceFailure {
		t.Fatalf("invalid_api_key 不符: st=%d scope=%v", st, out.scope)
	}
	if _, st, _ := preludeFailure([]byte(`{"error":{"code":"rate_limit_exceeded"}}`), "5"); st != 429 {
		t.Fatalf("rate_limit_exceeded 期望 429，得到 %d", st)
	}
	if _, st, out := preludeFailure([]byte(`{"type":"response.completed","response":{"status":"completed"}}`), ""); st != 0 || out.scope != routeFailure {
		t.Fatalf("空 completed 不符: st=%d out=%+v", st, out)
	}
	if n, err := (&prefixed{}).Read(make([]byte, 8)); n != 0 || !errors.Is(err, io.EOF) {
		t.Fatalf("nil body prefixed.Read 期望 EOF，得到 (%d,%v)", n, err)
	}

	// stream_pacer.go 边界。
	sp := newStreamPacer(nil, nil)
	if !sleepWithContext(t.Context(), 0) {
		t.Fatal("d<=0 应返回 true")
	}
	cctx, cancel := context.WithCancel(t.Context())
	cancel()
	if sleepWithContext(cctx, time.Second) {
		t.Fatal("已取消 ctx 应返回 false")
	}
	if sp.waitContext(cctx, 5) {
		t.Fatal("已取消 ctx 下 waitContext 应返回 false")
	}
	if !sp.waitContext(t.Context(), 0) {
		t.Fatal("runes<=0 应返回 true")
	}

	// stream_stats.go / stream_termination.go。
	drainCtx, drainCancel := context.WithCancel(t.Context())
	drainCancel()
	sctx, release := streamContext(WithStreamDrain(t.Context(), drainCtx))
	defer release()
	if got := streamResult(sctx, responseInterrupted, nil, false); got != "shutdown" {
		t.Fatalf("期望 shutdown，得到 %q", got)
	}
	if got := streamResult(t.Context(), responseCompleted, nil, true); got != "write_failed" {
		t.Fatalf("期望 write_failed，得到 %q", got)
	}
	if got := streamResult(t.Context(), responseCompleted, errResponseTooLarge, false); got != "response_limit" {
		t.Fatalf("期望 response_limit，得到 %q", got)
	}
	if got := streamResult(t.Context(), responseCompleted, context.DeadlineExceeded, false); got != "timeout" {
		t.Fatalf("期望 timeout，得到 %q", got)
	}
	if got := streamResult(t.Context(), responseCompleted, context.Canceled, false); got != "canceled" {
		t.Fatalf("期望 canceled，得到 %q", got)
	}
}
