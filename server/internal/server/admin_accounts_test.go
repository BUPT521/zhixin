package server

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
)

// TestAdminAccountManagement 在完整装配下核对账号管理的三条路径：搜索与分页、
// 调整额度之后账号自己的额度接口跟着变化，以及注销之后账号、会话与覆盖值一起
// 消失。管理令牌与账号令牌不能互用这一条也在末尾核对。
func TestAdminAccountManagement(t *testing.T) {
	h := newHarness(t, map[string]string{
		"ZHIXIN_ADMIN_TOKEN":           testAdminToken,
		"ZHIXIN_LLM_DAILY_FREE_POINTS": "40",
	})
	admin := func(method, path string, in, out any, want int) {
		t.Helper()
		if code := h.json(method, path, testAdminToken, in, out); code != want {
			t.Fatalf("%s %s: got %d, want %d", method, path, code, want)
		}
	}
	tokenA, idA := h.register("account-a@example.test")
	tokenB, idB := h.seedAccount("account-b@example.test", false)
	h.markContactVerified(idA)

	var list api.AdminAccountList
	admin("GET", "/admin/v1/accounts", nil, &list, http.StatusOK)
	if list.Total != 2 || len(list.Data) != 2 || list.Limit != 20 || list.Offset != 0 {
		t.Fatalf("account list: %+v", list)
	}
	byID := map[string]api.AdminAccount{}
	for _, account := range list.Data {
		byID[account.Id] = account
	}
	a, ok := byID[idA]
	if !ok || len(a.Identities) != 1 || a.Identities[0].Identifier != "account-a@example.test" ||
		!a.Identities[0].Verified || a.Quota.DailyPoints != 40 ||
		a.Quota.DefaultDailyPoints != 40 || a.Quota.DailyPointsOverride != nil || a.Usage != nil {
		t.Fatalf("account a: %+v", a)
	}
	if b := byID[idB]; b.Identities[0].Verified {
		t.Fatalf("account b should stay unverified: %+v", b)
	}

	// 搜索按邮箱片段与账号编号都命中，分页参数越界直接拒绝而不是悄悄截断。
	for _, tc := range []struct {
		query string
		id    string
	}{
		{"ACCOUNT-A@", idA},
		{idB[:8], idB},
		{"no-such-user", ""},
	} {
		var found api.AdminAccountList
		admin("GET", "/admin/v1/accounts?query="+url.QueryEscape(tc.query), nil, &found, http.StatusOK)
		if tc.id == "" {
			if found.Total != 0 || len(found.Data) != 0 {
				t.Fatalf("query %q should match nothing: %+v", tc.query, found)
			}
			continue
		}
		if found.Total != 1 || len(found.Data) != 1 || found.Data[0].Id != tc.id {
			t.Fatalf("query %q: %+v", tc.query, found)
		}
	}
	admin("GET", "/admin/v1/accounts?limit=101", nil, nil, http.StatusBadRequest)
	admin("GET", "/admin/v1/accounts?offset=-1", nil, nil, http.StatusBadRequest)

	var detail api.AdminAccount
	admin("GET", "/admin/v1/accounts/"+idA, nil, &detail, http.StatusOK)
	if detail.Id != idA || detail.Usage == nil || detail.Usage.ChatMicroYuan != 0 ||
		detail.Usage.EmbeddingMicroYuan != 0 || detail.Usage.Day.Time.IsZero() {
		t.Fatalf("account detail: %+v", detail)
	}
	// 测试实例未启用即刻收：积分一节照常返回，但只说明这个实例没有开通收款，账号
	// 还没有积分余额；列表里不带这一节，避免一页账号逐行查询。
	if detail.Points == nil || detail.Points.Enabled || detail.Points.ChargedToday != 0 ||
		detail.Points.Remaining != nil || detail.Points.SyncedAt != nil || len(detail.Points.Charges) != 0 ||
		detail.Points.GrantTotal != 0 || detail.Points.GrantRemaining != 0 || detail.Points.GrantUsedToday != 0 ||
		len(detail.Points.Grants) != 0 {
		t.Fatalf("account points without nowpay: %+v", detail.Points)
	}
	if byID[idA].Points != nil {
		t.Fatalf("list should omit points: %+v", byID[idA].Points)
	}
	admin("POST", "/admin/v1/accounts/"+idA+"/points/refresh", nil, nil, http.StatusConflict)
	admin("POST", "/admin/v1/accounts/absent/points/refresh", nil, nil, http.StatusNotFound)
	admin("GET", "/admin/v1/accounts/absent", nil, nil, http.StatusNotFound)

	// 手动增加购买额度（未开通即刻收也生效），幂等重放与参数冲突均正确处理。
	var granted api.AdminAccountPoints
	admin("POST", "/admin/v1/accounts/"+idA+"/points/grants", map[string]any{
		"points": 5, "request_id": "grant-e2e-1", "note": "内测开发者额度",
	}, &granted, http.StatusOK)
	if granted.Enabled || granted.GrantTotal != 5 || granted.GrantRemaining != 5 || granted.GrantUsedToday != 0 ||
		len(granted.Grants) != 1 || granted.Grants[0].Points != 5 || granted.Grants[0].Note != "内测开发者额度" {
		t.Fatalf("granted points view: %+v", granted)
	}
	var replayed api.AdminAccountPoints
	admin("POST", "/admin/v1/accounts/"+idA+"/points/grants", map[string]any{
		"points": 5, "request_id": "grant-e2e-1", "note": "内测开发者额度",
	}, &replayed, http.StatusOK)
	if replayed.GrantTotal != 5 || len(replayed.Grants) != 1 || replayed.Grants[0].Id != granted.Grants[0].Id {
		t.Fatalf("replayed grant view: %+v", replayed)
	}
	admin("POST", "/admin/v1/accounts/"+idA+"/points/grants", map[string]any{
		"points": 6, "request_id": "grant-e2e-1", "note": "内测开发者额度",
	}, nil, http.StatusConflict)
	admin("POST", "/admin/v1/accounts/"+idA+"/points/grants", map[string]any{
		"points": 0, "request_id": "grant-e2e-bad", "note": "无效",
	}, nil, http.StatusBadRequest)
	admin("POST", "/admin/v1/accounts/absent/points/grants", map[string]any{
		"points": 1, "request_id": "grant-absent", "note": "无账号",
	}, nil, http.StatusNotFound)

	// 用户侧额度接口可见赠送余额；开放门无需即刻收即可消耗赠送额度。
	var quotaBefore api.LLMQuota
	if code := h.json("GET", "/v1/llm/quota", tokenA, nil, &quotaBefore); code != http.StatusOK {
		t.Fatalf("quota before open call: %d", code)
	}
	if quotaBefore.RemainingPoints == nil || *quotaBefore.RemainingPoints != 5 ||
		quotaBefore.ChargedPoints == nil || *quotaBefore.ChargedPoints != 0 {
		t.Fatalf("user quota should reflect grant: %+v", quotaBefore)
	}
	provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"id":"r","object":"response","status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"input_tokens":2,"output_tokens":1,"total_tokens":3}}`)
	}))
	defer provider.Close()
	h.configureModel(provider.URL+"/v1", "zhixin-chat")
	_, key := issueKey(t, h, tokenA, "测试脚本")
	if code := h.json("POST", "/v1/open/responses", key,
		map[string]any{"model": "zhixin-chat", "input": []any{}, "max_output_tokens": 16}, nil); code != http.StatusOK {
		t.Fatalf("open gate should succeed using granted points: %d", code)
	}
	var quotaAfter api.LLMQuota
	if code := h.json("GET", "/v1/llm/quota", tokenA, nil, &quotaAfter); code != http.StatusOK {
		t.Fatalf("quota after open call: %d", code)
	}
	if quotaAfter.RemainingPoints == nil || *quotaAfter.RemainingPoints != 4 ||
		quotaAfter.ChargedPoints == nil || *quotaAfter.ChargedPoints != 1 {
		t.Fatalf("user quota after open call should consume 1 granted point: %+v", quotaAfter)
	}

	// 调整共享额度后，账号自己的额度接口立即读到新值。
	var saved api.AdminAccount
	admin("PUT", "/admin/v1/accounts/"+idA+"/quota", map[string]any{
		"daily_points": 100, "note": "内测账号",
	}, &saved, http.StatusOK)
	if saved.Quota.DailyPoints != 100 || saved.Quota.DailyPointsOverride == nil ||
		*saved.Quota.DailyPointsOverride != 100 || saved.Quota.Note != "内测账号" {
		t.Fatalf("saved quota: %+v", saved.Quota)
	}
	var quota api.LLMQuota
	if code := h.json("GET", "/v1/llm/quota", tokenA, nil, &quota); code != http.StatusOK {
		t.Fatalf("quota status: %d", code)
	}
	if quota.FreePoints != 100 {
		t.Fatalf("effective quota: %+v", quota)
	}
	for _, bad := range []map[string]any{
		{"daily_points": 0},
		{"daily_points": 1000001},
		{"daily_micro_yuan": 5000},
		{"embedding_daily_tokens": -1},
		{"note": strings.Repeat("长", 201)},
		{"unknown": 1},
	} {
		admin("PUT", "/admin/v1/accounts/"+idA+"/quota", bad, nil, http.StatusBadRequest)
	}
	admin("PUT", "/admin/v1/accounts/absent/quota", map[string]any{"daily_points": 1}, nil, http.StatusNotFound)

	// 清除覆盖值之后回到实例默认额度，备注一起消失。
	admin("DELETE", "/admin/v1/accounts/"+idA+"/quota", nil, nil, http.StatusNoContent)
	detail = api.AdminAccount{}
	admin("GET", "/admin/v1/accounts/"+idA, nil, &detail, http.StatusOK)
	if detail.Quota.DailyPoints != 40 || detail.Quota.DailyPointsOverride != nil || detail.Quota.Note != "" {
		t.Fatalf("quota should fall back to the default: %+v", detail.Quota)
	}

	// 注销要求请求体里的编号与路径一致；编号看错时账号必须保留。
	admin("DELETE", "/admin/v1/accounts/"+idA, map[string]string{"user_id": idB}, nil, http.StatusBadRequest)
	if code := h.json("GET", "/v1/me", tokenA, nil, nil); code != http.StatusOK {
		t.Fatalf("account a should survive a mismatched delete: %d", code)
	}
	admin("DELETE", "/admin/v1/accounts/"+idA, map[string]string{"user_id": idA}, nil, http.StatusNoContent)
	admin("DELETE", "/admin/v1/accounts/"+idA, map[string]string{"user_id": idA}, nil, http.StatusNotFound)
	if code := h.json("GET", "/v1/me", tokenA, nil, nil); code != http.StatusUnauthorized {
		t.Fatalf("deleted account token should be rejected: %d", code)
	}
	admin("GET", "/admin/v1/accounts", nil, &list, http.StatusOK)
	if list.Total != 1 || len(list.Data) != 1 || list.Data[0].Id != idB {
		t.Fatalf("deleted account should leave the list: %+v", list)
	}

	// 账号令牌不能调用管理接口，管理令牌也不能当作账号令牌使用。
	if code := h.json("GET", "/admin/v1/accounts", tokenB, nil, nil); code != http.StatusUnauthorized {
		t.Fatalf("account token reached the admin list: %d", code)
	}
	if code := h.json("GET", "/v1/me", testAdminToken, nil, nil); code != http.StatusUnauthorized {
		t.Fatalf("admin token reached the account API: %d", code)
	}
}
