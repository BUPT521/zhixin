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

// paidOpenQuota 模拟购买积分充足，按密钥统计仍走真实存储。
type paidOpenQuota struct{ llmproxy.QuotaStore }

func (q paidOpenQuota) Reserve(ctx context.Context, userID, day string, kind llmproxy.Kind, keyID string, want int64) (int64, error) {
	if keyID != "" {
		// 替身没有在数据库写预留，结算只记实际用量。
		return 0, nil
	}
	return q.QuotaStore.Reserve(ctx, userID, day, kind, keyID, want)
}

// 开放门替身未登记在途预留，结算时也不绑定该编号。真实的预留与回执在 pg 集成用例核对。
func (q paidOpenQuota) Settle(ctx context.Context, userID, day string, kind llmproxy.Kind, keyID string, reserved, actual int64, usage llmproxy.Usage, attempt llmproxy.SettleAttempt) error {
	if keyID != "" {
		ctx = context.Background()
	}
	return q.QuotaStore.Settle(ctx, userID, day, kind, keyID, reserved, actual, usage, attempt)
}

// SetQuotaLimits 把装配时注入的额度上限转给真实存储：接口类型的嵌入不会把未导出
// 接口要求的方法带进来，漏掉它会让免费额度停在 0，等于不限制。
func (q paidOpenQuota) SetQuotaLimits(dailyMicroYuan, _, microYuanPerPoint int64) {
	if setter, ok := q.QuotaStore.(interface {
		SetQuotaLimits(int64, int64, int64)
	}); ok {
		setter.SetQuotaLimits(dailyMicroYuan, 0, microYuanPerPoint)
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

// TestOpenGateUsesPurchasedPointsOnly 在完整装配下核对购买积分与每日免费额度分别计量。
func TestOpenGateUsesPurchasedPointsOnly(t *testing.T) {
	provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"id":"r","object":"response","status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"input_tokens":2,"output_tokens":1,"total_tokens":3}}`)
	}))
	defer provider.Close()
	h := newPaidOpenHarness(t, map[string]string{
		"ZHIXIN_ADMIN_TOKEN":           testAdminToken,
		"ZHIXIN_LLM_DAILY_FREE_POINTS": "1",
	})
	h.configureModel(provider.URL+"/v1", "zhixin-chat")
	token, userID := h.seedAccount("open-paid@b.cn", true)
	keyRecord, key := issueKey(t, h, token, "脚本")
	chat := map[string]any{"model": "zhixin-chat", "input": []any{}, "max_output_tokens": 16}
	day := quotaDay(t, h, token)
	quotaUsed := func() int64 {
		t.Helper()
		used, err := h.stores.Quota.Used(t.Context(), userID, day, "")
		if err != nil {
			t.Fatal(err)
		}
		return used
	}
	if code := h.json("POST", "/v1/llm/responses", token, chat, nil); code != http.StatusOK {
		t.Fatalf("app chat: %d", code)
	}
	appUnits := quotaUsed()
	if appUnits <= 0 {
		t.Fatal("应按交付的回答收取积分")
	}
	for range 2 {
		if code := h.json("POST", "/v1/open/responses", key, chat, nil); code != http.StatusOK {
			t.Fatalf("open chat: %d", code)
		}
	}
	if got := quotaUsed(); got != 3*appUnits {
		t.Fatalf("同一回答在两种入口的单价应当一致，应用用量 %d，总用量 %d", appUnits, got)
	}
	// 预留超过 1 积分，应用门不能无授权使用购买积分。
	chat["max_output_tokens"] = 3000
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
	if openRow == nil || openRow.Chat.Attempts != 2 || openRow.Chat.CostMicroYuan != 2*appUnits {
		t.Fatalf("开放门应记两次，合计 %d 个积分单位，得到 %+v", 2*appUnits, report.Keys)
	}

	// 开放门只看购买积分：同一个账号在应用门被免费额度挡住时，开放门照常放行。
	if code := h.json("POST", "/v1/open/responses", key, chat, nil); code != http.StatusOK {
		t.Fatalf("开放门只按购买积分放行，得到 %d", code)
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
