package admin_test

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/admin"
	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/testutil/pgtest"
)

// TestAccountAdminAgainstDatabase 用一个 PostgreSQL schema 覆盖账号管理的三条
// 读写路径：列表的排序分页与搜索、详情的今日用量与额度覆盖、额度覆盖的保存与
// 清除。用例共用一个建库成本较高的 fixture，子用例按顺序检查互不重叠的账号。
func TestAccountAdminAgainstDatabase(t *testing.T) {
	today := time.Now().UTC().Format(time.DateOnly)
	yesterday := time.Now().UTC().AddDate(0, 0, -1).Format(time.DateOnly)
	f := pgtest.New(t)
	if _, err := f.SQL.Exec(t.Context(), `
		INSERT INTO app_user (id, password_hash, created_at) VALUES
			('u-old', 'x', '2026-12-20T10:00:00Z'),
			('u-mid', 'x', '2026-12-21T10:00:00Z'),
			('u-new', 'x', '2026-12-22T10:00:00Z'),
			('u-detail', 'x', '2026-12-19T10:00:00Z')`); err != nil {
		t.Fatalf("建账号：%v", err)
	}
	if _, err := f.SQL.Exec(t.Context(), `
		INSERT INTO user_identity (id, user_id, kind, identifier, verified_at) VALUES
			('i-mid', 'u-mid', 'email', 'mid@example.test', NULL),
			('i-new', 'u-new', 'email', 'new@example.test', '2026-12-22T11:00:00Z'),
			('i-detail', 'u-detail', 'email', 'detail@example.test', now())`); err != nil {
		t.Fatalf("建登录方式：%v", err)
	}
	if _, err := f.SQL.Exec(t.Context(),
		`INSERT INTO llm_quota (user_id, daily_points, note) VALUES ('u-mid', 50, 'beta')`); err != nil {
		t.Fatalf("建额度覆盖：%v", err)
	}
	// 详情用的今日已结算成本按用途各一行；在途预留单独一行（不同调用凭据），
	// 不应计入已结算用量。
	if _, err := f.SQL.Exec(t.Context(), `
		INSERT INTO llm_usage (user_id, day, kind, api_key_id, cost_micro_yuan, reserved_micro_yuan) VALUES
			('u-detail', $1, 'chat', '', 123, 0),
			('u-detail', $1, 'embedding', '', 45, 0),
			('u-detail', $1, 'pdf', '', 6, 0),
			('u-detail', $1, 'chat', 'k2', 0, 999),
			('u-detail', $2, 'chat', '', 700, 0)`, today, yesterday); err != nil {
		t.Fatalf("建用量：%v", err)
	}
	a := newPGAccountAdmin(f, 100)

	t.Run("列表按创建时间倒序并支持搜索", func(t *testing.T) {
		rec := httptest.NewRecorder()
		a.List(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/accounts", nil), api.GetAdminV1AccountsParams{})
		if rec.Code != http.StatusOK {
			t.Fatalf("列表应回 200，得到 %d：%s", rec.Code, rec.Body.String())
		}
		page := decodeBody[api.AdminAccountList](t, rec)
		if page.Total != 4 || page.Limit != admin.DefaultLimit || page.Offset != 0 || len(page.Data) != 4 {
			t.Fatalf("列表头不对：total=%d limit=%d offset=%d len=%d",
				page.Total, page.Limit, page.Offset, len(page.Data))
		}
		if ids := []string{page.Data[0].Id, page.Data[1].Id, page.Data[2].Id, page.Data[3].Id}; ids[0] != "u-new" ||
			ids[1] != "u-mid" || ids[2] != "u-old" || ids[3] != "u-detail" {
			t.Fatalf("应按创建时间倒序：%v", ids)
		}
		newest := page.Data[0]
		if newest.Quota.DailyPoints != 100 || newest.Quota.DailyPointsOverride != nil ||
			newest.Quota.DefaultDailyPoints != 100 || newest.Quota.Note != "" || newest.Quota.UpdatedAt != nil {
			t.Fatalf("没有覆盖行时应显示实例默认值：%+v", newest.Quota)
		}
		if len(newest.Identities) != 1 || newest.Identities[0].Kind != api.Email ||
			newest.Identities[0].Identifier != "new@example.test" || !newest.Identities[0].Verified {
			t.Fatalf("登录方式与确认状态不对：%+v", newest.Identities)
		}
		mid := page.Data[1]
		if mid.Quota.DailyPoints != 50 || mid.Quota.DailyPointsOverride == nil ||
			*mid.Quota.DailyPointsOverride != 50 || mid.Quota.Note != "beta" || mid.Quota.UpdatedAt == nil {
			t.Fatalf("覆盖行应优先于默认值：%+v", mid.Quota)
		}
		if mid.Identities[0].Verified {
			t.Fatalf("没有 verified_at 的登录方式应显示未确认：%+v", mid.Identities)
		}
		if len(page.Data[2].Identities) != 0 {
			t.Fatalf("没有登录方式的账号应回空数组：%+v", page.Data[2].Identities)
		}

		rec = httptest.NewRecorder()
		a.List(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/accounts", nil),
			api.GetAdminV1AccountsParams{Limit: ptr(1), Offset: ptr(1)})
		page = decodeBody[api.AdminAccountList](t, rec)
		if page.Total != 4 || page.Limit != 1 || page.Offset != 1 || len(page.Data) != 1 ||
			page.Data[0].Id != "u-mid" {
			t.Fatalf("分页结果不对：%+v", page)
		}

		for _, tc := range []struct {
			query string
			total int64
			ids   []string
		}{
			{"mid@", 1, []string{"u-mid"}},
			{"example.test", 3, []string{"u-new", "u-mid", "u-detail"}},
			{"no-such", 0, nil},
		} {
			rec = httptest.NewRecorder()
			a.List(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/accounts", nil),
				api.GetAdminV1AccountsParams{Query: ptr(tc.query)})
			page = decodeBody[api.AdminAccountList](t, rec)
			if page.Total != tc.total || len(page.Data) != len(tc.ids) {
				t.Fatalf("搜索 %q：total=%d data=%+v", tc.query, page.Total, page.Data)
			}
			for i, id := range tc.ids {
				if page.Data[i].Id != id {
					t.Fatalf("搜索 %q 第 %d 条应为 %s：%+v", tc.query, i, id, page.Data)
				}
			}
		}
	})

	t.Run("详情按用途给今日已结算用量", func(t *testing.T) {
		rec := httptest.NewRecorder()
		a.Get(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/accounts/u-detail", nil), "u-detail")
		if rec.Code != http.StatusOK {
			t.Fatalf("详情应回 200，得到 %d：%s", rec.Code, rec.Body.String())
		}
		view := decodeBody[api.AdminAccount](t, rec)
		if view.Id != "u-detail" || len(view.Identities) != 1 || !view.Identities[0].Verified {
			t.Fatalf("账号与登录方式不对：%+v", view)
		}
		if view.Usage == nil {
			t.Fatal("详情应带今日用量")
		}
		if got := view.Usage; got.Day.String() != today || got.ChatMicroYuan != 123 ||
			got.EmbeddingMicroYuan != 45 || got.PdfMicroYuan != 6 {
			t.Fatalf("今日已结算用量不对：%+v", got)
		}
		if view.Points == nil || view.Points.Enabled || view.Points.Remaining != nil ||
			view.Points.SyncedAt != nil || len(view.Points.Charges) != 0 || view.Points.ChargedToday != 0 {
			t.Fatalf("未开通收款时积分视图应全空：%+v", view.Points)
		}
		if view.Quota.DailyPoints != 100 || view.Quota.DailyPointsOverride != nil ||
			view.Quota.DefaultDailyPoints != 100 {
			t.Fatalf("没有覆盖时应显示实例默认额度：%+v", view.Quota)
		}

		rec = httptest.NewRecorder()
		a.Get(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/accounts/u-mid", nil), "u-mid")
		view = decodeBody[api.AdminAccount](t, rec)
		if view.Quota.DailyPoints != 50 || view.Quota.DailyPointsOverride == nil ||
			*view.Quota.DailyPointsOverride != 50 || view.Quota.DefaultDailyPoints != 100 ||
			view.Quota.Note != "beta" || view.Quota.UpdatedAt == nil {
			t.Fatalf("覆盖值应优先：%+v", view.Quota)
		}
		if view.Usage == nil || view.Usage.ChatMicroYuan != 0 {
			t.Fatalf("没有用量的账号应回零而不是省略：%+v", view.Usage)
		}

		rec = httptest.NewRecorder()
		a.Get(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/accounts/absent", nil), "absent")
		if rec.Code != http.StatusNotFound || problemCodeOf(t, rec) != "not_found" {
			t.Fatalf("不存在的账号应回 404，得到 %d %s", rec.Code, rec.Body.String())
		}
	})

	t.Run("额度覆盖的保存与清除", func(t *testing.T) {
		put := func(body string) api.AdminAccount {
			t.Helper()
			rec := httptest.NewRecorder()
			a.PutQuota(rec, httptest.NewRequest(http.MethodPut, "/admin/v1/accounts/u-mid/quota",
				strings.NewReader(body)), "u-mid")
			if rec.Code != http.StatusOK {
				t.Fatalf("保存额度应回 200，得到 %d：%s", rec.Code, rec.Body.String())
			}
			return decodeBody[api.AdminAccount](t, rec)
		}
		row := func() (int64, string) {
			t.Helper()
			var daily int64
			var note string
			if err := f.SQL.QueryRow(t.Context(),
				`SELECT coalesce(daily_points, -1), note FROM llm_quota WHERE user_id = 'u-mid'`).
				Scan(&daily, &note); err != nil {
				t.Fatalf("读回覆盖行：%v", err)
			}
			return daily, note
		}

		view := put(`{"daily_points":40,"note":"手动调整"}`)
		if view.Quota.DailyPoints != 40 || view.Quota.DailyPointsOverride == nil ||
			*view.Quota.DailyPointsOverride != 40 || view.Quota.Note != "手动调整" || view.Quota.UpdatedAt == nil {
			t.Fatalf("保存之后的返回不对：%+v", view.Quota)
		}
		if daily, note := row(); daily != 40 || note != "手动调整" {
			t.Fatalf("库里的覆盖行不对：daily=%d note=%q", daily, note)
		}

		// 只写备注：额度列留空，生效额度仍是实例默认值。
		view = put(`{"note":"只有备注"}`)
		if view.Quota.DailyPoints != 100 || view.Quota.DailyPointsOverride != nil ||
			view.Quota.Note != "只有备注" {
			t.Fatalf("只写备注时额度应回默认值：%+v", view.Quota)
		}
		if daily, note := row(); daily != -1 || note != "只有备注" {
			t.Fatalf("只写备注时额度列应为空：daily=%d note=%q", daily, note)
		}

		// 额度与备注都为空：等同清除覆盖行。
		view = put(`{"daily_points":null,"note":"  "}`)
		if view.Quota.DailyPoints != 100 || view.Quota.DailyPointsOverride != nil || view.Quota.Note != "" {
			t.Fatalf("清除之后应回实例默认值：%+v", view.Quota)
		}

		// 清除接口本身可以重复调用：没有覆盖行时同样回 204。
		for i := 0; i < 2; i++ {
			rec := httptest.NewRecorder()
			a.DeleteQuota(rec, httptest.NewRequest(http.MethodDelete, "/admin/v1/accounts/u-mid/quota", nil), "u-mid")
			if rec.Code != http.StatusNoContent || rec.Body.Len() != 0 {
				t.Fatalf("第 %d 次清除应回 204 且无正文，得到 %d %q", i+1, rec.Code, rec.Body.String())
			}
		}
		var rows int
		if err := f.SQL.QueryRow(t.Context(),
			`SELECT count(*) FROM llm_quota WHERE user_id = 'u-mid'`).Scan(&rows); err != nil {
			t.Fatalf("统计覆盖行：%v", err)
		}
		if rows != 0 {
			t.Fatalf("清除之后不应留下覆盖行，还剩 %d 行", rows)
		}
	})
}
