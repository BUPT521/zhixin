package llmproxy

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"math"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"testing/iotest"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/metrics"
)

type failingQuotaProxy struct {
	usedErr   error
	limitErr  error
	pointsErr error
	points    PointsView
}

type providerBudgetQuota struct {
	failingQuotaProxy
	limit int64
}

func (q *providerBudgetQuota) SetProviderBudget(limit int64) { q.limit = limit }

func TestProviderBudgetSharedByAppAndKey(t *testing.T) {
	q := &providerBudgetQuota{}
	p := NewRoutedHandler(config.LLMConfig{ProviderDailyMicroYuan: 100}, nil, q, q, time.UTC, slog.Default())
	if q.limit != 100 {
		t.Fatalf("limit=%d", q.limit)
	}
	for _, key := range []string{"", "key"} {
		r := httptest.NewRequest(http.MethodPost, "/", nil)
		r = r.WithContext(auth.WithPrincipal(r.Context(), auth.Principal{UserID: "u1", KeyID: key}))
		rec := httptest.NewRecorder()
		reason := p.quotaReason(&QuotaExceededError{Reason: QuotaReasonProvider}, key != "")
		p.writeQuotaExceeded(rec, r, "u1", "2026-12-23", KindChat, reason)
		if rec.Code != http.StatusTooManyRequests || !strings.Contains(rec.Body.String(), `"reason":"provider"`) || strings.Contains(rec.Body.String(), "points") {
			t.Fatalf("key=%q, status=%d, response=%s", key, rec.Code, rec.Body)
		}
	}
}

func (q failingQuotaProxy) Used(context.Context, string, string, Kind) (int64, error) {
	return 0, q.usedErr
}
func (q failingQuotaProxy) DailyLimit(context.Context, string) (int64, bool, error) {
	return 0, false, q.limitErr
}
func (q failingQuotaProxy) Reserve(context.Context, string, string, Kind, string, int64) (int64, error) {
	return 0, nil
}
func (q failingQuotaProxy) Settle(context.Context, string, string, Kind, string, int64, int64, Usage, SettleAttempt) error {
	return nil
}
func (q failingQuotaProxy) Points(context.Context, string, string) (PointsView, error) {
	return q.points, q.pointsErr
}
func (q failingQuotaProxy) PointCharges(context.Context, string, int) ([]PointCharge, error) {
	return nil, nil
}
func (q failingQuotaProxy) RefreshPoints(context.Context, string) (bool, error) { return false, nil }

func TestProxyHelpersAndErrorFormatting(t *testing.T) {
	log := slog.New(slog.NewJSONHandler(io.Discard, nil))
	cfg := config.LLMConfig{MaxRequestBytes: 64, MicroYuanPerPoint: 100, DailyMicroYuan: 500}
	fq := failingQuotaProxy{}
	p := NewRoutedHandler(cfg, NewRouter(nil, nil, log), fq, fq, time.UTC, log)
	p.SetMetrics(metrics.New(metrics.BuildInfo{}))

	// QuotaStatus 三处存储出错返回 500。
	callQuota := func(q failingQuotaProxy) *httptest.ResponseRecorder {
		p.quota, p.points = q, q
		r := httptest.NewRequest(http.MethodGet, "/v1/llm/quota", nil)
		r = r.WithContext(auth.WithPrincipal(r.Context(), auth.Principal{UserID: "u1"}))
		rec := httptest.NewRecorder()
		p.QuotaStatus(rec, r)
		return rec
	}
	if rec := callQuota(failingQuotaProxy{usedErr: errors.New("u")}); rec.Code != 500 {
		t.Fatalf("Used 出错期望 500，得到 %d", rec.Code)
	}
	if rec := callQuota(failingQuotaProxy{limitErr: errors.New("l")}); rec.Code != 500 {
		t.Fatalf("DailyLimit 出错期望 500，得到 %d", rec.Code)
	}
	if rec := callQuota(failingQuotaProxy{pointsErr: errors.New("p")}); rec.Code != 500 {
		t.Fatalf("Points 出错期望 500，得到 %d", rec.Code)
	}
	if rec := callQuota(failingQuotaProxy{points: PointsView{ChargedKnown: true, Charged: 2, RemainingKnown: true, Remaining: 8}}); rec.Code != 200 {
		t.Fatalf("正常 QuotaStatus 期望 200，得到 %d", rec.Code)
	}

	// writeQuotaExceeded 与 writeUpstreamTimeout。
	for _, reason := range []QuotaReason{QuotaReasonAccount, QuotaReasonPoints, QuotaReasonPolicy, QuotaReasonConsent, QuotaReasonSyncing} {
		rec := httptest.NewRecorder()
		r := httptest.NewRequest(http.MethodPost, "/v1/llm/responses", nil)
		p.quota = failingQuotaProxy{}
		p.writeQuotaExceeded(rec, r, "u1", "2026-12-22", KindChat, reason)
		if rec.Code != http.StatusTooManyRequests {
			t.Errorf("reason=%s 期望 429，得到 %d", reason, rec.Code)
		}
	}
	rec := httptest.NewRecorder()
	p.quota = failingQuotaProxy{usedErr: errors.New("u")}
	p.writeQuotaExceeded(rec, httptest.NewRequest(http.MethodPost, "/", nil), "u1", "2026-12-22", KindChat, QuotaReasonAccount)
	if rec.Code != 500 {
		t.Fatalf("writeQuotaExceeded Used 失败期望 500，得到 %d", rec.Code)
	}
	rec = httptest.NewRecorder()
	p.quota = failingQuotaProxy{limitErr: errors.New("l")}
	p.writeQuotaExceeded(rec, httptest.NewRequest(http.MethodPost, "/", nil), "u1", "2026-12-22", KindChat, QuotaReasonAccount)
	if rec.Code != 500 {
		t.Fatalf("writeQuotaExceeded DailyLimit 失败期望 500，得到 %d", rec.Code)
	}
	if got := quotaReasonOf(errors.New("other")); got != QuotaReasonAccount {
		t.Fatalf("非额度错误期望 account，得到 %s", got)
	}
	rec = httptest.NewRecorder()
	writeUpstreamTimeout(rec, httptest.NewRequest(http.MethodPost, "/", nil), 5*time.Second)
	if rec.Code != http.StatusGatewayTimeout || !strings.Contains(rec.Body.String(), "5s") {
		t.Fatalf("writeUpstreamTimeout(5s) 不符: %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	writeUpstreamTimeout(rec, httptest.NewRequest(http.MethodPost, "/", nil), 0)
	if rec.Code != http.StatusGatewayTimeout {
		t.Fatalf("writeUpstreamTimeout(0) 不符: %d", rec.Code)
	}

	// readBody 三类错误分支。
	rec = httptest.NewRecorder()
	if _, ok := p.readBody(rec, httptest.NewRequest(http.MethodPost, "/", strings.NewReader(strings.Repeat("a", 100)))); ok || rec.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("超大 body 期望 413，得到 %d", rec.Code)
	}
	rec = httptest.NewRecorder()
	if _, ok := p.readBody(rec, httptest.NewRequest(http.MethodPost, "/", iotest.ErrReader(errors.New("rd")))); ok || rec.Code != http.StatusBadRequest {
		t.Fatalf("读取失败期望 400，得到 %d", rec.Code)
	}
	rec = httptest.NewRecorder()
	if _, ok := p.readBody(rec, httptest.NewRequest(http.MethodPost, "/", strings.NewReader("null"))); ok || rec.Code != http.StatusBadRequest {
		t.Fatalf("null body 期望 400，得到 %d", rec.Code)
	}

	// requestBytes / backgroundLimit / roundDeadline / responseTimeout / responsesOutputLimit / functionToolsOnly。
	if n := (&Proxy{cfg: config.LLMConfig{MaxRequestBytes: 0}}).requestBytes(httptest.NewRequest(http.MethodPost, "/", nil)); n != 0 {
		t.Fatalf("MaxRequestBytes<=0 期望 0，得到 %d", n)
	}
	bigReq := httptest.NewRequest(http.MethodPost, "/", nil)
	bigReq.ContentLength = 999
	if n := p.requestBytes(bigReq); n != 2*cfg.MaxRequestBytes {
		t.Fatalf("ContentLength 越界应按上限双倍计算，得到 %d", n)
	}
	if got := p.backgroundLimit(); got != 0 {
		t.Fatalf("maxPerUser<=0 期望 0，得到 %d", got)
	}
	neg := int64(-10)
	now := time.Date(2026, 12, 22, 12, 0, 0, 0, time.UTC)
	p.now = func() time.Time { return now }
	if !p.roundDeadline(&neg).Equal(now) {
		t.Fatal("负预算应截断为 now")
	}
	if d, from := p.responseTimeout(now.Add(time.Second)); d != time.Second || !from {
		t.Fatalf("无 StreamTotalTimeout 时应采用 deadline: %v %v", d, from)
	}
	fields := map[string]json.RawMessage{"max_output_tokens": json.RawMessage(`"bad"`)}
	if out, err := responsesOutputLimit(fields, true); err != nil || out != maxOutputTokens {
		t.Fatalf("lenient 非法值应回落上限: %d %v", out, err)
	}
	fields["max_output_tokens"] = json.RawMessage(`1`)
	if out, err := responsesOutputLimit(fields, true); err != nil || out != minOutputTokens {
		t.Fatalf("lenient 过小值应截断为下限: %d %v", out, err)
	}
	if functionToolsOnly(json.RawMessage(`null`)) || functionToolsOnly(json.RawMessage(`[{"type":"code"}]`)) {
		t.Fatal("null 或非 function 工具应返回 false")
	}
	if !functionToolsOnly(json.RawMessage(`[{"type":"function"}]`)) {
		t.Fatal("纯 function 工具应返回 true")
	}
	// findModel 空快照返回 503。
	rec = httptest.NewRecorder()
	if m := p.findModel(rec, httptest.NewRequest(http.MethodPost, "/", nil), map[string]json.RawMessage{}, KindChat); m != nil || rec.Code != 503 {
		t.Fatalf("空快照 findModel 期望 503，得到 %d", rec.Code)
	}
}

func TestProxyUsageResponseAndStreamHelpers(t *testing.T) {
	// usageEnvelope 各边界。
	var empty usageEnvelope
	if in, ca, rep := empty.input(); in != 0 || ca != 0 || rep {
		t.Fatal("nil Usage 应返回零值")
	}
	if empty.tokens(KindChat) != 0 || empty.usage(KindChat) != (Usage{}) {
		t.Fatal("nil Usage tokens/usage 应返回零值")
	}
	var env usageEnvelope
	_ = json.Unmarshal([]byte(`{"usage":{"input_tokens":5,"output_tokens":7,"input_tokens_details":{"cached_tokens":99}}}`), &env)
	if in, ca, rep := env.input(); in != 5 || ca != 5 || !rep {
		t.Fatalf("cached 超出 input 应截断: %d %d %v", in, ca, rep)
	}
	if tok := env.tokens(KindChat); tok != 12 {
		t.Fatalf("无 total_tokens 时应相加，得到 %d", tok)
	}
	_ = json.Unmarshal([]byte(`{"usage":{"input_tokens":5,"input_tokens_details":{"cached_tokens":-2}}}`), &env)
	if _, ca, _ := env.input(); ca != 0 {
		t.Fatalf("负 cached 应归零，得到 %d", ca)
	}
	_ = json.Unmarshal([]byte(`{"usage":{"input_tokens":0,"input_tokens_details":{"cached_tokens":2}}}`), &env)
	if _, _, rep := env.input(); rep {
		t.Fatal("input<=0 时不应标记 cached reported")
	}

	// parseResponseObject / responseEnd / firstOutputTimeoutError / streamWriteTimeout。
	if _, err := parseResponseObject([]byte("{")); err == nil {
		t.Fatal("非法 JSON 应失败")
	}
	if _, err := parseResponseObject([]byte(`{"status":"ok"}`)); err == nil {
		t.Fatal("缺少字段应失败")
	}
	if responseEnd("incomplete", incompleteDetails{Reason: "content_filter"}) != responseIncomplete {
		t.Fatal("非 max_output_tokens 的 incomplete 应返回 responseIncomplete")
	}
	if responseEnd("mystery", incompleteDetails{}) != responseIncomplete {
		t.Fatal("未知状态应返回 responseIncomplete")
	}
	if s := (&firstOutputTimeoutError{timeout: time.Second}).Error(); !strings.Contains(s, "1s") {
		t.Fatalf("firstOutputTimeoutError.Error 不符: %q", s)
	}
	now := time.Date(2026, 12, 22, 12, 0, 0, 0, time.UTC)
	p := &Proxy{cfg: config.LLMConfig{StreamWriteTimeout: 5 * time.Second}}
	if d := p.streamWriteTimeout(func() time.Time { return now }, now.Add(-time.Second)); d != time.Millisecond {
		t.Fatalf("deadline 已过期望 1ms，得到 %v", d)
	}
	if d := p.streamWriteTimeout(func() time.Time { return now }, now.Add(2*time.Second)); d != 2*time.Second {
		t.Fatalf("left < d 期望 2s，得到 %v", d)
	}
	if d := (&Proxy{}).streamWriteTimeout(func() time.Time { return now }, now); d != 0 {
		t.Fatalf("无配置期望 0，得到 %v", d)
	}
}

func TestAttemptsMeteringBillingQuotaAndRequestAdapters(t *testing.T) {
	// billing.go 边界。
	sc := SplitCost{App: 100, Key: 50}
	if sc.Total() != 150 || sc.Chargeable(200, false) != 50 || sc.Chargeable(60, true) != 90 {
		t.Fatalf("SplitCost 计算不符: total=%d", sc.Total())
	}
	p0, pHigh := int64(0), int64(math.MaxInt64)
	if hasNonZeroPrice(KindEmbedding, Route{InputPrice: &p0}) {
		t.Fatal("零价嵌入路由不应视为非零")
	}
	if got := costFromTerms([2]int64{math.MaxInt64, pHigh}); got != math.MaxInt64 {
		t.Fatalf("溢出应返回 MaxInt64，得到 %d", got)
	}

	// quota.go 边界。
	if s := (&QuotaExceededError{Reason: QuotaReasonPoints}).Error(); !strings.Contains(s, "points") {
		t.Fatalf("QuotaExceededError.Error 不符: %q", s)
	}
	// metering.go 边界。
	if _, err := (attemptBudget(nil)).start(liveRoute{}, Usage{}, true); err != nil {
		t.Fatalf("nil budget 应直接成功，得到 %v", err)
	}
	if s := (quotaReservationError{cause: errors.New("boom")}).Error(); s != "boom" {
		t.Fatalf("quotaReservationError.Error 不符: %q", s)
	}
	r1 := attemptResult{notSent: true}
	if _, ok := settledUsage(KindChat, Usage{Input: 10}, &r1); ok {
		t.Fatal("notSent 应返回 ok=false")
	}
	r2 := attemptResult{unbilled: true}
	if _, ok := settledUsage(KindChat, Usage{Input: 10}, &r2); ok {
		t.Fatal("unbilled 应返回 ok=false")
	}
	r3 := attemptResult{}
	if _, ok := settledUsage(KindEmbedding, Usage{Input: 10}, &r3); ok {
		t.Fatal("无 usage 嵌入应返回 ok=false")
	}
	r4 := attemptResult{outputEstimate: 4}
	if u, ok := settledUsage(KindChat, Usage{Input: 10}, &r4); !ok || u.Input != 10 || u.Output != 4 {
		t.Fatalf("无 usage 聊天带 outputEstimate 不符: %+v %v", u, ok)
	}

	// attempts.go: beginAttempt / finishAttempt。
	log := slog.New(slog.NewJSONHandler(io.Discard, nil))
	p := NewRoutedHandler(config.LLMConfig{}, NewRouter(nil, nil, log), failingQuotaProxy{}, nil, time.UTC, log)
	rt := liveRoute{Route: Route{ProviderID: "p1", UpstreamModel: "m1", Enabled: true}, Provider: &liveProvider{ProviderRecord: ProviderRecord{ID: "p1", Enabled: true}}}
	m := &liveModel{ModelRecord: ModelRecord{Name: "chat", Kind: KindChat, Enabled: true}}
	var trace []api.AdminProbeAttempt
	plan := &attemptPlan{model: m, trace: &trace}
	cctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, _, err := p.beginAttempt(cctx, plan, rt, Usage{}); !errors.Is(err, context.Canceled) {
		t.Fatalf("已取消 ctx 应返回 Canceled，得到 %v", err)
	}
	plan.reserve = func(liveRoute, Usage, bool) (finishAttempt, error) { return nil, errors.New("res err") }
	if _, _, err := p.beginAttempt(t.Context(), plan, rt, Usage{}); err == nil {
		t.Fatal("reserve 失败应返回错误")
	}
	plan.reserve = func(liveRoute, Usage, bool) (finishAttempt, error) { return func(attemptResult) {}, nil }
	att, ok, err := p.beginAttempt(t.Context(), plan, rt, Usage{})
	if err != nil || !ok {
		t.Fatalf("beginAttempt 正常应成功: %v %v", ok, err)
	}
	p.finishAttemptStopped(plan, att, http.StatusBadGateway, Usage{}, true, healthOutcome{scope: sourceFailure, reason: "401"})
	if !plan.skipSources["p1"] || len(trace) != 1 || trace[0].Status == nil || trace[0].Error == nil {
		t.Fatalf("finishAttempt 应记录 skipSources 与 trace: skip=%v trace=%+v", plan.skipSources, trace)
	}

	// responses_request.go 边界。
	if got := clientReasoningEffort(json.RawMessage(`"unknown"`), nil); got != "" {
		t.Fatalf("未知 reasoning_effort 应返回空，得到 %q", got)
	}
	if got := clientReasoningEffort(json.RawMessage(`"high"`), json.RawMessage(`{"type":"disabled"}`)); got != "none" {
		t.Fatalf("thinking disabled 应返回 none，得到 %q", got)
	}
	if got := clientReasoningEffort(json.RawMessage(`"none"`), json.RawMessage(`{"type":"enabled"}`)); got != "high" {
		t.Fatalf("thinking enabled 应覆盖 none 为 high，得到 %q", got)
	}
	if got := clientReasoningEffort(json.RawMessage(`"ultra"`), nil); got != "max" {
		t.Fatalf("ultra 应映射为 max，得到 %q", got)
	}
	if got := clientReasoningEffort(json.RawMessage(`"ultra"`), json.RawMessage(`{"type":"disabled"}`)); got != "none" {
		t.Fatalf("thinking disabled 应覆盖 ultra 为 none，得到 %q", got)
	}
	opts := map[string]json.RawMessage{"text": json.RawMessage(`"not-obj"`)}
	fillResponseOption(opts, "text", "format", json.RawMessage(`{"type":"text"}`))
	if string(opts["text"]) != `"not-obj"` {
		t.Fatal("已有非对象字段不应覆盖")
	}
	ds := map[string]json.RawMessage{"text": json.RawMessage(`{"verbosity":"low"}`), "reasoning": json.RawMessage(`123`)}
	adaptDeepSeekObject(ds, "text", "verbosity")
	adaptDeepSeekObject(ds, "reasoning", "summary")
	if _, exists := ds["text"]; exists {
		t.Fatal("删掉唯一字段后应删除整个对象")
	}
	dsUltra := map[string]json.RawMessage{"reasoning": json.RawMessage(`{"effort":"ultra","summary":"auto"}`)}
	adaptDeepSeekObject(dsUltra, "reasoning", "summary")
	if string(dsUltra["reasoning"]) != `{"effort":"max"}` {
		t.Fatalf("DeepSeek 适配应将 ultra 换算为 max 并移除 summary，得到 %s", dsUltra["reasoning"])
	}

	// capabilities.go 边界。
	if need := requiredCapabilities(map[string]json.RawMessage{"input": json.RawMessage(`"hi"`)}); need.images {
		t.Fatal("字符串 input 不应要求图片")
	}
	if contentHasImage(json.RawMessage(`[{bad`)) {
		t.Fatal("非法 JSON 数组不应判定含图片")
	}
	if d := capabilityDetail(capabilities{images: true, tools: true}); !strings.Contains(d, "images and tool calls") {
		t.Fatalf("capabilityDetail 双能力不符: %q", d)
	}
}
