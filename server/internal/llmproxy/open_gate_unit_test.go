package llmproxy

import (
	"bytes"
	"encoding/json"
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
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

func newInMemoryOpenProxy(t *testing.T, updated time.Time, rt http.RoundTripper) *Proxy {
	t.Helper()
	log := slog.New(slog.NewJSONHandler(io.Discard, nil))
	price := int64(100)
	cat := &failingReloadCatalog{
		providers: []ProviderRecord{
			{ID: "up", BaseURL: "https://upstream.example/v1", Protocol: ProviderProtocolOpenAI, Enabled: true},
			{ID: "off", BaseURL: "https://disabled.example/v1", Protocol: ProviderProtocolOpenAI, Enabled: false},
		},
		models: []ModelRecord{
			{
				Name: "chat", Kind: KindChat, Enabled: true, UpdatedAt: updated,
				Routes: []Route{
					{
						ProviderID: "up", UpstreamModel: "chat-up", Enabled: true,
						SupportsTools: true, SupportsImages: true, ContextWindow: 64000,
						InputPrice: &price, CachedInputPrice: &price, OutputPrice: &price,
					},
					{
						ProviderID: "off", UpstreamModel: "chat-off", Enabled: true,
						SupportsTools: false, SupportsImages: false, ContextWindow: 256000,
						InputPrice: &price, CachedInputPrice: &price, OutputPrice: &price,
					},
				},
			},
			{
				Name: "emb", Kind: KindEmbedding, Enabled: true, Dimensions: 2, UpdatedAt: updated,
				Routes: []Route{
					{ProviderID: "up", UpstreamModel: "emb-up", Enabled: true, InputPrice: &price},
				},
			},
			{
				Name: "disabled-model", Kind: KindChat, Enabled: false, UpdatedAt: updated,
				Routes: []Route{
					{ProviderID: "up", UpstreamModel: "chat-up", Enabled: true, InputPrice: &price, CachedInputPrice: &price, OutputPrice: &price},
				},
			},
		},
	}
	r := NewRouter(cat, nil, log)
	if err := r.Reload(t.Context()); err != nil {
		t.Fatal(err)
	}
	cfg := baseConfig()
	cfg.MicroYuanPerPoint = 100
	cfg.StreamTotalTimeout = 0
	p := NewRoutedHandler(cfg, r, &stubPDFQuota{}, nil, time.UTC, log)
	if rt != nil {
		p.client = &http.Client{Transport: rt}
	}
	return p
}

func openReq(method, path, body string, headers map[string]string) *http.Request {
	r := httptest.NewRequest(method, path, strings.NewReader(body))
	r.Header.Set("Content-Type", "application/json")
	for k, v := range headers {
		r.Header.Set(k, v)
	}
	return r.WithContext(auth.WithPrincipal(r.Context(), auth.Principal{UserID: "u1", KeyID: "k1"}))
}

func TestOpenGateUnitMultiTurnAndValidation(t *testing.T) {
	var got map[string]any
	p := newInMemoryOpenProxy(t, time.Now(), testRoundTripper(func(r *http.Request) (*http.Response, error) {
		got = nil
		if err := json.NewDecoder(r.Body).Decode(&got); err != nil {
			return nil, err
		}
		return &http.Response{
			StatusCode: http.StatusOK,
			Header:     http.Header{"Content-Type": {"application/json"}},
			Body:       io.NopCloser(strings.NewReader(`{"id":"r","object":"response","status":"completed","output":[],"usage":{"total_tokens":1}}`)),
		}, nil
	}))

	payload := `{
		"model":"chat",
		"input":[
			{"type":"message","id":"msg_1","status":"completed","role":"user","created_at":123,"content":[
				{"type":"text","text":"看图","annotations":[]},
				{"type":"input_image","image_url":"DATA:IMAGE/JPG;BASE64, AA\nAA ","detail":null},
				{"type":"input_image","image_url":{"url":"data:image/png;base64,AQI"}}
			]},
			{"type":"reasoning","id":"rs_1","status":"completed","summary":[{"type":"summary_text","text":"想"}],"encrypted_content":"opaque"},
			{"type":"message","id":"msg_2","status":"completed","phase":"final_answer","role":"assistant","content":[
				{"type":"output_text","text":"答","annotations":[],"logprobs":[]},
				{"type":"refusal","refusal":"拒","annotations":[]}
			]},
			{"type":"function_call","id":"fc_1","status":"completed","namespace":"ns","parsed_arguments":{},"call_id":"c1","name":"lookup","arguments":null},
			{"type":"function_call_output","id":"fco_1","status":"completed","call_id":"c1","output":null},
			{"type":"message","role":"assistant","content":null}
		],
		"instructions":null,
		"tools":null,
		"tool_choice":null,
		"temperature":null,
		"top_p":null,
		"stream":null,
		"reasoning":null,
		"text":null,
		"parallel_tool_calls":null,
		"store":null,
		"max_completion_tokens":null,
		"max_tokens":512,
		"response_format":{"type":"json_schema","json_schema":{"name":"ans","description":"说明","schema":{"type":"object","properties":{"ok":{"type":"boolean"}}},"strict":true}}
	}`
	rec := httptest.NewRecorder()
	p.OpenResponses(rec, openReq(http.MethodPost, "/v1/open/responses", payload, map[string]string{"Idempotency-Key": "  req_ok-1:2.3  "}))
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200, got %d: %s", rec.Code, rec.Body.String())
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
				map[string]any{"type": "output_text", "text": "答"},
				map[string]any{"type": "refusal", "refusal": "拒"},
			},
		},
		map[string]any{"type": "function_call", "call_id": "c1", "name": "lookup", "arguments": "{}"},
		map[string]any{"type": "function_call_output", "call_id": "c1", "output": ""},
		map[string]any{"type": "message", "role": "assistant", "content": ""},
	}
	if !reflect.DeepEqual(got["input"], wantInput) {
		t.Fatalf("unexpected forwarded input:\n got: %#v\nwant: %#v", got["input"], wantInput)
	}
	if got["max_output_tokens"] != float64(512) {
		t.Fatalf("max_output_tokens = %v, want 512", got["max_output_tokens"])
	}
	wantText := map[string]any{
		"format": map[string]any{
			"type":        "json_schema",
			"name":        "ans",
			"description": "说明",
			"schema":      map[string]any{"type": "object", "properties": map[string]any{"ok": map[string]any{"type": "boolean"}}},
			"strict":      true,
		},
	}
	if !reflect.DeepEqual(got["text"], wantText) {
		t.Fatalf("unexpected text.format:\n got: %#v\nwant: %#v", got["text"], wantText)
	}
	for _, removed := range []string{"instructions", "tools", "tool_choice", "temperature", "top_p", "stream", "reasoning", "parallel_tool_calls", "response_format"} {
		if _, exists := got[removed]; exists {
			t.Fatalf("expected %s to be stripped: %#v", removed, got)
		}
	}

	// Explicit max_output_tokens: null still takes precedence over aliases and yields 32768.
	rec = httptest.NewRecorder()
	p.OpenResponses(rec, openReq(http.MethodPost, "/v1/open/responses", `{"model":"chat","input":"hi","max_output_tokens":null,"max_tokens":200}`, nil))
	if rec.Code != http.StatusOK || got["max_output_tokens"] != float64(maxOutputTokens) {
		t.Fatalf("explicit null max_output_tokens: code=%d got=%v", rec.Code, got["max_output_tokens"])
	}

	// Integer-valued floats and huge floats clamp cleanly without overflow.
	rec = httptest.NewRecorder()
	p.OpenResponses(rec, openReq(http.MethodPost, "/v1/open/responses", `{"model":"chat","input":"hi","max_output_tokens":1024.0}`, nil))
	if rec.Code != http.StatusOK || got["max_output_tokens"] != float64(1024) {
		t.Fatalf("1024.0: code=%d got=%v", rec.Code, got["max_output_tokens"])
	}
	rec = httptest.NewRecorder()
	p.OpenResponses(rec, openReq(http.MethodPost, "/v1/open/responses", `{"model":"chat","input":"hi","max_output_tokens":1e20}`, nil))
	if rec.Code != http.StatusOK || got["max_output_tokens"] != float64(maxOutputTokens) {
		t.Fatalf("1e20: code=%d got=%v", rec.Code, got["max_output_tokens"])
	}

	// Flat json_schema shape.
	rec = httptest.NewRecorder()
	p.OpenResponses(rec, openReq(http.MethodPost, "/v1/open/responses",
		`{"model":"chat","input":"hi","response_format":{"type":"json_schema","name":"flat","schema":{"type":"object"}}}`, nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("flat json_schema failed: %d %s", rec.Code, rec.Body.String())
	}
	if textObj, _ := got["text"].(map[string]any); textObj == nil || textObj["format"] == nil {
		t.Fatalf("flat json_schema missing text.format: %#v", got)
	}

	// Invalid Idempotency-Key gives a clear message.
	rec = httptest.NewRecorder()
	p.OpenResponses(rec, openReq(http.MethodPost, "/v1/open/responses", `{"model":"chat","input":"hi"}`, map[string]string{"Idempotency-Key": "bad/key!"}))
	if rec.Code != http.StatusBadRequest || !strings.Contains(rec.Body.String(), "Idempotency-Key") {
		t.Fatalf("invalid Idempotency-Key: %d %s", rec.Code, rec.Body.String())
	}

	// Security boundaries remain enforced with index diagnostics and no echoed secrets.
	for _, tc := range []struct {
		name, body, wantSub, secret string
	}{
		{"missing_input", `{"model":"chat"}`, "input is required", ""},
		{"null_input", `{"model":"chat","input":null}`, "input is required", ""},
		{"null_item", `{"model":"chat","input":[null]}`, "input[0]", ""},
		{"item_reference", `{"model":"chat","input":[{"type":"item_reference","id":"resp_secret_1"}]}`, "input[0]", "resp_secret_1"},
		{"file_id", `{"model":"chat","input":[{"type":"message","role":"user","content":[{"type":"input_image","file_id":"file_secret_2"}]}]}`, "input[0].content[0]", "file_secret_2"},
		{"external_url", `{"model":"chat","input":[{"type":"message","role":"user","content":[{"type":"input_image","image_url":"https://evil.example/secret.png"}]}]}`, "input[0].content[0].image_url", "evil.example"},
		{"bad_content_type", `{"model":"chat","input":[{"type":"message","role":"user","content":123}]}`, "input[0].content", ""},
		{"bad_reasoning_field", `{"model":"chat","input":[{"type":"reasoning","extra":"secret_x"}]}`, "input[0]", "secret_x"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			rec := httptest.NewRecorder()
			p.OpenResponses(rec, openReq(http.MethodPost, "/v1/open/responses", tc.body, nil))
			if rec.Code != http.StatusBadRequest {
				t.Fatalf("%s: got %d %s", tc.name, rec.Code, rec.Body.String())
			}
			if !strings.Contains(rec.Body.String(), tc.wantSub) {
				t.Fatalf("%s: detail missing %q: %s", tc.name, tc.wantSub, rec.Body.String())
			}
			if tc.secret != "" && strings.Contains(rec.Body.String(), tc.secret) {
				t.Fatalf("%s: leaked secret %q: %s", tc.name, tc.secret, rec.Body.String())
			}
		})
	}

	// Strict app gate continues rejecting reasoning and metadata items.
	strictRec := callResponses(t.Context(), p, `{"model":"chat","input":[{"type":"message","id":"msg_1","role":"user","content":"hi"}]}`, RequestOptions{})
	if strictRec.Code != http.StatusBadRequest || !strings.Contains(strictRec.Body.String(), "input[0]") {
		t.Fatalf("strict app gate should reject metadata: %d %s", strictRec.Code, strictRec.Body.String())
	}
	if ok, detail := normalizeChatInputWithMode(map[string]json.RawMessage{
		"input": json.RawMessage(`[{"type":"reasoning","summary":[]}]`),
	}, false); ok || !strings.Contains(detail, "input[0]") {
		t.Fatalf("strict app gate should reject reasoning: ok=%v detail=%q", ok, detail)
	}
}

func TestOpenGateUnitEmbeddingsStreamAndModels(t *testing.T) {
	updated := time.Date(2026, 12, 20, 8, 30, 0, 0, time.UTC)
	var embedBody map[string]any
	p := newInMemoryOpenProxy(t, updated, testRoundTripper(func(r *http.Request) (*http.Response, error) {
		if r.URL.Path == "/v1/embeddings" {
			_ = json.NewDecoder(r.Body).Decode(&embedBody)
			return &http.Response{
				StatusCode: http.StatusOK,
				Header:     http.Header{"Content-Type": {"application/json"}},
				Body:       io.NopCloser(strings.NewReader(`{"data":[{"index":0,"embedding":[0.1,0.2]}],"usage":{"prompt_tokens":2,"total_tokens":2}}`)),
			}, nil
		}
		sse := sseEvent(`{"type":"response.output_item.done","item":{"type":"function_call","name":"get_time","call_id":"c1","status":"completed","arguments":""}}`) +
			sseEvent(`{"type":"response.completed","response":{"usage":{"total_tokens":3}}}`)
		return &http.Response{
			StatusCode: http.StatusOK,
			Header:     http.Header{"Content-Type": {"text/event-stream"}},
			Body:       io.NopCloser(strings.NewReader(sse)),
		}, nil
	}))

	// OpenEmbeddings tolerates null optional fields.
	rec := httptest.NewRecorder()
	p.OpenEmbeddings(rec, openReq(http.MethodPost, "/v1/open/embeddings",
		`{"model":"emb","input":"hello","purpose":null,"dimensions":null,"encoding_format":null}`, nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("OpenEmbeddings null fields: %d %s", rec.Code, rec.Body.String())
	}
	for _, omitted := range []string{"purpose", "dimensions", "encoding_format"} {
		if _, exists := embedBody[omitted]; exists {
			t.Fatalf("expected %s to be omitted upstream: %#v", omitted, embedBody)
		}
	}

	// Stream response sets X-Accel-Buffering: no and accepts completed zero-arg tool call.
	rec = httptest.NewRecorder()
	p.OpenResponses(rec, openReq(http.MethodPost, "/v1/open/responses", `{"model":"chat","input":"time?","stream":true}`, nil))
	if rec.Code != http.StatusOK || !bytes.Contains(rec.Body.Bytes(), []byte("get_time")) {
		t.Fatalf("stream zero-arg tool call failed: %d %s", rec.Code, rec.Body.String())
	}
	if got := rec.Header().Get("X-Accel-Buffering"); got != "no" {
		t.Fatalf("X-Accel-Buffering = %q, want no", got)
	}
	if ready, failed := firstOutputStreamEvent([]byte(`{"type":"response.output_item.done","item":{"type":"function_call","name":"get_time","status":"incomplete","arguments":""}}`)); ready || failed {
		t.Fatalf("incomplete empty args should not be ready: ready=%v failed=%v", ready, failed)
	}
	if ready, failed := firstOutputStreamEvent([]byte(`{"type":"response.output_item.done","item":{"type":"function_call","name":"get_time","status":"in_progress","arguments":""}}`)); ready || failed {
		t.Fatalf("in_progress empty args should not be ready: ready=%v failed=%v", ready, failed)
	}

	// Models list and single-model detail share enriched metadata.
	rec = httptest.NewRecorder()
	p.Models(rec, openReq(http.MethodGet, "/v1/open/models", "", nil))
	var list api.ModelList
	if rec.Code != http.StatusOK || json.Unmarshal(rec.Body.Bytes(), &list) != nil || len(list.Data) != 2 {
		t.Fatalf("Models failed: %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	p.OpenModel(rec, openReq(http.MethodGet, "/v1/open/models/chat", "", nil), "chat")
	var chat api.Model
	if rec.Code != http.StatusOK || json.Unmarshal(rec.Body.Bytes(), &chat) != nil {
		t.Fatalf("OpenModel(chat) failed: %d %s", rec.Code, rec.Body.String())
	}
	if chat.Created == nil || *chat.Created != updated.Unix() ||
		chat.SupportsTools == nil || !*chat.SupportsTools ||
		chat.SupportsImages == nil || !*chat.SupportsImages ||
		chat.InputModalities == nil || !slices.Equal(*chat.InputModalities, []string{"text", "image"}) ||
		chat.ContextWindow == nil || *chat.ContextWindow != 64000 ||
		chat.MaxOutputTokens == nil || *chat.MaxOutputTokens != maxOutputTokens ||
		chat.ReasoningEfforts == nil || !slices.Equal(*chat.ReasoningEfforts, []string{"none", "low", "high", "max"}) ||
		chat.DefaultReasoningEffort == nil || *chat.DefaultReasoningEffort != "high" {
		t.Fatalf("unexpected chat metadata: %+v", chat)
	}
	rec = httptest.NewRecorder()
	p.OpenModel(rec, openReq(http.MethodGet, "/v1/open/models/emb", "", nil), "emb")
	var emb api.Model
	if rec.Code != http.StatusOK || json.Unmarshal(rec.Body.Bytes(), &emb) != nil {
		t.Fatalf("OpenModel(emb) failed: %d %s", rec.Code, rec.Body.String())
	}
	if emb.Dimensions == nil || *emb.Dimensions != 2 || emb.SupportsTools != nil || emb.SupportsImages != nil ||
		emb.InputModalities != nil || emb.ContextWindow != nil || emb.MaxOutputTokens != nil ||
		emb.ReasoningEfforts != nil || emb.DefaultReasoningEffort != nil {
		t.Fatalf("unexpected emb metadata: %+v", emb)
	}
	for _, missing := range []string{"unknown", "disabled-model"} {
		rec = httptest.NewRecorder()
		p.OpenModel(rec, openReq(http.MethodGet, "/v1/open/models/"+missing, "", nil), missing)
		if rec.Code != http.StatusNotFound || !strings.Contains(rec.Body.String(), string(httpx.CodeNotFound)) {
			t.Fatalf("OpenModel(%s) expected 404, got %d %s", missing, rec.Code, rec.Body.String())
		}
	}

	// OpenModel enforces the open-gate per-key token bucket.
	p.SetOpenLimiter(httpx.New(rate.Limit(0.0001), 1, time.Minute))
	rec = httptest.NewRecorder()
	p.OpenModel(rec, openReq(http.MethodGet, "/v1/open/models/chat", "", nil), "chat")
	if rec.Code != http.StatusOK {
		t.Fatalf("first limited OpenModel failed: %d", rec.Code)
	}
	rec = httptest.NewRecorder()
	p.OpenModel(rec, openReq(http.MethodGet, "/v1/open/models/chat", "", nil), "chat")
	if rec.Code != http.StatusTooManyRequests || !strings.Contains(rec.Body.String(), string(httpx.CodeRateLimited)) {
		t.Fatalf("second limited OpenModel expected 429, got %d %s", rec.Code, rec.Body.String())
	}
}
