package llmproxy

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	"golang.org/x/time/rate"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/testutil"
	"github.com/BUPT521/zhixin/server/internal/testutil/authtest"
)

// newOpenGateAccount 注册一个账号并签发一把模型代理密钥，返回访问令牌与密钥。
func newOpenGateAccount(t *testing.T, env *testEnv, email string) (token, apiKey string) {
	t.Helper()
	tokens := authtest.SignUp(t, env.authSvc, email)
	principal, err := env.authSvc.Authenticate(context.Background(), tokens.AccessToken)
	if err != nil {
		t.Fatal(err)
	}
	_, key, err := env.authSvc.CreateAPIKey(context.Background(), principal, "脚本")
	if err != nil {
		t.Fatal(err)
	}
	return tokens.AccessToken, key
}

// TestOpenGateForwardsStreamAtFullSpeed 核对两扇门的流式节奏：应用门的正文增量按
// stream_pacer 摊开，开放门原速转发（ADR-0116、ADR-0156 决定 3）。上游一次读出
// 六个二十字的增量，摊开额度会把应用门的这段下发压到两百毫秒的上限，开放门
// 不应出现这段等待。
func TestOpenGateForwardsStreamAtFullSpeed(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		for range 6 {
			fmt.Fprintf(w, "data: {\"type\":\"response.output_text.delta\",\"delta\":%q}\n\n", bytes.Repeat([]byte("字"), 20))
		}
		fmt.Fprint(w, "data: {\"type\":\"response.completed\",\"response\":{\"usage\":{\"total_tokens\":120}}}\n\n")
	}))
	defer upstream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "sk-server")
		putModel(t, c, ModelRecord{Name: "chat", Kind: KindChat, Routes: []Route{{ProviderID: "up", UpstreamModel: "chat"}}})
	})
	token, apiKey := newOpenGateAccount(t, env, "pace@b.cn")
	body := func() io.Reader {
		raw, _ := json.Marshal(map[string]any{"model": "chat", "input": []any{}, "stream": true})
		return bytes.NewReader(raw)
	}

	// 两次请求的鉴权、数据库和调度耗时各不相同。固定代理时钟让六个增量
	// 属于同一次突发。每段 20 字按每秒 240 字计算，第三次等待耗尽 200 ms
	// 的预算。这里核对两扇门各自的等待次数，等待时长由 TestStreamTiming 核对。
	now := time.Now()
	env.proxy.now = func() time.Time { return now }
	var logs bytes.Buffer
	env.proxy.log = slog.New(slog.NewJSONHandler(&logs, nil))
	for _, tc := range []struct {
		path, credential string
		wantWaits        int
	}{
		{"/v1/llm/responses", token, 3},
		{"/v1/open/responses", apiKey, 0},
	} {
		logs.Reset()
		resp := env.c.Do(http.MethodPost, tc.path, tc.credential, body(), nil)
		data := testutil.ReadBody(t, resp)
		if resp.StatusCode != http.StatusOK || bytes.Count(data, []byte("字")) != 120 || !bytes.Contains(data, []byte("response.completed")) {
			t.Fatalf("%s: %d %s", tc.path, resp.StatusCode, data)
		}
		rows := readStreamStats(t, logs.Bytes())
		if len(rows) != 1 || rows[0].Result != "completed" || rows[0].Runes != 120 || rows[0].Waits.Count != tc.wantWaits {
			t.Fatalf("%s 应等待 %d 次，实际统计：%+v", tc.path, tc.wantWaits, rows)
		}
	}
}

// TestOpenGateRateLimitIsIndependent 核对开放门的独立限流：按键的令牌桶用完之后
// 只有这一把密钥被挡住，应用门与另一把密钥都不受影响（ADR-0156 决定 3）。
func TestOpenGateRateLimitIsIndependent(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"id":"r","object":"response","output":[],"usage":{"total_tokens":1}}`)
	}))
	defer upstream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "sk-server")
		putModel(t, c, ModelRecord{Name: "chat", Kind: KindChat, Routes: []Route{{ProviderID: "up", UpstreamModel: "chat"}}})
	})
	token, apiKey := newOpenGateAccount(t, env, "ratelimit@b.cn")
	other := authtest.SignUp(t, env.authSvc, "ratelimit-other@b.cn")
	otherPrincipal, err := env.authSvc.Authenticate(context.Background(), other.AccessToken)
	if err != nil {
		t.Fatal(err)
	}
	_, otherKey, err := env.authSvc.CreateAPIKey(context.Background(), otherPrincipal, "另一把")
	if err != nil {
		t.Fatal(err)
	}
	// 每个键只留一个令牌，补充速度忽略不计。
	env.proxy.SetOpenLimiter(httpx.New(rate.Limit(0.0001), 1, time.Minute))

	chat := map[string]any{"model": "chat", "input": []any{}}
	if code := env.c.JSON(http.MethodPost, "/v1/open/responses", apiKey, chat, nil); code != http.StatusOK {
		t.Fatalf("first open request: %d", code)
	}
	var p testutil.Problem
	if code := env.c.JSON(http.MethodPost, "/v1/open/responses", apiKey, chat, &p); code != http.StatusTooManyRequests || p.Code != string(httpx.CodeRateLimited) {
		t.Fatalf("用尽令牌的密钥应 429 rate_limited，得到 %d %+v", code, p)
	}
	if code := env.c.JSON(http.MethodGet, "/v1/open/models", apiKey, nil, nil); code != http.StatusTooManyRequests {
		t.Fatalf("open model list bypassed exhausted limiter: %d", code)
	}
	// 另一把密钥有自己的桶；应用门不受开放门的桶影响。
	if code := env.c.JSON(http.MethodPost, "/v1/open/responses", otherKey, chat, nil); code != http.StatusOK {
		t.Fatalf("另一把密钥不应受影响，得到 %d", code)
	}
	if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", token, chat, nil); code != http.StatusOK {
		t.Fatalf("应用门不应受开放门限流影响，得到 %d", code)
	}
}

// TestOpenGateEmbeddingsAcceptStandardShape 核对开放门的嵌入按标准 OpenAI 形状
// 处理：purpose 可省略、未知字段丢弃；应用门的嵌入仍然要求 purpose（ADR-0156
// 决定 3）。
func TestOpenGateEmbeddingsAcceptStandardShape(t *testing.T) {
	var gotBody map[string]any
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotBody = nil
		_ = json.NewDecoder(r.Body).Decode(&gotBody)
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"data":[{"index":0,"embedding":[0.1,0.2]}],"usage":{"prompt_tokens":2,"total_tokens":2}}`)
	}))
	defer upstream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "sk-server")
		putModel(t, c, ModelRecord{Name: "emb", Kind: KindEmbedding, Routes: []Route{{ProviderID: "up", UpstreamModel: "emb"}}})
	})
	token, apiKey := newOpenGateAccount(t, env, "open-embed@b.cn")

	// 开放门：省略 purpose、多带一个 user 字段，照常转发。
	var out api.EmbeddingList
	if code := env.c.JSON(http.MethodPost, "/v1/open/embeddings", apiKey,
		map[string]any{"model": "emb", "input": "文本", "user": "someone"}, &out); code != http.StatusOK {
		t.Fatalf("开放门嵌入应接受标准形状，得到 %d", code)
	}
	if len(out.Data) != 1 {
		t.Fatalf("应返回一条向量：%+v", out)
	}
	if _, present := gotBody["purpose"]; present {
		t.Fatalf("purpose 不应转发给 OpenAI 兼容来源：%+v", gotBody)
	}
	if _, present := gotBody["user"]; present {
		t.Fatalf("未识别的字段应丢弃：%+v", gotBody)
	}

	// 应用门仍然要求 purpose。
	var p testutil.Problem
	if code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token,
		map[string]any{"model": "emb", "input": "文本"}, &p); code != http.StatusBadRequest || p.Code != string(httpx.CodeInvalidRequest) {
		t.Fatalf("应用门嵌入缺少 purpose 应回 400，得到 %d %+v", code, p)
	}
}

func TestOpenGateMultiTurnResponsesCompatibility(t *testing.T) {
	var gotBody map[string]any
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotBody = nil
		_ = json.NewDecoder(r.Body).Decode(&gotBody)
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"id":"r","object":"response","status":"completed","output":[],"usage":{"total_tokens":1}}`)
	}))
	defer upstream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "sk-server")
		putModel(t, c, ModelRecord{Name: "chat", Kind: KindChat, Routes: []Route{{
			ProviderID: "up", UpstreamModel: "chat", SupportsTools: true, SupportsImages: true,
		}}})
	})
	token, apiKey := newOpenGateAccount(t, env, "multiturn@b.cn")

	body := map[string]any{
		"model": "chat",
		"input": []any{
			map[string]any{
				"type": "message", "id": "msg_1", "status": "completed", "role": "user", "created_at": 123,
				"content": []any{
					map[string]any{"type": "text", "text": "看图", "annotations": []any{}},
					map[string]any{"type": "input_image", "image_url": "DATA:IMAGE/JPG;BASE64, AA\nAA ", "detail": nil},
					map[string]any{"type": "input_image", "image_url": map[string]any{"url": "data:image/png;base64,AQI"}},
				},
			},
			map[string]any{
				"type": "reasoning", "id": "rs_1", "status": "completed",
				"summary":           []any{map[string]any{"type": "summary_text", "text": "思考"}},
				"encrypted_content": "opaque-blob",
			},
			map[string]any{
				"type": "message", "id": "msg_2", "status": "completed", "phase": "final_answer", "role": "assistant",
				"content": []any{
					map[string]any{"type": "output_text", "text": "正在调用", "annotations": []any{}, "logprobs": []any{}},
					map[string]any{"type": "refusal", "refusal": "部分受限", "annotations": []any{}},
				},
			},
			map[string]any{
				"type": "function_call", "id": "fc_1", "status": "completed", "namespace": "default",
				"parsed_arguments": map[string]any{}, "call_id": "call_1", "name": "lookup", "arguments": nil,
			},
			map[string]any{
				"type": "function_call_output", "id": "fco_1", "status": "completed",
				"call_id": "call_1", "output": nil,
			},
			map[string]any{"type": "message", "role": "assistant", "content": nil},
		},
	}

	if code := env.c.JSON(http.MethodPost, "/v1/open/responses", apiKey, body, nil); code != http.StatusOK {
		t.Fatalf("开放门多轮兼容请求应成功，得到 %d", code)
	}
	wantInput := []any{
		map[string]any{
			"type": "message", "role": "user",
			"content": []any{
				map[string]any{"type": "input_text", "text": "看图"},
				map[string]any{"type": "input_image", "image_url": "data:image/jpeg;base64,AAAA"},
				map[string]any{"type": "input_image", "image_url": "data:image/png;base64,AQI="},
			},
		},
		map[string]any{
			"type": "message", "role": "assistant",
			"content": []any{
				map[string]any{"type": "output_text", "text": "正在调用"},
				map[string]any{"type": "refusal", "refusal": "部分受限"},
			},
		},
		map[string]any{
			"type": "function_call", "call_id": "call_1", "name": "lookup", "arguments": "{}",
		},
		map[string]any{
			"type": "function_call_output", "call_id": "call_1", "output": "",
		},
		map[string]any{"type": "message", "role": "assistant", "content": ""},
	}
	if !reflect.DeepEqual(gotBody["input"], wantInput) {
		t.Fatalf("转发的 input 与预期不符：\n got: %#v\nwant: %#v", gotBody["input"], wantInput)
	}

	// 应用门仍执行严格校验，并给出不含正文的条目下标原因。
	var p testutil.Problem
	if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", token, body, &p); code != http.StatusBadRequest || !strings.Contains(p.Detail, "input[0]") {
		t.Fatalf("应用门应拒绝带元数据的条目并指明下标，得到 %d %+v", code, p)
	}

	// 开放门继续拒绝 item_reference、file_id 与外链图片，且不回显敏感值。
	for _, tc := range []struct {
		name      string
		item      any
		wantSub   string
		secretVal string
	}{
		{"item_reference", map[string]any{"type": "item_reference", "id": "resp_secret_123"}, "input[0]", "resp_secret_123"},
		{"file_id", map[string]any{"type": "message", "role": "user", "content": []any{map[string]any{"type": "input_image", "file_id": "file_secret_456"}}}, "input[0].content[0]", "file_secret_456"},
		{"external_image", map[string]any{"type": "message", "role": "user", "content": []any{map[string]any{"type": "input_image", "image_url": "https://evil.example/secret.png"}}}, "input[0].content[0].image_url", "evil.example"},
		{"null_item", nil, "input[0]", ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var errResp testutil.Problem
			req := map[string]any{"model": "chat", "input": []any{tc.item}}
			if code := env.c.JSON(http.MethodPost, "/v1/open/responses", apiKey, req, &errResp); code != http.StatusBadRequest {
				t.Fatalf("%s 应回 400，得到 %d %+v", tc.name, code, errResp)
			}
			if !strings.Contains(errResp.Detail, tc.wantSub) {
				t.Fatalf("%s 应指明 %q，得到 %q", tc.name, tc.wantSub, errResp.Detail)
			}
			if tc.secretVal != "" && strings.Contains(errResp.Detail, tc.secretVal) {
				t.Fatalf("%s 不应回显敏感内容 %q：%q", tc.name, tc.secretVal, errResp.Detail)
			}
		})
	}
}

func TestOpenGateNullOptionalFieldsJSONSchemaAndIdempotency(t *testing.T) {
	var gotBody map[string]any
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotBody = nil
		_ = json.NewDecoder(r.Body).Decode(&gotBody)
		w.Header().Set("Content-Type", "application/json")
		if r.URL.Path == "/embeddings" {
			fmt.Fprint(w, `{"data":[{"index":0,"embedding":[0.1,0.2]}],"usage":{"prompt_tokens":2,"total_tokens":2}}`)
			return
		}
		fmt.Fprint(w, `{"id":"r","object":"response","status":"completed","output":[],"usage":{"total_tokens":1}}`)
	}))
	defer upstream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "sk-server")
		putModel(t, c, ModelRecord{Name: "chat", Kind: KindChat, Routes: []Route{{ProviderID: "up", UpstreamModel: "chat"}}})
		putModel(t, c, ModelRecord{Name: "emb", Kind: KindEmbedding, Routes: []Route{{ProviderID: "up", UpstreamModel: "emb"}}})
	})
	_, apiKey := newOpenGateAccount(t, env, "nullopts@b.cn")

	nestedSchema := map[string]any{
		"type": "json_schema",
		"json_schema": map[string]any{
			"name":        "answer",
			"description": "结构化答案",
			"schema":      map[string]any{"type": "object", "properties": map[string]any{"ok": map[string]any{"type": "boolean"}}},
			"strict":      true,
		},
	}
	req := map[string]any{
		"model":                 "chat",
		"input":                 "hello",
		"instructions":          nil,
		"tools":                 nil,
		"tool_choice":           nil,
		"temperature":           nil,
		"top_p":                 nil,
		"stream":                nil,
		"reasoning":             nil,
		"text":                  nil,
		"parallel_tool_calls":   nil,
		"store":                 nil,
		"max_completion_tokens": nil,
		"max_tokens":            512,
		"response_format":       nestedSchema,
	}
	if code := env.c.JSON(http.MethodPost, "/v1/open/responses", apiKey, req, nil); code != http.StatusOK {
		t.Fatalf("null 可选字段与嵌套 json_schema 应成功，得到 %d", code)
	}
	for _, key := range []string{"instructions", "tools", "tool_choice", "temperature", "top_p", "stream", "reasoning", "parallel_tool_calls", "response_format"} {
		if _, present := gotBody[key]; present {
			t.Fatalf("不应转发已移除字段 %s：%+v", key, gotBody)
		}
	}
	if gotBody["max_output_tokens"] != float64(512) {
		t.Fatalf("应跳过 null 的 max_completion_tokens 取 max_tokens=512，得到 %v", gotBody["max_output_tokens"])
	}
	wantText := map[string]any{
		"format": map[string]any{
			"type":        "json_schema",
			"name":        "answer",
			"description": "结构化答案",
			"schema":      map[string]any{"type": "object", "properties": map[string]any{"ok": map[string]any{"type": "boolean"}}},
			"strict":      true,
		},
	}
	if !reflect.DeepEqual(gotBody["text"], wantText) {
		t.Fatalf("嵌套 json_schema 转换不对：\n got: %#v\nwant: %#v", gotBody["text"], wantText)
	}

	// 整型浮点数与超大浮点数上限容错。
	if code := env.c.JSON(http.MethodPost, "/v1/open/responses", apiKey,
		map[string]any{"model": "chat", "input": "hi", "max_output_tokens": 1024.0}, nil); code != http.StatusOK || gotBody["max_output_tokens"] != float64(1024) {
		t.Fatalf("1024.0 应解析为 1024，得到 %d %v", code, gotBody["max_output_tokens"])
	}
	if code := env.c.JSON(http.MethodPost, "/v1/open/responses", apiKey,
		map[string]any{"model": "chat", "input": "hi", "max_output_tokens": 1e20}, nil); code != http.StatusOK || gotBody["max_output_tokens"] != float64(maxOutputTokens) {
		t.Fatalf("超大浮点数应截断为 %d，得到 %d %v", maxOutputTokens, code, gotBody["max_output_tokens"])
	}

	// 扁平 json_schema 形状。
	flat := map[string]any{
		"model": "chat", "input": "hi",
		"response_format": map[string]any{"type": "json_schema", "name": "flat", "schema": map[string]any{"type": "object"}},
	}
	if code := env.c.JSON(http.MethodPost, "/v1/open/responses", apiKey, flat, nil); code != http.StatusOK {
		t.Fatalf("扁平 json_schema 应成功，得到 %d", code)
	}
	if textObj, _ := gotBody["text"].(map[string]any); textObj == nil || textObj["format"] == nil {
		t.Fatalf("扁平 json_schema 未写入 text.format：%+v", gotBody)
	}

	// 开放门嵌入接口容忍 null 可选字段。
	if code := env.c.JSON(http.MethodPost, "/v1/open/embeddings", apiKey,
		map[string]any{"model": "emb", "input": "文本", "purpose": nil, "dimensions": nil, "encoding_format": nil}, nil); code != http.StatusOK {
		t.Fatalf("开放门嵌入 null 可选字段应成功，得到 %d", code)
	}

	// Idempotency-Key 去首尾空白后放行，非法格式返回明确提示。
	raw, _ := json.Marshal(map[string]any{"model": "chat", "input": "hi"})
	okResp := env.c.Do(http.MethodPost, "/v1/open/responses", apiKey, bytes.NewReader(raw), map[string]string{
		"Content-Type":    "application/json",
		"Idempotency-Key": "  req_ok-1:2.3  ",
	})
	_ = testutil.ReadBody(t, okResp)
	if okResp.StatusCode != http.StatusOK {
		t.Fatalf("带首尾空白的合法 Idempotency-Key 应成功，得到 %d", okResp.StatusCode)
	}
	badResp := env.c.Do(http.MethodPost, "/v1/open/responses", apiKey, bytes.NewReader(raw), map[string]string{
		"Content-Type":    "application/json",
		"Idempotency-Key": "bad/key!",
	})
	var p testutil.Problem
	_ = json.NewDecoder(badResp.Body).Decode(&p)
	_ = badResp.Body.Close()
	if badResp.StatusCode != http.StatusBadRequest || !strings.Contains(p.Detail, "Idempotency-Key") {
		t.Fatalf("非法 Idempotency-Key 应返回明确说明，得到 %d %+v", badResp.StatusCode, p)
	}
}

func TestOpenGateStreamHeadersAndZeroArgToolPrelude(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, sseEvent(`{"type":"response.output_item.done","item":{"type":"function_call","name":"get_time","call_id":"c1","status":"completed","arguments":""}}`))
		fmt.Fprint(w, sseEvent(`{"type":"response.completed","response":{"usage":{"total_tokens":3}}}`))
	}))
	defer upstream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "sk-server")
		putModel(t, c, ModelRecord{Name: "chat", Kind: KindChat, Routes: []Route{{ProviderID: "up", UpstreamModel: "chat", SupportsTools: true}}})
	})
	_, apiKey := newOpenGateAccount(t, env, "streamhdr@b.cn")
	raw, _ := json.Marshal(map[string]any{"model": "chat", "input": "time?", "stream": true})
	resp := env.c.Do(http.MethodPost, "/v1/open/responses", apiKey, bytes.NewReader(raw), map[string]string{"Content-Type": "application/json"})
	data := testutil.ReadBody(t, resp)
	if resp.StatusCode != http.StatusOK || !bytes.Contains(data, []byte("get_time")) {
		t.Fatalf("无参工具调用应直接交付，得到 %d %s", resp.StatusCode, data)
	}
	if got := resp.Header.Get("X-Accel-Buffering"); got != "no" {
		t.Fatalf("SSE 响应应带 X-Accel-Buffering: no，得到 %q", got)
	}
	if ready, failed := firstOutputStreamEvent([]byte(`{"type":"response.output_item.done","item":{"type":"function_call","name":"get_time","status":"incomplete","arguments":""}}`)); ready || failed {
		t.Fatalf("incomplete 空参数调用不应提前交付：ready=%v failed=%v", ready, failed)
	}
}

func TestOpenGateModelDetailAndMetadata(t *testing.T) {
	updated := time.Date(2026, 12, 20, 8, 30, 0, 0, time.UTC)
	price := microYuanScale
	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", "https://example.com/v1", "sk-server")
		if err := c.PutProvider(context.Background(), ProviderRecord{
			ID: "off", Name: "off", Protocol: ProviderProtocolOpenAI, BaseURL: "https://disabled.example.com/v1", Enabled: false, UpdatedAt: updated,
		}); err != nil {
			t.Fatal(err)
		}
		if err := c.PutModel(context.Background(), ModelRecord{
			Name: "chat", Kind: KindChat, Enabled: true, UpdatedAt: updated,
			Routes: []Route{
				{ProviderID: "up", UpstreamModel: "chat", Weight: 1, Enabled: true, SupportsTools: true, SupportsImages: false, ContextWindow: 64000, InputPrice: &price, CachedInputPrice: &price, OutputPrice: &price},
				{ProviderID: "off", UpstreamModel: "chat", Weight: 1, Enabled: true, SupportsTools: false, SupportsImages: true, ContextWindow: 256000, InputPrice: &price, CachedInputPrice: &price, OutputPrice: &price},
			},
		}); err != nil {
			t.Fatal(err)
		}
		if err := c.PutModel(context.Background(), ModelRecord{
			Name: "emb", Kind: KindEmbedding, Dimensions: 1024, Enabled: true, UpdatedAt: updated,
			Routes: []Route{{ProviderID: "up", UpstreamModel: "emb", Weight: 1, Enabled: true, InputPrice: &price}},
		}); err != nil {
			t.Fatal(err)
		}
		if err := c.PutModel(context.Background(), ModelRecord{
			Name: "disabled-model", Kind: KindChat, Enabled: false, UpdatedAt: updated,
			Routes: []Route{{ProviderID: "up", UpstreamModel: "chat", Weight: 1, Enabled: true, InputPrice: &price, CachedInputPrice: &price, OutputPrice: &price}},
		}); err != nil {
			t.Fatal(err)
		}
	})
	token, apiKey := newOpenGateAccount(t, env, "models@b.cn")

	var list api.ModelList
	if code := env.c.JSON(http.MethodGet, "/v1/open/models", apiKey, nil, &list); code != http.StatusOK || len(list.Data) != 2 {
		t.Fatalf("模型列表不符：%d %+v", code, list)
	}
	var chatModel api.Model
	if code := env.c.JSON(http.MethodGet, "/v1/open/models/chat", apiKey, nil, &chatModel); code != http.StatusOK {
		t.Fatalf("GET /v1/open/models/chat: %d", code)
	}
	if chatModel.Created == nil || *chatModel.Created != updated.Unix() ||
		chatModel.SupportsTools == nil || !*chatModel.SupportsTools ||
		chatModel.SupportsImages == nil || *chatModel.SupportsImages ||
		chatModel.InputModalities == nil || !slices.Equal(*chatModel.InputModalities, []string{"text"}) ||
		chatModel.ContextWindow == nil || *chatModel.ContextWindow != 64000 ||
		chatModel.MaxOutputTokens == nil || *chatModel.MaxOutputTokens != maxOutputTokens ||
		chatModel.ReasoningEfforts == nil || !slices.Equal(*chatModel.ReasoningEfforts, []string{"none", "low", "high", "max"}) ||
		chatModel.DefaultReasoningEffort == nil || *chatModel.DefaultReasoningEffort != "high" {
		t.Fatalf("对话模型元数据应只汇总可用路由：%+v", chatModel)
	}
	var embModel api.Model
	if code := env.c.JSON(http.MethodGet, "/v1/open/models/emb", apiKey, nil, &embModel); code != http.StatusOK {
		t.Fatalf("GET /v1/open/models/emb: %d", code)
	}
	if embModel.Created == nil || *embModel.Created != updated.Unix() ||
		embModel.Dimensions == nil || *embModel.Dimensions != 1024 ||
		embModel.SupportsTools != nil || embModel.SupportsImages != nil || embModel.InputModalities != nil ||
		embModel.ContextWindow != nil || embModel.MaxOutputTokens != nil ||
		embModel.ReasoningEfforts != nil || embModel.DefaultReasoningEffort != nil {
		t.Fatalf("嵌入模型元数据不符：%+v", embModel)
	}
	for _, missing := range []string{"unknown-model", "disabled-model"} {
		var p testutil.Problem
		if code := env.c.JSON(http.MethodGet, "/v1/open/models/"+missing, apiKey, nil, &p); code != http.StatusNotFound || p.Code != string(httpx.CodeNotFound) {
			t.Fatalf("%s 应返回 404 not_found，得到 %d %+v", missing, code, p)
		}
	}
	var p testutil.Problem
	if code := env.c.JSON(http.MethodGet, "/v1/open/models/chat", token, nil, &p); code != http.StatusForbidden || p.Code != string(httpx.CodeKeyRequired) {
		t.Fatalf("会话令牌调用模型详情应返回 403 key_required，得到 %d %+v", code, p)
	}
	env.proxy.SetOpenLimiter(httpx.New(rate.Limit(0.0001), 1, time.Minute))
	if code := env.c.JSON(http.MethodGet, "/v1/open/models/chat", apiKey, nil, nil); code != http.StatusOK {
		t.Fatalf("首次模型详情请求应通过，得到 %d", code)
	}
	if code := env.c.JSON(http.MethodGet, "/v1/open/models/chat", apiKey, nil, nil); code != http.StatusTooManyRequests {
		t.Fatalf("耗尽令牌后模型详情应返回 429，得到 %d", code)
	}
}
