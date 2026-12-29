package llmproxy

import (
	"bytes"
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/testutil"
)

// TestHandlerDoesNotBillSourceRejections 核对来源明确拒绝（非 2xx）时结算记
// 0：请求没有产生回答，也没有产生上游计费，预留全部退回，不再按预留量扣。
func TestHandlerDoesNotBillSourceRejections(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusBadGateway)
		fmt.Fprint(w, `{"error":{"message":"bad gateway"}}`)
	}))
	defer upstream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "only", upstream.URL, "sk")
		putModel(t, c, ModelRecord{Name: "zhixin-chat", Kind: KindChat, Routes: []Route{
			{ProviderID: "only", UpstreamModel: "m"},
		}})
	})
	token := signIn(t, env.authSvc, "rejected@b.cn")
	chat := map[string]any{"model": "zhixin-chat", "input": []any{
		map[string]any{"type": "message", "role": "user", "content": "hi"},
	}}

	if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", token, chat, nil); code != http.StatusBadGateway {
		t.Fatalf("上游 502 应回 502，得到 %d", code)
	}
	var quota struct {
		Used int64 `json:"used_points"`
	}
	env.c.JSON(http.MethodGet, "/v1/llm/quota", token, nil, &quota)
	if quota.Used != 0 {
		t.Fatalf("来源拒绝不应扣额度，得到 %d", quota.Used)
	}
}

func TestHandlerDoesNotBillFailedResponseWithoutOutput(t *testing.T) {
	failed := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"object":"response","status":"failed","output":[]}`)
	})
	env, _, backupHits := newPreludeTestServer(t, time.Second, failed, failed)
	token := signIn(t, env.authSvc, "failed-response@example.test")
	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token, bytes.NewReader(chatBody(false)), nil)
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusBadGateway || backupHits.Load() != 1 {
		t.Fatalf("两条来源都失败时应返回 502，得到 %d，备用尝试 %d 次", resp.StatusCode, backupHits.Load())
	}
	checkChatPoints(t, env, token, 0)
}

// 服务中断导致回答未完成时释放预留。
func TestHandlerReleasesReservationWhenStreamBreaks(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		fmt.Fprint(w, "data: {\"type\":\"response.output_text.delta\",\"delta\":\"你好\"}\n\n")
		w.(http.Flusher).Flush()
	}))
	defer upstream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "only", upstream.URL, "sk")
		putModel(t, c, ModelRecord{Name: "zhixin-chat", Kind: KindChat, Routes: []Route{
			{ProviderID: "only", UpstreamModel: "m"},
		}})
	})
	token := signIn(t, env.authSvc, "broken@b.cn")
	chat := map[string]any{
		"model": "zhixin-chat", "stream": true,
		"input": []any{map[string]any{"type": "message", "role": "user", "content": "hi"}},
	}

	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token, bytes.NewReader(mustJSON(t, chat)), nil)
	body := testutil.ReadBody(t, resp)
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(body), "你好") {
		t.Fatalf("中断前的内容应照常转发：%d %s", resp.StatusCode, body)
	}
	var quota struct {
		Used int64 `json:"used_points"`
	}
	env.c.JSON(http.MethodGet, "/v1/llm/quota", token, nil, &quota)
	if quota.Used != 0 {
		t.Fatalf("服务中断导致回答未完成时释放预留，得到 %d", quota.Used)
	}
}

// TestHandlerDoesNotBillUnparseableSuccessBody 核对来源回了 2xx、正文却既不是
// Responses 响应对象也没有 usage（页面、错误体或被截断的 JSON）时记 0。ADR-0070
// 把这类尝试归入“没有可用回答”的一档，与流式路径同一口径；按输入估算扣额度会让
// 一次失败尝试也占掉当天额度，而它并没有交付任何回答。
func TestHandlerDoesNotBillUnparseableSuccessBody(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"error":{"message":"bad"}}`)
	}))
	defer upstream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "only", upstream.URL, "sk")
		putModel(t, c, ModelRecord{Name: "zhixin-chat", Kind: KindChat, Routes: []Route{
			{ProviderID: "only", UpstreamModel: "m"},
		}})
	})
	token := signIn(t, env.authSvc, "unparseable@b.cn")
	chat := map[string]any{"model": "zhixin-chat", "input": []any{
		map[string]any{"type": "message", "role": "user", "content": "hi"},
	}}

	if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", token, chat, nil); code != http.StatusBadGateway {
		t.Fatalf("没有可用回答时应换源，候选耗尽之后回 502，得到 %d", code)
	}
	var quota struct {
		Used int64 `json:"used_points"`
	}
	env.c.JSON(http.MethodGet, "/v1/llm/quota", token, nil, &quota)
	if quota.Used != 0 {
		t.Fatalf("正文不可解析且没有 usage 时不应扣额度，得到 %d", quota.Used)
	}
}

// 按输入 49 加可见输出 3 × 2 计算积分单位。
func TestHandlerBillsResponseEstimateWhenUsageMissing(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"id":"r","object":"response","output":[
			{"type":"message","content":[{"type":"output_text","text":"你好啊"}]}
		]}`)
	}))
	defer upstream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "only", upstream.URL, "sk")
		putModel(t, c, ModelRecord{Name: "zhixin-chat", Kind: KindChat, Routes: []Route{
			{ProviderID: "only", UpstreamModel: "m"},
		}})
	})
	token := signIn(t, env.authSvc, "nousage@b.cn")
	chat := map[string]any{"model": "zhixin-chat", "input": []any{
		map[string]any{"type": "message", "role": "user", "content": "hi"},
	}}

	if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", token, chat, nil); code != http.StatusOK {
		t.Fatalf("没有 usage 的响应仍应转发，得到 %d", code)
	}
	var quota struct {
		Used int64 `json:"used_points"`
	}
	env.c.JSON(http.MethodGet, "/v1/llm/quota", token, nil, &quota)
	want := 61 * peakMult(env.proxy.now())
	if quota.Used != want {
		t.Fatalf("按输入 49 加可见输出 3 × 4（乘峰谷倍率）计算积分单位，预期 %d，得到 %d", want, quota.Used)
	}
}

// 被丢弃的整段响应仅记采购成本，用户只承担输入 49 加备用正文 4 × 4（乘峰谷倍率）。
func TestHandlerBillsOnlyBackupDelivery(t *testing.T) {
	primary := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"id":"r","object":"response","output":[],"usage":{"input_tokens":10,"output_tokens":20}}`)
	})
	env, _, backupHits := newPreludeTestServer(t, time.Second, primary, streamReply("备用正文"))
	token := signIn(t, env.authSvc, "json-stream@b.cn")

	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token,
		bytes.NewReader(chatBody(true)), roundBudgetHeaders(5000))
	body := testutil.ReadBody(t, resp)
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(body), "备用正文") || backupHits.Load() != 1 {
		t.Fatalf("来源回 JSON 时应换到备用来源：%d %q，备用尝试 %d 次", resp.StatusCode, body, backupHits.Load())
	}
	var quota struct {
		Used int64 `json:"used_points"`
	}
	env.c.JSON(http.MethodGet, "/v1/llm/quota", token, nil, &quota)
	want := 65 * peakMult(env.proxy.now())
	if quota.Used != want {
		t.Fatalf("被丢弃的整段响应仅记采购成本，用户只承担输入 49 加备用正文 4 × 4（乘峰谷倍率），预期 %d，得到 %d", want, quota.Used)
	}
}

// 被丢弃的响应缺少用量时也只按最终交付计量。
func TestHandlerBillsOnlyBackupDespiteMissingUsage(t *testing.T) {
	primary := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"id":"r","object":"response","output":[
			{"type":"message","content":[{"type":"output_text","text":"你好啊"}]}
		]}`)
	})
	env, _, backupHits := newPreludeTestServer(t, time.Second, primary, streamReply("备用正文"))
	token := signIn(t, env.authSvc, "json-stream-estimate@b.cn")

	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token,
		bytes.NewReader(chatBody(true)), roundBudgetHeaders(5000))
	body := testutil.ReadBody(t, resp)
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(body), "备用正文") || backupHits.Load() != 1 {
		t.Fatalf("来源回 JSON 时应换到备用来源：%d %q，备用尝试 %d 次", resp.StatusCode, body, backupHits.Load())
	}
	var quota struct {
		Used int64 `json:"used_points"`
	}
	env.c.JSON(http.MethodGet, "/v1/llm/quota", token, nil, &quota)
	want := 65 * peakMult(env.proxy.now())
	if quota.Used != want {
		t.Fatalf("被丢弃的响应缺少用量时也只按最终交付计量，预期 %d，得到 %d", want, quota.Used)
	}
}

// 故障页不向用户收费。
func TestHandlerDoesNotBillStreamFaultPage(t *testing.T) {
	primary := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		fmt.Fprint(w, "<html>Service temporarily unavailable</html>")
	})
	env, _, backupHits := newPreludeTestServer(t, time.Second, primary, streamReply("备用正文"))
	token := signIn(t, env.authSvc, "html-stream@b.cn")

	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token,
		bytes.NewReader(chatBody(true)), roundBudgetHeaders(5000))
	body := testutil.ReadBody(t, resp)
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(body), "备用正文") || backupHits.Load() != 1 {
		t.Fatalf("来源回页面时应换到备用来源：%d %q，备用尝试 %d 次", resp.StatusCode, body, backupHits.Load())
	}
	var quota struct {
		Used int64 `json:"used_points"`
	}
	env.c.JSON(http.MethodGet, "/v1/llm/quota", token, nil, &quota)
	want := 65 * peakMult(env.proxy.now())
	if quota.Used != want {
		t.Fatalf("故障页不向用户收费，预期 %d，得到 %d", want, quota.Used)
	}
}

// 图片按统一规格计量，忽略供应商报告的总量。
func TestHandlerReservesImagesByCountNotBytes(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"id":"r","object":"response","output":[{"type":"message","content":[{"type":"output_text","text":"好"}]}],"usage":{"total_tokens":10}}`)
	}))
	defer upstream.Close()

	cfg := baseConfig()
	// 北京时间工作日高峰 2 倍时预留为 2*(2098+4*4096)=36964，仍远低于按 base64 字节估算的 23 万+。
	cfg.DailyMicroYuan = 40000
	cfg.MaxRequestBytes = 2 << 20
	env := newTestServer(t, cfg, func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "only", upstream.URL, "sk")
		putModel(t, c, ModelRecord{Name: "zhixin-chat", Kind: KindChat, Routes: []Route{
			{ProviderID: "only", UpstreamModel: "m", SupportsImages: true},
		}})
	})
	token := signIn(t, env.authSvc, "image@b.cn")
	chat := map[string]any{"model": "zhixin-chat", "input": []any{
		map[string]any{"type": "message", "role": "user", "content": []any{
			map[string]any{"type": "input_text", "text": "看图"},
			map[string]any{
				"type":      "input_image",
				"image_url": "data:image/jpeg;base64," + strings.Repeat("A", 700_000),
			},
		}},
	}}

	if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", token, chat, nil); code != http.StatusOK {
		t.Fatalf("图片按张数估算后应放行，得到 %d", code)
	}
	var quota struct {
		Used int64 `json:"used_points"`
	}
	env.c.JSON(http.MethodGet, "/v1/llm/quota", token, nil, &quota)
	want := 2102 * peakMult(env.proxy.now())
	if quota.Used != want {
		t.Fatalf("图片按统一规格计量，忽略供应商报告的总量，预期 %d，得到 %d", want, quota.Used)
	}
}

// 上游支出包含免费和付费消耗。
func TestPostgresProviderIncludesAllUsage(t *testing.T) {
	ctx := context.Background()
	q := OpenTestStore(t, "u1", "u2")
	q.SetQuotaLimits(100, 1000, 1)
	const day = "2026-11-18"

	if got, err := q.Reserve(ctx, "u1", day, KindChat, "", 100); err != nil || got != 100 {
		t.Fatalf("第一次预留应为 100，得到 %d %v", got, err)
	}
	if err := q.Settle(ctx, "u1", day, KindChat, "", 100, 250, Usage{}, attemptOf(false)); err != nil {
		t.Fatalf("settle: %v", err)
	}
	if used, _ := q.Used(ctx, "u1", day, KindChat); used != 250 {
		t.Fatalf("账号用量应为 250，得到 %d", used)
	}
	if used, _ := q.InstanceUsed(ctx, day); used != 250 {
		t.Fatalf("采购账应包含全部 250，得到 %d", used)
	}
}

func ptr64(v int64) *int64 { return &v }

// TestRouteCostMicroYuan 核对 ADR-0072 的按路由单价成本微元计算：对话按未命中输入、
// 命中输入与输出三项乘各自单价累加后除以一百万四舍五入，嵌入只看输入单价，缺价
// 返回 false 且不溢出。
func TestRouteCostMicroYuan(t *testing.T) {
	chatRoute := Route{
		InputPrice:       ptr64(200_000),
		CachedInputPrice: ptr64(4_000),
		OutputPrice:      ptr64(800_000),
	}
	cost, ok := CostMicroYuan(KindChat, chatRoute, Usage{Input: 1500, Cached: 500, Output: 250})
	// 未命中 1000*200_000 + 命中 500*4_000 + 输出 250*800_000 = 402_000_000 -> 402 微元
	if !ok || cost != 402 {
		t.Fatalf("chat cost = (%d, %v), want (402, true)", cost, ok)
	}
	// 四舍五入边界：1*500_000 / 1_000_000 -> 1 微元
	if got, ok := CostMicroYuan(KindEmbedding, Route{InputPrice: ptr64(500_000)}, Usage{Input: 1}); !ok || got != 1 {
		t.Fatalf("embedding rounding cost = (%d, %v), want (1, true)", got, ok)
	}
	// 大数值不溢出 int64
	if got, ok := CostMicroYuan(KindChat, Route{
		InputPrice:       ptr64(1_000_000_000),
		CachedInputPrice: ptr64(1_000_000_000),
		OutputPrice:      ptr64(1_000_000_000),
	}, Usage{Input: 10_000_000, Cached: 0, Output: 10_000_000}); !ok || got != 20_000_000_000 {
		t.Fatalf("large cost = (%d, %v), want (20000000000, true)", got, ok)
	}
	// 缺价返回 false
	if got, ok := CostMicroYuan(KindChat, Route{InputPrice: ptr64(200_000)}, Usage{Input: 100, Output: 10}); ok || got != 0 {
		t.Fatalf("partial chat price should return (0, false), got (%d, %v)", got, ok)
	}
	if got, ok := CostMicroYuan(KindEmbedding, Route{}, Usage{Input: 100}); ok || got != 0 {
		t.Fatalf("missing embedding price should return (0, false), got (%d, %v)", got, ok)
	}
}

// 用户获得的结果按积分定价，供应商成本按每次尝试的上报计量。
func TestHandlerSeparatesSupplierCostFromUserPoints(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		if r.URL.Path == "/embeddings" {
			fmt.Fprint(w, `{"data":[{"index":0,"embedding":[0.1,0.2]}],"usage":{"prompt_tokens":1000,"total_tokens":1000}}`)
			return
		}
		fmt.Fprint(w, `{"id":"r","object":"response","output":[],"usage":{"input_tokens":1500,"input_tokens_details":{"cached_tokens":500},"output_tokens":250,"total_tokens":1750}}`)
	}))
	defer upstream.Close()

	cfg := baseConfig()
	env := newTestServer(t, cfg, func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "only", upstream.URL, "sk")
		putModel(t, c, ModelRecord{Name: "zhixin-chat", Kind: KindChat, Routes: []Route{
			{
				ProviderID: "only", UpstreamModel: "m-chat",
				InputPrice: ptr64(200_000), CachedInputPrice: ptr64(4_000), OutputPrice: ptr64(800_000),
			},
		}})
		putModel(t, c, ModelRecord{Name: "zhixin-embed", Kind: KindEmbedding, Routes: []Route{
			{ProviderID: "only", UpstreamModel: "m-embed", InputPrice: ptr64(500_000)},
		}})
	})
	token := signIn(t, env.authSvc, "cost-step2@b.cn")
	if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", token, map[string]any{
		"model": "zhixin-chat",
		"input": []any{map[string]any{"type": "message", "role": "user", "content": "hi"}},
	}, nil); code != http.StatusOK {
		t.Fatalf("chat status = %d", code)
	}
	if code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token, map[string]any{
		"model":   "zhixin-embed",
		"input":   []string{"hello"},
		"purpose": "document",
	}, nil); code != http.StatusOK {
		t.Fatalf("embed status = %d", code)
	}

	// 上游支出合计 902 微元，用户按已交付的嵌入输入计量。
	var quota struct {
		Used          int64 `json:"used_points"`
		EmbeddingUsed int64 `json:"embedding_used_points"`
	}
	env.c.JSON(http.MethodGet, "/v1/llm/quota", token, nil, &quota)
	if quota.Used != 1 || quota.EmbeddingUsed != 1 {
		t.Fatalf("空回答零分，完成嵌入按最小单位计一次，得到 %+v", quota)
	}

	records := env.log.routeUsage(t)
	if len(records) != 2 {
		t.Fatalf("应有两条路由用量的日志，得到 %+v", records)
	}
	gotCost := map[string]int64{}
	for _, row := range records {
		gotCost[usageString(t, row, "kind")] = usageInt(t, row, "cost_micro_yuan")
	}
	if gotCost[string(KindChat)] != 402 || gotCost[string(KindEmbedding)] != 500 {
		t.Fatalf("路由成本微元应为 chat=402 embed=500，得到 %+v", gotCost)
	}
}

func TestHandlerRejectsUnpricedRoute(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		t.Fatal("unpriced route must not call upstream")
	}))
	defer upstream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "only", upstream.URL, "sk")
		if err := c.PutModel(context.Background(), ModelRecord{UpdatedAt: time.Now(),
			Name: "zhixin-chat", Kind: KindChat, Enabled: true,
			Routes: []Route{{ProviderID: "only", UpstreamModel: "m", Enabled: true, Weight: 1}},
		}); err != nil {
			t.Fatal(err)
		}
	})
	token := signIn(t, env.authSvc, "unpriced@b.cn")
	if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", token, map[string]any{
		"model": "zhixin-chat",
		"input": []any{map[string]any{"type": "message", "role": "user", "content": "hi"}},
	}, nil); code != http.StatusServiceUnavailable {
		t.Fatalf("缺价路由不应参与转发，应回 503，得到 %d", code)
	}
}

// TestPointConversions 守住对外按积分报数的取整方向：合计向上取整，与核销按当天
// 累计向上取整同一方向；分用途保留一位小数；面值缺省时按 1（docs/积分规则.md）。
func TestPointConversions(t *testing.T) {
	for _, c := range []struct {
		micro, perPoint, points int64
		tenths                  float64
	}{
		{0, 2000, 0, 0},
		{1, 2000, 1, 0},
		{2000, 2000, 1, 1},
		{2001, 2000, 2, 1},
		{2900, 2000, 2, 1.5},
		{80000, 2000, 40, 40},
		{13, 0, 13, 13},
	} {
		if got := MicroYuanToPoints(c.micro, c.perPoint); got != c.points {
			t.Errorf("MicroYuanToPoints(%d, %d) = %d，应为 %d", c.micro, c.perPoint, got, c.points)
		}
		if got := MicroYuanToTenthPoints(c.micro, c.perPoint); got != c.tenths {
			t.Errorf("MicroYuanToTenthPoints(%d, %d) = %v，应为 %v", c.micro, c.perPoint, got, c.tenths)
		}
	}
	if got := PointsToMicroYuan(40, 2000); got != 80000 {
		t.Fatalf("40 分按 2000 微元一分应为 80000，得到 %d", got)
	}
}
