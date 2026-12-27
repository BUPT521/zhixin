package llmproxy

import (
	"cmp"
	"context"
	"fmt"
	"net/http"
	"slices"
	"strings"
	"time"

	openapi_types "github.com/oapi-codegen/runtime/types"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// KeyUsageCounts 是一把密钥在一天里的用量。CostMicroYuan 和 ReservedMicroYuan
// 分别是已结算和在途的积分子单位。缓存命中按上游返回的输入量核对。
// 这里只读用量，不参与额度判定与核销（ADR-0076、ADR-0182）。
type KeyUsageCounts struct {
	CostMicroYuan     int64
	ReservedMicroYuan int64
	InputTokens       int64
	CachedTokens      int64
	Attempts          int64
	Failures          int64
}

func (c *KeyUsageCounts) add(other KeyUsageCounts) {
	c.CostMicroYuan += other.CostMicroYuan
	c.ReservedMicroYuan += other.ReservedMicroYuan
	c.InputTokens += other.InputTokens
	c.CachedTokens += other.CachedTokens
	c.Attempts += other.Attempts
	c.Failures += other.Failures
}

func (c KeyUsageCounts) view() api.AdminKeyUsageCounts {
	return api.AdminKeyUsageCounts{
		CostMicroYuan: c.CostMicroYuan, ReservedMicroYuan: c.ReservedMicroYuan,
		InputTokens: c.InputTokens, CachedTokens: c.CachedTokens,
		Attempts: c.Attempts, Failures: c.Failures,
	}
}

// KeyUsage 是一行按账号、密钥、自然日与用途分开记的用量。KeyID 为空字符串表示
// 这次调用用的是访问令牌；KeyPresent 为假表示 api_key 行已经被每日清理删除，用量
// 行仍然保留，名字为空。名字为空的在用密钥与已清理的密钥只能靠 KeyPresent 区分，
// 不能只看名字。
type KeyUsage struct {
	Day           string
	UserID, KeyID string
	Name, Prefix  string
	KeyPresent    bool
	Revoked       bool
	LastUsedAt    time.Time
	Kind          Kind
	KeyUsageCounts
}

// KeyUsageStore 是管理后台对账用到的可选能力。它不放进 Quota：额度接口的语义是
// 判定与扣减，读历史用量是另一件事，缺少实现时后台只关掉这一个视图。
type KeyUsageStore interface {
	KeyUsage(ctx context.Context, from, to, userID string) ([]KeyUsage, error)
}

// KeyUsage 汇总区间内按密钥分开记的用量。days 含今天，按服务端时区计算。
// 响应里的 micro_yuan_per_point 用于将聊天和嵌入的记账单位换算为积分。
func (a *Admin) KeyUsage(w http.ResponseWriter, r *http.Request, params api.GetAdminV1KeyUsageParams) {
	days := httpx.Deref(params.Days, 7)
	if days < 1 || days > 30 {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "days: 1 to 30")
		return
	}
	userID := strings.TrimSpace(httpx.Deref(params.UserId, ""))
	if params.UserId != nil && (userID == "" || len(userID) > 128) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "user_id: 1 to 128 bytes")
		return
	}
	store, ok := a.proxy.quota.(KeyUsageStore)
	if !ok {
		httpx.WriteProblem(w, r, http.StatusServiceUnavailable, httpx.CodeUnavailable, "key usage storage is not configured")
		return
	}
	today := a.proxy.dayTime()
	first := today.AddDate(0, 0, 1-days)
	const dateFormat = "2006-01-02"
	rows, err := store.KeyUsage(r.Context(), first.Format(dateFormat), today.Format(dateFormat), userID)
	if err != nil {
		httpx.WriteInternal(w, r, a.proxy.log, fmt.Errorf("read key usage: %w", err))
		return
	}

	httpx.WriteJSON(w, http.StatusOK, api.AdminKeyUsageReport{
		Timezone:          today.Location().String(),
		FromDay:           openapi_types.Date{Time: first},
		ToDay:             openapi_types.Date{Time: today},
		MicroYuanPerPoint: a.proxy.cfg.MicroYuanPerPoint,
		Keys:              keyUsageViews(rows),
	})
}

func keyUsageViews(rows []KeyUsage) []api.AdminKeyUsage {
	// 一个账号的访问令牌调用没有 api_key 行，按 (账号, 空密钥编号) 单独成一行；
	// 同一把密钥在各天的行在这里合并，日表留给页面做趋势。
	type keyID struct{ userID, keyID string }
	type dayCounts struct{ chat, embedding KeyUsageCounts }
	type aggregate struct {
		chat, embedding  KeyUsageCounts
		daily            map[string]dayCounts
		name, prefix     string
		present, revoked bool
		lastUsed         time.Time
	}
	byKey := make(map[keyID]*aggregate)
	for _, row := range rows {
		// PDF 解析只在账号明细核对，不能为这类记录创建空的密钥或日期。
		if row.Kind != KindChat && row.Kind != KindEmbedding {
			continue
		}
		id := keyID{userID: row.UserID, keyID: row.KeyID}
		agg := byKey[id]
		if agg == nil {
			agg = &aggregate{daily: make(map[string]dayCounts)}
			byKey[id] = agg
		}
		// 名字与撤销状态来自同一条 api_key 行；已清理的密钥没有名字，保留空字符串
		// 让页面显示“已清理”，不要拿密钥编号冒充名字。行是否还在单独记在
		// key_present 上：名字为空的在用密钥同样不带名字，只看名字分不出两者。
		if row.KeyPresent {
			agg.name, agg.prefix = row.Name, row.Prefix
		}
		agg.present = agg.present || row.KeyPresent
		agg.revoked = agg.revoked || row.Revoked
		if row.LastUsedAt.After(agg.lastUsed) {
			agg.lastUsed = row.LastUsedAt
		}
		day := agg.daily[row.Day]
		switch row.Kind {
		case KindEmbedding:
			agg.embedding.add(row.KeyUsageCounts)
			day.embedding.add(row.KeyUsageCounts)
		case KindChat:
			agg.chat.add(row.KeyUsageCounts)
			day.chat.add(row.KeyUsageCounts)
		}
		agg.daily[row.Day] = day
	}

	keys := make([]api.AdminKeyUsage, 0, len(byKey))
	for id, agg := range byKey {
		view := api.AdminKeyUsage{
			KeyId: id.keyID, UserId: id.userID, Name: agg.name, Prefix: agg.prefix,
			KeyPresent: agg.present, Revoked: agg.revoked, Chat: agg.chat.view(), Embedding: agg.embedding.view(),
			Daily: make(map[string]api.AdminKeyUsageDay, len(agg.daily)),
		}
		if !agg.lastUsed.IsZero() {
			at := agg.lastUsed
			view.LastUsedAt = &at
		}
		for day, counts := range agg.daily {
			view.Daily[day] = api.AdminKeyUsageDay{Chat: counts.chat.view(), Embedding: counts.embedding.view()}
		}
		keys = append(keys, view)
	}
	slices.SortFunc(keys, func(a, b api.AdminKeyUsage) int {
		return cmp.Or(
			cmp.Compare(b.Chat.CostMicroYuan, a.Chat.CostMicroYuan),
			cmp.Compare(b.Embedding.CostMicroYuan, a.Embedding.CostMicroYuan),
			cmp.Compare(a.UserId, b.UserId),
			cmp.Compare(a.KeyId, b.KeyId),
		)
	})
	return keys
}
