package server

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
)

// paidOpenQuota 让开放门的预留按购买积分放行：完整装配的用例没有开通即刻收，
// 这个替身假装余额充足；结算仍交给真实存储，开放门的用量照常落库，实例的免费
// 成本预算也照常判断。免费额度与积分余额的判定本身由 internal/store/pg 的用例
// 覆盖（ADR-0156 决定 4）。
type paidOpenQuota struct{ llmproxy.QuotaStore }

func (q paidOpenQuota) Reserve(ctx context.Context, userID, day string, kind llmproxy.Kind, keyID string, want int64) (int64, error) {
	if keyID != "" {
		// 替身没有在数据库写预留，结算只记实际用量。
		return 0, nil
	}
	return q.QuotaStore.Reserve(ctx, userID, day, kind, keyID, want)
}

// SetQuotaLimits 把装配时注入的额度上限转给真实存储：接口类型的嵌入不会把未导出
// 接口要求的方法带进来，漏掉它会让免费额度与实例预算停在 0，等于不限制。
func (q paidOpenQuota) SetQuotaLimits(dailyMicroYuan, instanceDailyMicroYuan, microYuanPerPoint int64) {
	if setter, ok := q.QuotaStore.(interface {
		SetQuotaLimits(int64, int64, int64)
	}); ok {
		setter.SetQuotaLimits(dailyMicroYuan, instanceDailyMicroYuan, microYuanPerPoint)
	}
}

// KeyUsage 把管理后台按密钥的对账读取转给真实存储：这是与额度并列的另一个窄
// 接口，接口类型的嵌入不会把它带进来，漏掉时后台的“按密钥计费”回 503。
func (q paidOpenQuota) KeyUsage(ctx context.Context, from, to, userID string) ([]llmproxy.KeyUsage, error) {
	if store, ok := q.QuotaStore.(llmproxy.KeyUsageStore); ok {
		return store.KeyUsage(ctx, from, to, userID)
	}
	return nil, nil
}

// newPaidOpenHarness 装配一个开放门放行购买积分的实例。
func newPaidOpenHarness(t *testing.T, env map[string]string) *harness {
	t.Helper()
	return newHarnessWithStores(t, env, func(stores *Stores) {
		stores.Quota = paidOpenQuota{QuotaStore: stores.Quota}
	})
}

// quotaDay 返回额度接口使用的自然日字符串。
func quotaDay(t *testing.T, h *harness, token string) string {
	t.Helper()
	var q struct {
		Day string `json:"day"`
	}
	if code := h.json("GET", "/v1/llm/quota", token, nil, &q); code != http.StatusOK {
		t.Fatalf("quota: %d", code)
	}
	if q.Day == "" {
		t.Fatal("额度接口没有返回 day")
	}
	return q.Day
}

// TestOpenGateUsesPurchasedPointsOnly 在完整装配下核对开放门的计费口径：不享每日
// 免费积分、不占实例的免费成本预算（llm_instance_usage），用量按密钥落库；应用门
// 的免费额度只由自己的用量消耗（ADR-0156 决定 4）。
func TestOpenGateUsesPurchasedPointsOnly(t *testing.T) {
	provider, _ := fakeProvider(t)
	// 面值设为 1 微元一分，额度接口按积分报的用量与结算的成本微元相同，便于逐微元核对。
	// 免费额度 100 分（100 微元）；一次聊天按 total_tokens=3 结算 3 微元，请求把输出
	// 上限压到 16，预留是输入 32 加输出 16 共 48 微元，免费额度因此够放行十来次。
	h := newPaidOpenHarness(t, map[string]string{
		"ZHIXIN_ADMIN_TOKEN":           testAdminToken,
		"ZHIXIN_MICRO_YUAN_PER_POINT":  "1",
		"ZHIXIN_LLM_DAILY_FREE_POINTS": "100",
	})
	h.configureModel(provider.URL+"/v1", "zhixin-chat")
	token, _ := h.seedAccount("open-paid@b.cn", true)
	keyRecord, key := issueKey(t, h, token, "脚本")
	chat := map[string]any{"model": "zhixin-chat", "input": []any{}, "max_output_tokens": 16}

	quotaUsed := func() int64 {
		t.Helper()
		var q struct {
			Used int64 `json:"used_points"`
		}
		if code := h.json("GET", "/v1/llm/quota", token, nil, &q); code != http.StatusOK {
			t.Fatalf("quota: %d", code)
		}
		return q.Used
	}
	day := quotaDay(t, h, token)
	instanceUsed := func() int64 {
		t.Helper()
		used, err := h.stores.Quota.InstanceUsed(t.Context(), day)
		if err != nil {
			t.Fatalf("instance used: %v", err)
		}
		return used
	}

	// 应用门一次 3 微元，开放门两次 6 微元：账号合计 9，免费额度（100）只被应用门
	// 的 3 微元占用。
	if code := h.json("POST", "/v1/llm/responses", token, chat, nil); code != http.StatusOK {
		t.Fatalf("app chat: %d", code)
	}
	for range 2 {
		if code := h.json("POST", "/v1/open/responses", key, chat, nil); code != http.StatusOK {
			t.Fatalf("open chat: %d", code)
		}
	}
	if got := quotaUsed(); got != 9 {
		t.Fatalf("账号当天用量应为 3+3+3=9，得到 %d", got)
	}

	// 实例的免费成本预算只累计应用门免费额度内的部分：开放门的 6 微元不进这本账。
	if instance := instanceUsed(); instance != 3 {
		t.Fatalf("实例账本只应记应用门的 3 微元，得到 %d", instance)
	}

	// 应用门自己还能用到 54 微元（18 次），免费额度还剩 46 微元、够下一次 48 微元的
	// 预留；如果开放门的 6 微元也算进免费额度，第 18 次就只有 43 微元可用，会被回 429。
	for range 17 {
		if code := h.json("POST", "/v1/llm/responses", token, chat, nil); code != http.StatusOK {
			t.Fatalf("app chat within free allowance: %d", code)
		}
	}
	if got := quotaUsed(); got != 60 {
		t.Fatalf("账号当天用量应为 18×3+2×3=60，得到 %d", got)
	}
	// 应用门自己的用量到 54，下一次预留要 48 微元而免费额度只剩 46，要动购买积分；
	// 没有开通收款也没有积分副本，回 429。
	var p problem
	if code := h.json("POST", "/v1/llm/responses", token, chat, &p); code != http.StatusTooManyRequests {
		t.Fatalf("应用门超出免费额度应回 429（开放门用量不占免费额度），得到 %d", code)
	}
	if p.Code != "quota_exceeded" {
		t.Fatalf("错误码应为 quota_exceeded，得到 %+v", p)
	}

	// 后台按密钥的视图里能看到开放门的两次调用与成本，应用门的调用不计入密钥行。
	var report api.AdminKeyUsageReport
	if code := h.json("GET", "/admin/v1/key-usage?days=1", testAdminToken, nil, &report); code != http.StatusOK {
		t.Fatalf("key usage: %d", code)
	}
	var openRow *api.AdminKeyUsage
	for i := range report.Keys {
		if report.Keys[i].KeyId == keyRecord {
			openRow = &report.Keys[i]
		}
	}
	if openRow == nil || openRow.Chat.Attempts != 2 || openRow.Chat.CostMicroYuan != 6 {
		t.Fatalf("开放门应记两次、6 微元，得到 %+v", report.Keys)
	}

	// 开放门只看购买积分：同一个账号在应用门被免费额度挡住时，开放门照常放行。
	if code := h.json("POST", "/v1/open/responses", key, chat, nil); code != http.StatusOK {
		t.Fatalf("开放门只按购买积分放行，得到 %d", code)
	}
	// 开放门的用量与结算都不动实例的免费成本预算：实例账本停在应用门自己的 54 微元。
	if instance := instanceUsed(); instance != 54 {
		t.Fatalf("实例账本只应记应用门的 54 微元，得到 %d", instance)
	}
}

// TestOpenGateWithoutBalanceIsQuotaExceeded 核对过渡期的真实状态：没有开通收款、
// 没有购买积分余额时，开放门直接回 429 quota_exceeded（reason: points），不消耗
// 请求体之后的任何资源，也不留下用量（ADR-0156 决定 4）。
func TestOpenGateWithoutBalanceIsQuotaExceeded(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		t.Errorf("没有购买积分时不应调用上游")
		w.WriteHeader(http.StatusInternalServerError)
	}))
	defer upstream.Close()

	h := newHarness(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken})
	h.configureModel(upstream.URL+"/v1", "zhixin-chat")
	token, _ := h.seedAccount("open-broke@b.cn", true)
	_, key := issueKey(t, h, token, "脚本")

	var p problem
	if code := h.json("POST", "/v1/open/responses", key,
		map[string]any{"model": "zhixin-chat", "input": []any{}}, &p); code != http.StatusTooManyRequests {
		t.Fatalf("没有购买积分时应回 429，得到 %d", code)
	}
	if p.Code != "quota_exceeded" || p.Extra["reason"] != "points" {
		t.Fatalf("错误码应为 quota_exceeded、reason 为 points，得到 %+v", p)
	}

	// 应用门没有留下任何用量：开放门的尝试在预留阶段就被拒绝。
	var q struct {
		Used int64 `json:"used_points"`
	}
	if code := h.json("GET", "/v1/llm/quota", token, nil, &q); code != http.StatusOK || q.Used != 0 {
		t.Fatalf("被拒的开放门请求不应留下用量：%d %+v", code, q)
	}
}

// TestOpenGateFailuresAppearInKeyUsage 核对失败的开放门调用留得下记录：来源拒绝
// 之后 token 记 0、账号额度不动，但后台“按密钥计费”看得到这次尝试与它的失败，
// 而不是显示“所选范围内没有密钥调用记录”（ADR-0083）。
func TestOpenGateFailuresAppearInKeyUsage(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusBadRequest)
		fmt.Fprint(w, `{"error":{"message":"bad"}}`)
	}))
	defer upstream.Close()

	h := newPaidOpenHarness(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken})
	h.configureModel(upstream.URL+"/v1", "zhixin-chat")
	token, _ := h.seedAccount("open-fails@b.cn", true)
	keyRecord, key := issueKey(t, h, token, "脚本")

	for range 2 {
		if code := h.json("POST", "/v1/open/responses", key,
			map[string]any{"model": "zhixin-chat", "input": []any{}}, nil); code != http.StatusBadRequest {
			t.Fatalf("来源拒绝时应把 400 交给调用方，得到 %d", code)
		}
	}
	// 失败不扣额度。
	var q struct {
		Used int64 `json:"used_points"`
	}
	if code := h.json("GET", "/v1/llm/quota", token, nil, &q); code != http.StatusOK || q.Used != 0 {
		t.Fatalf("失败不应扣额度：%d %+v", code, q)
	}

	// 后台按密钥的视图里能看到这两次尝试与两次失败。
	var report api.AdminKeyUsageReport
	if code := h.json("GET", "/admin/v1/key-usage?days=1", testAdminToken, nil, &report); code != http.StatusOK {
		t.Fatalf("key usage: %d", code)
	}
	var row *api.AdminKeyUsage
	for i := range report.Keys {
		if report.Keys[i].KeyId == keyRecord {
			row = &report.Keys[i]
		}
	}
	if row == nil || row.Chat.Attempts != 2 || row.Chat.Failures != 2 || row.Chat.CostMicroYuan != 0 {
		t.Fatalf("应记 2 次尝试、2 次失败、0 微元，得到 %+v", report.Keys)
	}
}
