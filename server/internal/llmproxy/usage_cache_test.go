package llmproxy

import (
	"bytes"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/config"
)

// TestUsageInputDetails 核对输入量与缓存命中量的读取：命中量不超过输入量，
// 没有输入量时不单列命中量，来源报了 0 与来源没有这个字段要分得开。
func TestUsageInputDetails(t *testing.T) {
	cases := []struct {
		name         string
		body         string
		input, cache int64
		reported     bool
	}{
		{
			name:  "命中",
			body:  `{"usage":{"input_tokens":100,"input_tokens_details":{"cached_tokens":60},"output_tokens":10,"total_tokens":110}}`,
			input: 100, cache: 60, reported: true,
		},
		{
			name:  "报了但没有命中",
			body:  `{"usage":{"input_tokens":50,"input_tokens_details":{"cached_tokens":0},"output_tokens":5}}`,
			input: 50, cache: 0, reported: true,
		},
		{
			name:  "没有明细",
			body:  `{"usage":{"input_tokens":100,"output_tokens":10,"total_tokens":110}}`,
			input: 100, cache: 0,
		},
		{
			name:  "命中量超过输入量",
			body:  `{"usage":{"input_tokens":40,"input_tokens_details":{"cached_tokens":90},"output_tokens":5}}`,
			input: 40, cache: 40, reported: true,
		},
		{
			name: "没有输入量",
			body: `{"usage":{"output_tokens":5,"input_tokens_details":{"cached_tokens":12}}}`,
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			used := parseUsage([]byte(tc.body), KindChat)
			if used.Input != tc.input || used.Cached != tc.cache || used.CachedReported != tc.reported {
				t.Fatalf("input/cached/reported = %d/%d/%t, want %d/%d/%t",
					used.Input, used.Cached, used.CachedReported, tc.input, tc.cache, tc.reported)
			}
		})
	}

	completion, amount := streamData([]byte(`{"type":"response.completed","response":{"usage":{"input_tokens":80,"input_tokens_details":{"cached_tokens":50},"output_tokens":20,"total_tokens":100}}}`))
	if completion != responseCompleted || amount.Total() != 100 || amount.Input != 80 || amount.Cached != 50 || !amount.CachedReported {
		t.Fatalf("流式用量解析不对：%v %+v", completion, amount)
	}
}

// TestCostMicroYuanAndReserve 守住成本微元与预留的折算口径：按路由单价分别乘以
// 未命中输入、命中输入与输出，命中量超过输入量时截断；嵌入只按输入单价计，正数
// 用量至少预留 1 微元，零单价路由预留 0。
func TestCostMicroYuanAndReserve(t *testing.T) {
	chatRoute := Route{
		InputPrice:       ptr64(200_000),
		CachedInputPrice: ptr64(4_000),
		OutputPrice:      ptr64(800_000),
	}
	embedRoute := Route{InputPrice: ptr64(500_000)}
	cases := []struct {
		name string
		used Usage
		kind Kind
		rt   Route
		want int64
	}{
		{name: "全部未命中", used: Usage{Input: 1_000_000}, kind: KindChat, rt: chatRoute, want: 200_000},
		{name: "全部命中", used: Usage{Input: 1_000_000, Cached: 1_000_000}, kind: KindChat, rt: chatRoute, want: 4_000},
		{name: "一半命中", used: Usage{Input: 1_000_000, Cached: 500_000}, kind: KindChat, rt: chatRoute, want: 102_000},
		{name: "含输出", used: Usage{Input: 1_000_000, Output: 250_000}, kind: KindChat, rt: chatRoute, want: 400_000},
		{name: "只有输出或总量时按输出计算", used: Usage{Output: 1_000_000}, kind: KindChat, rt: chatRoute, want: 800_000},
		{name: "嵌入按输入单价计", used: Usage{Input: 700_000}, kind: KindEmbedding, rt: embedRoute, want: 350_000},
		{name: "命中量超过输入量时截断", used: Usage{Input: 100, Cached: 500}, kind: KindChat, rt: chatRoute, want: 0},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got, priced := CostMicroYuan(tc.kind, tc.rt, tc.used)
			if !priced || got != tc.want {
				t.Fatalf("CostMicroYuan = (%d, %v), want (%d, true)", got, priced, tc.want)
			}
		})
	}
	if got, priced := reserveCostMicroYuan(KindChat, chatRoute, Usage{Input: 1_000, Output: 1_000}); !priced || got != 1_000 {
		t.Fatalf("预留估算 = (%d, %v), want (1000, true)", got, priced)
	}
	if got, priced := reserveCostMicroYuan(KindEmbedding, Route{InputPrice: ptr64(200_000)}, Usage{Input: 1}); !priced || got != 1 {
		t.Fatalf("极小收费请求应至少预留 1 微元，得到 (%d, %v)", got, priced)
	}
	if got, priced := reserveCostMicroYuan(KindEmbedding, Route{InputPrice: ptr64(0)}, Usage{Input: 100}); !priced || got != 0 {
		t.Fatalf("零单价路由预留应为 0，得到 (%d, %v)", got, priced)
	}
}

// TestRouteUsageRecordsCachedTokens 核对请求把输入量与缓存命中量记进路由用量，
// 流式与非流式都一样，供发布前后的缓存命中占比对照。
func TestRouteUsageRecordsCachedTokens(t *testing.T) {
	nonStream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"object":"response","status":"completed","output":[],"usage":{"input_tokens":120,"input_tokens_details":{"cached_tokens":90},"output_tokens":11,"total_tokens":131}}`)
	}))
	defer nonStream.Close()
	stream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, sseEvent(`{"type":"response.output_text.delta","delta":"好"}`))
		fmt.Fprint(w, sseEvent(`{"type":"response.completed","response":{"usage":{"input_tokens":200,"input_tokens_details":{"cached_tokens":150},"output_tokens":9,"total_tokens":209}}}`))
	}))
	defer stream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "plain", nonStream.URL, "k1")
		putProvider(t, c, box, "stream", stream.URL, "k2")
		putModel(t, c, ModelRecord{Name: "plain", Kind: KindChat, Routes: []Route{{ProviderID: "plain", UpstreamModel: "a"}}})
		putModel(t, c, ModelRecord{Name: "stream", Kind: KindChat, Routes: []Route{{ProviderID: "stream", UpstreamModel: "b"}}})
	})
	token := signIn(t, env.authSvc, "cache@b.cn")

	nonStreamBody := []byte(`{"model":"plain","input":[{"type":"message","role":"user","content":"hi"}]}`)
	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token,
		bytes.NewReader(nonStreamBody), roundBudgetHeaders(5000))
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("非流式请求应成功，得到 %d", resp.StatusCode)
	}
	resp.Body.Close()

	streamBody := []byte(`{"model":"stream","stream":true,"input":[{"type":"message","role":"user","content":"hi"}]}`)
	resp = env.c.Do(http.MethodPost, "/v1/llm/responses", token,
		bytes.NewReader(streamBody), roundBudgetHeaders(5000))
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("流式请求应成功，得到 %d", resp.StatusCode)
	}
	resp.Body.Close()

	records := env.log.routeUsage(t)
	if len(records) != 2 {
		t.Fatalf("应有两条路由用量的日志，得到 %+v", records)
	}
	type want struct {
		input, cached int64
		reported      bool
	}
	expected := map[string]want{
		"plain":  {120, 90, true},
		"stream": {200, 150, true},
	}
	for _, record := range records {
		w, ok := expected[usageString(t, record, "provider_id")]
		if !ok {
			t.Fatalf("意外的来源 %q", usageString(t, record, "provider_id"))
		}
		if usageInt(t, record, "input_tokens") != w.input ||
			usageInt(t, record, "cached_tokens") != w.cached ||
			usageBool(t, record, "cached_reported") != w.reported ||
			!usageBool(t, record, "first_attempt") {
			t.Fatalf("%s 的输入与命中量不对：%+v", usageString(t, record, "provider_id"), record)
		}
	}
}

// TestRouteUsageSeparatesUnreportedCache 核对来源给了输入量却没有给 cached_tokens
// 时，这次尝试只记一条输入上报、不记缓存上报：命中率按 0 算，缺报在后台单独显示。
func TestRouteUsageSeparatesUnreportedCache(t *testing.T) {
	quiet := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"object":"response","status":"completed","output":[],"usage":{"input_tokens":300,"output_tokens":12,"total_tokens":312}}`)
	}))
	defer quiet.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "quiet", quiet.URL, "k3")
		putModel(t, c, ModelRecord{Name: "quiet", Kind: KindChat, Routes: []Route{{ProviderID: "quiet", UpstreamModel: "c"}}})
	})
	token := signIn(t, env.authSvc, "quiet@b.cn")

	body := []byte(`{"model":"quiet","input":[{"type":"message","role":"user","content":"hi"}]}`)
	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token, bytes.NewReader(body), roundBudgetHeaders(5000))
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("请求应成功，得到 %d", resp.StatusCode)
	}
	resp.Body.Close()

	records := env.log.routeUsage(t)
	if len(records) != 1 {
		t.Fatalf("应有一条路由用量的日志，得到 %+v", records)
	}
	record := records[0]
	if usageBool(t, record, "cached_reported") {
		t.Fatalf("来源没有给 cached_tokens 时不应记为已报告：%+v", record)
	}
	if usageInt(t, record, "input_tokens") != 300 || usageInt(t, record, "cached_tokens") != 0 {
		t.Fatalf("输入量与命中量不对：%+v", record)
	}
}

// TestRouteUsageSplitsCacheByAttemptOrder 核对换路之后接手的尝试记在换路栏：首次
// 尝试被来源的 503 挡回来、没有拿到用量，因此不进缓存统计，接手的那次按自己的
// 用量记，两栏之和仍是合计。
func TestRouteUsageSplitsCacheByAttemptOrder(t *testing.T) {
	down := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusServiceUnavailable)
		fmt.Fprint(w, `{"error":{"message":"busy"}}`)
	}))
	defer down.Close()
	up := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"object":"response","status":"completed","output":[],"usage":{"input_tokens":500,"input_tokens_details":{"cached_tokens":400},"output_tokens":20,"total_tokens":520}}`)
	}))
	defer up.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "down", down.URL, "k4")
		putProvider(t, c, box, "up", up.URL, "k5")
		putModel(t, c, ModelRecord{Name: "chat", Kind: KindChat, Routes: []Route{
			{ProviderID: "down", UpstreamModel: "a", Priority: 0},
			{ProviderID: "up", UpstreamModel: "b", Priority: 1},
		}})
	})
	token := signIn(t, env.authSvc, "failover-cache@b.cn")

	body := []byte(`{"model":"chat","input":[{"type":"message","role":"user","content":"hi"}]}`)
	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token, bytes.NewReader(body), roundBudgetHeaders(5000))
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("备用来源应接住这次请求，得到 %d", resp.StatusCode)
	}
	resp.Body.Close()

	records := env.log.routeUsage(t)
	if len(records) != 2 {
		t.Fatalf("应有首次与换路两条用量日志，得到 %+v", records)
	}
	byFirst := map[bool]map[string]any{}
	for _, record := range records {
		byFirst[usageBool(t, record, "first_attempt")] = record
	}
	first, failover := byFirst[true], byFirst[false]
	if first == nil || failover == nil {
		t.Fatalf("应有一条首次尝试与一条换路尝试，得到 %+v", records)
	}
	if usageBool(t, first, "cached_reported") || usageInt(t, first, "input_tokens") != 0 {
		t.Fatalf("被挡回来的首次尝试没有用量，不应进入缓存统计：%+v", first)
	}
	if !usageBool(t, failover, "cached_reported") ||
		usageInt(t, failover, "input_tokens") != 500 ||
		usageInt(t, failover, "cached_tokens") != 400 {
		t.Fatalf("换路尝试的输入与命中量不对：%+v", failover)
	}
}
