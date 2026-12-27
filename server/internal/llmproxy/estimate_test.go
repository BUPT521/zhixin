package llmproxy

import (
	"encoding/json"
	"strings"
	"testing"
)

// TestEstimateLlmTextTokens 核对字符估算与客户端 estimateLlmTextTokens 同口径：
// 非 ASCII 每个记 1，ASCII 每三个记 1，辅助平面的字符记 2。
func TestEstimateLlmTextTokens(t *testing.T) {
	cases := map[string]int64{
		"":      0,
		"abc":   1,
		"abcd":  2,
		"中文":    2,
		"中文abc": 3,
		"😀":     2,
	}
	for text, want := range cases {
		if got := estimateLlmTextTokens(text); got != want {
			t.Errorf("estimateLlmTextTokens(%q) = %d，期望 %d", text, got, want)
		}
	}
}

// TestEstimateEmbeddingTextTokens 核对嵌入估算按字符类别与边界计：每个连续 ASCII
// 字母段按每 3 个字母记 1 个 Token（不足 3 个记 1），ASCII 数字与标点每个记 1，
// 普通空白每 4 个记 1，紧挨数字的空白每个记 1，BMP 非 ASCII 每字记 1，辅助平面
// 每字记 2，空串为 0。
func TestEstimateEmbeddingTextTokens(t *testing.T) {
	cases := []struct {
		text string
		want int64
	}{
		{"", 0},
		{"abc", 1},
		{"abcd", 2},
		{"a b c", 4},       // 三个单词各记 1，两个空白合计记 1
		{"hello world", 5}, // hello 2 + world 2 + 空白 1
		{"中文", 2},
		{"中文。", 3},
		{"中文abc", 3},
		{"hello world 你好", 7},
		{"123456", 6},
		{"1 2 3", 5}, // 数字逐个记 1，数字之间的空白也各记 1
		{"1 23 456", 8},
		{"2.5 kg", 5}, // 2、.、5 各 1，数字后的空白 1，kg 记 1
		{"2026 年 12 月 20 日", 16},
		{"a,b!", 4},
		{"    a", 2}, // 四个空白合起来记 1，外加一个字母
		{"x\ny", 3},
		{"😀", 2},
		{"中文😀", 4},
		{"text-1", 4},
		{"text-22", 5},
	}
	for _, c := range cases {
		if got := estimateEmbeddingTextTokens(c.text); got != c.want {
			t.Errorf("estimateEmbeddingTextTokens(%q) = %d，期望 %d", c.text, got, c.want)
		}
	}
	if got := embeddingEstimate([]string{"abc", "中文", ""}); got != 3 {
		t.Errorf("embeddingEstimate 应逐条累加：得到 %d，期望 3", got)
	}
	if got := embeddingEstimate(nil); got != 0 {
		t.Errorf("空批次应估算 0，得到 %d", got)
	}
}

// TestEstimateEmbeddingTextTokensUpperBound 用 2026-12-20 的 Qwen3-0.6B tokenizer
// 实测值核对：中文、英文教材段落与中英混排的估算都不低于实测，不超过实测的
// 两倍，并且不到原 UTF-8 字节估算的一半。
func TestEstimateEmbeddingTextTokensUpperBound(t *testing.T) {
	cases := []struct {
		name     string
		text     string
		measured int64
	}{
		{
			name: "中文",
			text: "当物体沿光滑斜面下滑时，重力势能转化为动能。若忽略空气阻力，机械能守恒：" +
				"mgh = ½mv²。一个质量为 2.5 kg 的物体从 4 m 高处由静止释放，到达斜面底端时的速度约为 8.9 m/s。" +
				"请结合牛顿第二定律解释这一结果。",
			measured: 81,
		},
		{
			name: "英文",
			text: "When an object slides down a frictionless inclined plane, gravitational potential energy is " +
				"converted into kinetic energy. Neglecting air resistance, the total mechanical energy is conserved: " +
				"mgh = ½mv². A 2.5 kg block released from rest at a height of 4 m reaches the bottom with a speed " +
				"of about 8.9 m/s. Explain this result using Newton's second law.",
			measured: 83,
		},
		{
			name: "中英混排",
			text: "在 llmproxy 的 embeddings.go 里，输入文本先按字符类别估算 Token 数，用于额度预留与路由统计；" +
				"最终结算只认上游返回的 usage（prompt_tokens / total_tokens）。" +
				"Qwen3 tokenizer 对中文约 0.6 到 1 个 Token/字，对英文约 3 到 4 个字符/Token。",
			measured: 78,
		},
	}
	for _, c := range cases {
		got := estimateEmbeddingTextTokens(c.text)
		if got < c.measured {
			t.Errorf("%s：估算 %d 低于 Qwen3 tokenizer 实测 %d", c.name, got, c.measured)
		}
		if got > 2*c.measured {
			t.Errorf("%s：估算 %d 超过实测 %d 的两倍", c.name, got, c.measured)
		}
		if got*2 >= int64(len(c.text)) {
			t.Errorf("%s：估算 %d 应不到 UTF-8 字节数 %d 的一半", c.name, got, len(c.text))
		}
	}
}

// TestEstimateChatInput 核对输入估算按指令、条目、工具调用与图片计数，图片按
// 固定值而不是 base64 长度。
func TestEstimateChatInput(t *testing.T) {
	fields := decodeFields(t, `{
		"model": "zhixin-chat",
		"instructions": "按步骤回答",
		"input": [
			{"type": "message", "role": "user", "content": "你好"},
			{"type": "message", "role": "user", "content": [
				{"type": "input_text", "text": "看图"},
				{"type": "input_image", "image_url": "data:image/jpeg;base64,AAAA"}
			]},
			{"type": "function_call", "call_id": "c1", "name": "lookup", "arguments": "{}"},
			{"type": "function_call_output", "call_id": "c1", "output": "{\"result\":\"ok\"}"}
		],
		"max_output_tokens": 16384
	}`)
	const want = int64(32 + 5 + (16 + 2) + (16 + 2 + 2048) + (16 + 20 + 1 + 2 + 1) + (16 + 1 + 5))
	if got := estimateChatInput(fields); got != want {
		t.Fatalf("输入估算应为 %d，得到 %d", want, got)
	}

	// 把图片的 base64 换成 1 MB，估算不变。
	long := strings.Repeat("A", 1<<20)
	big := decodeFields(t, `{
		"input": [{"type": "message", "role": "user", "content": [
			{"type": "input_text", "text": "看图"},
			{"type": "input_image", "image_url": "data:image/jpeg;base64,`+long+`"}
		]}]
	}`)
	const smallWant = int64(32 + (16 + 2 + 2048))
	if got := estimateChatInput(big); got != smallWant {
		t.Fatalf("图片应按每张 2048 计，得到 %d", got)
	}
}

// TestReservedOutput 核对输出预留按常见长度占位，不按请求的上限全额乘四。
func TestReservedOutput(t *testing.T) {
	for _, call := range []struct{ output, want int64 }{
		{0, 0}, {100, 100}, {4096, 4096}, {16384, 4096}, {32768, 4096},
	} {
		if got := reservedOutput(call.output); got != call.want {
			t.Errorf("reservedOutput(%d) = %d，期望 %d", call.output, got, call.want)
		}
	}
}

// TestEstimateStreamOutput 核对流事件只累计增量，完整条目与结束事件不重复计。
func TestEstimateStreamOutput(t *testing.T) {
	if got := parseStreamData([]byte(`{"type":"response.output_text.delta","delta":"你好"}`), nil).outputEstimate; got != 2 {
		t.Fatalf("增量应计 2，得到 %d", got)
	}
	if got := parseStreamData([]byte(`{"type":"response.completed","response":{"output":[]}}`), nil).outputEstimate; got != 0 {
		t.Fatalf("结束事件不应再计正文，得到 %d", got)
	}
	if got := parseStreamData([]byte(`{"type":"response.function_call_arguments.delta","delta":"{}"}`), nil).outputEstimate; got != 1 {
		t.Fatalf("工具参数增量应计 1，得到 %d", got)
	}
}

// TestEstimateResponseOutput 核对整段响应的输出估算按正文与工具参数计。
func TestEstimateResponseOutput(t *testing.T) {
	var response struct {
		Output []map[string]json.RawMessage `json:"output"`
	}
	body := `{"output":[
		{"type":"message","content":[{"type":"output_text","text":"你好"}]},
		{"type":"function_call","arguments":"{}"}
	]}`
	if err := json.Unmarshal([]byte(body), &response); err != nil {
		t.Fatal(err)
	}
	if got := estimateResponseOutput(response.Output); got != 3 {
		t.Fatalf("输出估算应为 3，得到 %d", got)
	}
}

func decodeFields(t *testing.T, body string) map[string]json.RawMessage {
	t.Helper()
	var fields map[string]json.RawMessage
	if err := json.Unmarshal([]byte(body), &fields); err != nil {
		t.Fatalf("解析请求体: %v", err)
	}
	return fields
}
