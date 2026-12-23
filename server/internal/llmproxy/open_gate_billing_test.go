package llmproxy

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/testutil"
)

// TestOpenGateQuotaExceededReportsPoints 核对开放门在余额不足时一律按购买积分
// 回答：即使预留被拒的原因在应用门里会写成 account、syncing 或 instance，开放门
// 的 429 也只给 points，脚本据此去充值（ADR-0156 决定 4）。
func TestOpenGateQuotaExceededReportsPoints(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"id":"r","object":"response","output":[],"usage":{"total_tokens":1}}`)
	}))
	defer upstream.Close()

	// 不安装“余额充足”的替身：真实存储没有开通收款，开放门在预留阶段被拒。
	env := newTestServerWithoutOpenBalance(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "sk-server")
		putModel(t, c, ModelRecord{Name: "chat", Kind: KindChat, Routes: []Route{{ProviderID: "up", UpstreamModel: "chat"}}})
	})
	token, apiKey := newOpenGateAccount(t, env, "open-quota@b.cn")
	chat := map[string]any{"model": "chat", "input": []any{}}

	var p testutil.Problem
	if code := env.c.JSON(http.MethodPost, "/v1/open/responses", apiKey, chat, &p); code != http.StatusTooManyRequests {
		t.Fatalf("没有购买积分时应回 429，得到 %d", code)
	}
	if len(p.Extra) != 1 || p.Code != string(httpx.CodeQuotaExceeded) || p.Extra["reason"] != string(QuotaReasonPoints) {
		t.Fatalf("开放门 429 应写 quota_exceeded 与 points，得到 %+v", p)
	}
	// 同一账号走应用门时，原因仍是应用门的口径（免费额度用完且没有积分）。
	if code := env.c.JSON(http.MethodPost, "/v1/llm/responses", token, chat, &p); code != http.StatusOK {
		t.Fatalf("应用门仍在免费额度内，应放行，得到 %d %+v", code, p)
	}
}
