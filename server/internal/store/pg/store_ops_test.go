package pg

import (
	"context"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/feedback"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
)

// TestStoreConnectivityAndUserProbe 核对装配与运维用到的三个探针：连通性检查、
// 连接池统计，以及“库里是否已有账号”的空库保护；空库保护在空库与有账号时给出
// 相反的结论。
func TestStoreConnectivityAndUserProbe(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()

	if err := st.Ping(ctx); err != nil {
		t.Fatalf("ping: %v", err)
	}
	stats := st.PoolStats()
	if stats == nil || stats.MaxConns() <= 0 {
		t.Fatalf("连接池统计应可用：%+v", stats)
	}
	if has, err := st.HasAnyUser(ctx); err != nil || has {
		t.Fatalf("空库 HasAnyUser 应为 false：has=%v err=%v", has, err)
	}
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "probe@b.cn"); err != nil {
		t.Fatalf("create account: %v", err)
	}
	if has, err := st.HasAnyUser(ctx); err != nil || !has {
		t.Fatalf("有账号时 HasAnyUser 应为 true：has=%v err=%v", has, err)
	}
}

// TestFeedbackDeleteBefore 核对反馈的保留期清理：只删创建时间早于截止时间的行，
// 保留期内的不动，重复清理返回 0；截止时间为零值时拒绝执行。
func TestFeedbackDeleteBefore(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	now := time.Now().UTC()
	for id, age := range map[string]time.Duration{
		"old-1": 30 * 24 * time.Hour,
		"old-2": 20 * 24 * time.Hour,
		"fresh": time.Hour,
	} {
		if err := st.CreateFeedback(ctx, feedback.Item{
			ID: id, Content: "反馈 " + id, CreatedAt: now.Add(-age),
		}); err != nil {
			t.Fatalf("create feedback %s: %v", id, err)
		}
	}
	removed, err := st.DeleteBefore(ctx, now.Add(-10*24*time.Hour))
	if err != nil || removed != 2 {
		t.Fatalf("应删除两行超过保留期的反馈：%d %v", removed, err)
	}
	if _, total, err := st.ListFeedback(ctx, "", 10, 0); err != nil || total != 1 {
		t.Fatalf("保留期内的一行应留下：total=%d err=%v", total, err)
	}
	if removed, err = st.DeleteBefore(ctx, now.Add(-10*24*time.Hour)); err != nil || removed != 0 {
		t.Fatalf("重复清理应返回 0：%d %v", removed, err)
	}
	if _, err := st.DeleteBefore(ctx, time.Time{}); err == nil {
		t.Fatal("截止时间为零值时应报错")
	}
}

// TestProviderListAndQuotaSchemaCheck 核对管理后台的来源列表与启动时的额度结构
// 核对：来源按编号排序并带出全部字段；额度列与结算失败表都在时通过，缺列或缺
// 表时给出具体的错误提示。
func TestProviderListAndQuotaSchemaCheck(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	at := time.Now().UTC().Truncate(time.Microsecond)

	providers, err := st.Providers(ctx)
	if err != nil || len(providers) != 0 {
		t.Fatalf("空库应返回空列表：%+v %v", providers, err)
	}
	for _, record := range []llmproxy.ProviderRecord{
		{ID: "p-b", Name: "备用", BaseURL: "https://b.example.test/v1", Protocol: llmproxy.ProviderProtocolDashScope,
			APIKeySealed: "v2:B", KeyHint: "sk-…B", Enabled: false, Note: "限流", UpdatedAt: at},
		{ID: "p-a", Name: "主源", BaseURL: "https://a.example.test/v1", APIKeySealed: "v2:A", Enabled: true, UpdatedAt: at},
	} {
		if err := st.PutProvider(ctx, record); err != nil {
			t.Fatalf("put %s: %v", record.ID, err)
		}
	}
	providers, err = st.Providers(ctx)
	if err != nil || len(providers) != 2 {
		t.Fatalf("应列出两个来源：%+v %v", providers, err)
	}
	if providers[0].ID != "p-a" || providers[1].ID != "p-b" {
		t.Fatalf("来源应按编号排序：%+v", providers)
	}
	main, backupSource := providers[0], providers[1]
	if main.Protocol != llmproxy.ProviderProtocolOpenAI {
		t.Fatalf("未指定协议时应落在 openai：%+v", main)
	}
	if !main.Enabled || main.Name != "主源" || main.BaseURL != "https://a.example.test/v1" || main.APIKeySealed != "v2:A" || !main.UpdatedAt.Equal(at) {
		t.Fatalf("主源字段不对：%+v", main)
	}
	if backupSource.Enabled || backupSource.KeyHint != "sk-…B" || backupSource.Note != "限流" ||
		backupSource.Protocol != llmproxy.ProviderProtocolDashScope {
		t.Fatalf("备用源字段不对：%+v", backupSource)
	}

	if err := st.CheckQuotaSchema(ctx); err != nil {
		t.Fatalf("现行结构应通过额度核对：%v", err)
	}
	if _, err := st.pool.Exec(ctx, `ALTER TABLE llm_usage RENAME COLUMN reserved_micro_yuan TO reserved_micro_yuan_old`); err != nil {
		t.Fatalf("rollback column: %v", err)
	}
	if err := st.CheckQuotaSchema(ctx); err == nil {
		t.Fatal("缺少预留列时应报错")
	}
	if _, err := st.pool.Exec(ctx, `ALTER TABLE llm_usage RENAME COLUMN reserved_micro_yuan_old TO reserved_micro_yuan`); err != nil {
		t.Fatalf("restore column: %v", err)
	}
	if err := st.CheckQuotaSchema(ctx); err != nil {
		t.Fatalf("恢复之后应再次通过：%v", err)
	}
	if _, err := st.pool.Exec(ctx, `DROP TABLE llm_settlement_failure`); err != nil {
		t.Fatalf("drop settlement table: %v", err)
	}
	if err := st.CheckQuotaSchema(ctx); err == nil {
		t.Fatal("缺少结算失败表时应报错")
	}
}
