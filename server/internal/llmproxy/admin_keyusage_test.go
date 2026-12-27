package llmproxy

import (
	"context"
	"errors"
	"net/http"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/testutil/authtest"
)

// quotaWithoutKeyUsage 只实现转发路径的额度接口，不提供按密钥的对账读取，用来
// 覆盖后台关掉这个视图的分支。
type quotaWithoutKeyUsage struct{ store *TestStore }

func (q quotaWithoutKeyUsage) Used(ctx context.Context, userID, day string, kind Kind) (int64, error) {
	return q.store.Used(ctx, userID, day, kind)
}

func (q quotaWithoutKeyUsage) DailyLimit(ctx context.Context, userID string) (int64, bool, error) {
	return q.store.DailyLimit(ctx, userID)
}

func (q quotaWithoutKeyUsage) Reserve(ctx context.Context, userID, day string, kind Kind, keyID string, want int64) (int64, error) {
	return q.store.Reserve(ctx, userID, day, kind, keyID, want)
}

func (q quotaWithoutKeyUsage) Settle(ctx context.Context, userID, day string, kind Kind, keyID string, reserved, actual int64, usage Usage, attempt SettleAttempt) error {
	return q.store.Settle(ctx, userID, day, kind, keyID, reserved, actual, usage, attempt)
}

// keyUsageFailingStore 提供对账读取但总是失败，用来覆盖后台把存储错误回成 500。
type keyUsageFailingStore struct {
	quotaWithoutKeyUsage
	err error
}

func (s keyUsageFailingStore) KeyUsage(context.Context, string, string, string) ([]KeyUsage, error) {
	return nil, s.err
}

func adminKeyUsageParams(days int, userID string) api.GetAdminV1KeyUsageParams {
	params := api.GetAdminV1KeyUsageParams{Days: &days}
	if userID != "" {
		params.UserId = &userID
	}
	return params
}

func TestAdminKeyUsageValidation(t *testing.T) {
	env := newAdminTestServer(t, baseConfig(), nil)
	for _, tc := range []struct {
		name   string
		params api.GetAdminV1KeyUsageParams
	}{
		{"天数为 0", adminKeyUsageParams(0, "")},
		{"天数超过 30", adminKeyUsageParams(31, "")},
		{"账号编号是空白", adminKeyUsageParams(7, "  ")},
		{"账号编号过长", adminKeyUsageParams(7, strings.Repeat("u", 129))},
	} {
		t.Run(tc.name, func(t *testing.T) {
			rec := adminCall(t, nil, func(w http.ResponseWriter, r *http.Request) { env.admin.KeyUsage(w, r, tc.params) })
			adminProblem(t, rec, http.StatusBadRequest, httpx.CodeInvalidRequest)
		})
	}

	// 存储没有实现对账读取时只关掉这个视图，回 503 而不是空报告。
	env.proxy.quota = quotaWithoutKeyUsage{store: env.quota}
	rec := adminCall(t, nil, func(w http.ResponseWriter, r *http.Request) { env.admin.KeyUsage(w, r, adminKeyUsageParams(7, "")) })
	adminProblem(t, rec, http.StatusServiceUnavailable, httpx.CodeUnavailable)

	// 读取失败回 500。
	env.proxy.quota = keyUsageFailingStore{quotaWithoutKeyUsage: quotaWithoutKeyUsage{store: env.quota}, err: errors.New("db down")}
	rec = adminCall(t, nil, func(w http.ResponseWriter, r *http.Request) { env.admin.KeyUsage(w, r, adminKeyUsageParams(7, "")) })
	adminProblem(t, rec, http.StatusInternalServerError, httpx.CodeInternal)
}

func TestAdminKeyUsageEmptyReport(t *testing.T) {
	cfg := baseConfig()
	cfg.MicroYuanPerPoint = 2000
	env := newAdminTestServer(t, cfg, nil)
	out := adminResponse[api.AdminKeyUsageReport](t,
		adminCall(t, nil, func(w http.ResponseWriter, r *http.Request) { env.admin.KeyUsage(w, r, adminKeyUsageParams(7, "")) }),
		http.StatusOK)
	if out.Timezone != "UTC" || out.MicroYuanPerPoint != 2000 {
		t.Fatalf("报告的时区与积分面值应来自配置：%+v", out)
	}
	if out.Keys == nil || len(out.Keys) != 0 {
		t.Fatalf("没有用量时应返回空数组而不是 null：%+v", out.Keys)
	}
	today := env.proxy.dayTime()
	wantFrom := today.AddDate(0, 0, -6).Format("2006-01-02")
	if got := out.FromDay.Time.Format("2006-01-02"); got != wantFrom {
		t.Fatalf("统计首日应为 %s，得到 %s", wantFrom, got)
	}
	if got := out.ToDay.Time.Format("2006-01-02"); got != today.Format("2006-01-02") {
		t.Fatalf("统计末日应为今天，得到 %s", got)
	}
}

func TestAdminKeyUsageAggregatesByKeyAndDay(t *testing.T) {
	cfg := baseConfig()
	cfg.MicroYuanPerPoint = 2000
	env := newAdminTestServer(t, cfg, nil)
	ctx := t.Context()
	tokens := authtest.SignUp(t, env.authSvc, "usage@b.cn")
	principal, err := env.authSvc.Authenticate(ctx, tokens.AccessToken)
	if err != nil {
		t.Fatal(err)
	}
	created, _, err := env.authSvc.CreateAPIKey(ctx, principal, "脚本")
	if err != nil {
		t.Fatal(err)
	}
	revoked, _, err := env.authSvc.CreateAPIKey(ctx, principal, "旧脚本")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := env.quota.SQL.Exec(ctx, "UPDATE api_key SET revoked_at = now() WHERE id = $1", revoked.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := env.quota.SQL.Exec(ctx, "UPDATE api_key SET last_used_at = now() - interval '1 hour' WHERE id = $1", created.ID); err != nil {
		t.Fatal(err)
	}

	today := env.proxy.dayTime()
	yesterday := today.AddDate(0, 0, -1).Format("2006-01-02")
	day := today.Format("2006-01-02")
	settle := func(key string, d string, kind Kind, cost int64, usage Usage, failed bool) {
		t.Helper()
		if err := env.quota.Settle(ctx, tokens.UserID, d, kind, key, 0, cost, usage, attemptOf(failed)); err != nil {
			t.Fatalf("写入用量失败: %v", err)
		}
	}
	settle(created.ID, day, KindChat, 20, Usage{Input: 30, Cached: 10}, false)
	settle(created.ID, yesterday, KindChat, 20, Usage{Input: 15, Cached: 5}, true)
	settle(created.ID, day, KindEmbedding, 3, Usage{Input: 4}, false)
	settle(revoked.ID, day, KindChat, 1, Usage{Input: 1}, false)
	settle("", day, KindChat, 5, Usage{Input: 6}, false)
	settle("", yesterday, KindPDF, 10, Usage{}, false)

	out := adminResponse[api.AdminKeyUsageReport](t,
		adminCall(t, nil, func(w http.ResponseWriter, r *http.Request) {
			env.admin.KeyUsage(w, r, adminKeyUsageParams(7, tokens.UserID))
		}), http.StatusOK)
	if len(out.Keys) != 3 {
		t.Fatalf("应按访问令牌与两把密钥分成三行：%+v", out.Keys)
	}

	byKey := map[string]api.AdminKeyUsage{}
	for _, k := range out.Keys {
		byKey[k.KeyId] = k
	}
	main := byKey[created.ID]
	if !main.KeyPresent || main.Revoked || main.Name != "脚本" || main.Prefix == "" {
		t.Fatalf("密钥行应带上名字与状态：%+v", main)
	}
	if main.Chat.CostMicroYuan != 40 || main.Chat.Attempts != 2 || main.Chat.Failures != 1 ||
		main.Chat.InputTokens != 45 || main.Chat.CachedTokens != 15 {
		t.Fatalf("聊天用量应跨天合并：%+v", main.Chat)
	}
	if main.Embedding.CostMicroYuan != 3 || main.Embedding.InputTokens != 4 {
		t.Fatalf("嵌入用量应单独统计：%+v", main.Embedding)
	}
	if main.LastUsedAt == nil {
		t.Fatalf("见过用量且密钥行还在时应带上最近使用时刻：%+v", main)
	}
	if len(main.Daily) != 2 {
		t.Fatalf("应有两天的日表：%+v", main.Daily)
	}
	if todayCounts := main.Daily[day]; todayCounts.Chat.CostMicroYuan != 20 || todayCounts.Embedding.CostMicroYuan != 3 {
		t.Fatalf("今天的日表应按用途分开：%+v", todayCounts)
	}

	tokenRow := byKey[""]
	if len(tokenRow.Daily) != 1 || tokenRow.Daily[day].Chat.CostMicroYuan != 5 {
		t.Fatal("仅有 PDF 解析的日期不应出现在密钥用量中")
	}
	if tokenRow.KeyPresent || tokenRow.Name != "" || tokenRow.LastUsedAt != nil || tokenRow.UserId != tokens.UserID {
		t.Fatalf("访问令牌的用量没有密钥行，名字与最近使用都应为空：%+v", tokenRow)
	}
	if got := byKey[revoked.ID]; !got.Revoked || !got.KeyPresent || got.Name != "旧脚本" {
		t.Fatalf("已撤销的密钥应保留名字并标出撤销：%+v", got)
	}
	// 排序按聊天成本从高到低。
	if out.Keys[0].KeyId != created.ID || out.Keys[1].KeyId != "" || out.Keys[2].KeyId != revoked.ID {
		t.Fatalf("报告应按聊天成本降序：%+v", out.Keys)
	}
}

// TestKeyUsageViewAndAdd 核对汇总结构自身的加减与视图转换，与存储无关。
func TestKeyUsageWithoutModelCalls(t *testing.T) {
	rows := []KeyUsage{{UserID: "reader", Kind: KindPDF, Day: "2026-12-01", KeyUsageCounts: KeyUsageCounts{CostMicroYuan: 2000}}}
	if keys := keyUsageViews(rows); keys == nil || len(keys) != 0 {
		t.Fatalf("仅有 PDF 解析时应返回空列表，得到 %+v", keys)
	}
}

func TestKeyUsageViewAndAdd(t *testing.T) {
	counts := KeyUsageCounts{CostMicroYuan: 1, ReservedMicroYuan: 2, InputTokens: 3, CachedTokens: 4, Attempts: 5, Failures: 6}
	total := KeyUsageCounts{}
	total.add(counts)
	total.add(counts)
	if total.CostMicroYuan != 2 || total.ReservedMicroYuan != 4 || total.InputTokens != 6 ||
		total.CachedTokens != 8 || total.Attempts != 10 || total.Failures != 12 {
		t.Fatalf("用量结构相加不对：%+v", total)
	}
	view := total.view()
	if view.CostMicroYuan != 2 || view.ReservedMicroYuan != 4 || view.InputTokens != 6 ||
		view.CachedTokens != 8 || view.Attempts != 10 || view.Failures != 12 {
		t.Fatalf("视图转换丢了字段：%+v", view)
	}
}
