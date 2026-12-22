package admin

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/feedback"
)

// TestFeedbackAdminListsPages 覆盖反馈列表：字段映射、分页回填与搜索词去掉首尾
// 空白之后交给存储。
func TestFeedbackAdminListsPages(t *testing.T) {
	created := timeOf(2026, time.December, 22, 8)
	store := &stubFeedbackStore{
		items: []feedback.ListItem{{
			ID: "f1", Content: "点击没有反应", Contact: "u@example.test", AppVersion: "0.3.0",
			Platform: "android", HasDiagnostics: true, CreatedAt: created,
		}},
		total: 7,
	}
	admin := NewFeedbackAdmin(store, discardLog())
	params := api.GetAdminV1FeedbackParams{Limit: ptr(2), Offset: ptr(4), Query: ptr(" 反应 ")}
	rec := httptest.NewRecorder()
	admin.List(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/feedback", nil), params)
	if rec.Code != http.StatusOK {
		t.Fatalf("列表应回 200，得到 %d：%s", rec.Code, rec.Body.String())
	}
	page := decodeBody[api.AdminFeedbackList](t, rec)
	if page.Total != 7 || page.Limit != 2 || page.Offset != 4 || len(page.Data) != 1 {
		t.Fatalf("列表头不对：%+v", page)
	}
	item := page.Data[0]
	if item.Id != "f1" || item.Content != "点击没有反应" || item.Contact != "u@example.test" ||
		item.AppVersion != "0.3.0" || item.Platform != "android" || !item.HasDiagnostics ||
		!item.CreatedAt.Equal(created) {
		t.Fatalf("反馈字段映射不对：%+v", item)
	}
	if store.listQuery != "反应" || store.listLimit != 2 || store.listOffset != 4 {
		t.Fatalf("应把整理后的搜索词与分页交给存储：%q %d %d", store.listQuery, store.listLimit, store.listOffset)
	}
}

// TestFeedbackAdminListRejectsOutOfRangeParams 核对列表参数越界都回 400。
func TestFeedbackAdminListRejectsOutOfRangeParams(t *testing.T) {
	store := &stubFeedbackStore{listErr: errors.New("参数越界时不应读库")}
	admin := NewFeedbackAdmin(store, discardLog())
	cases := []api.GetAdminV1FeedbackParams{
		{Limit: ptr(0)},
		{Limit: ptr(MaxLimit + 1)},
		{Offset: ptr(-1)},
		{Offset: ptr(MaxOffset + 1)},
		{Query: ptr(strings.Repeat("知", MaxQuery+1))},
	}
	for _, params := range cases {
		rec := httptest.NewRecorder()
		admin.List(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/feedback", nil), params)
		if rec.Code != http.StatusBadRequest || problemCodeOf(t, rec) != "invalid_request" {
			t.Fatalf("参数越界应回 400，得到 %d %s", rec.Code, rec.Body.String())
		}
	}
}

// TestFeedbackAdminReportsStoreFailures 核对列表、读取单条与删除的存储失败都回
// 500 internal，且不带底层错误文本。
func TestFeedbackAdminReportsStoreFailures(t *testing.T) {
	boom := errors.New("pg: boom")
	cases := []struct {
		name string
		call func(*FeedbackAdmin, *httptest.ResponseRecorder)
	}{
		{"列表读取失败", func(a *FeedbackAdmin, rec *httptest.ResponseRecorder) {
			a.List(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/feedback", nil), api.GetAdminV1FeedbackParams{})
		}},
		{"单条读取失败", func(a *FeedbackAdmin, rec *httptest.ResponseRecorder) {
			a.Get(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/feedback/f1", nil), "f1")
		}},
		{"删除失败", func(a *FeedbackAdmin, rec *httptest.ResponseRecorder) {
			a.Delete(rec, httptest.NewRequest(http.MethodDelete, "/admin/v1/feedback/f1", nil), "f1")
		}},
	}
	for _, tc := range cases {
		admin := NewFeedbackAdmin(&stubFeedbackStore{listErr: boom, getErr: boom, delErr: boom}, discardLog())
		rec := httptest.NewRecorder()
		tc.call(admin, rec)
		if rec.Code != http.StatusInternalServerError || problemCodeOf(t, rec) != "internal" {
			t.Fatalf("%s：应回 500 internal，得到 %d %s", tc.name, rec.Code, rec.Body.String())
		}
		if strings.Contains(rec.Body.String(), "boom") {
			t.Fatalf("%s：响应不应带出底层错误：%s", tc.name, rec.Body.String())
		}
	}
}

// TestFeedbackAdminGetsFullDiagnostics 核对读取单条返回诊断摘要全文，编号不存在
// 时回 404 not_found。
func TestFeedbackAdminGetsFullDiagnostics(t *testing.T) {
	created := timeOf(2026, time.December, 22, 8)
	store := &stubFeedbackStore{item: feedback.Item{
		ID: "f1", Content: "同步很慢", Contact: "u@example.test", AppVersion: "0.3.0",
		Platform: "ios", Diagnostics: "设备：iPad；网络：Wi-Fi", CreatedAt: created,
	}}
	admin := NewFeedbackAdmin(store, discardLog())
	rec := httptest.NewRecorder()
	admin.Get(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/feedback/f1", nil), "f1")
	if rec.Code != http.StatusOK {
		t.Fatalf("读取单条应回 200，得到 %d：%s", rec.Code, rec.Body.String())
	}
	detail := decodeBody[api.AdminFeedbackDetail](t, rec)
	if detail.Id != "f1" || detail.Diagnostics != "设备：iPad；网络：Wi-Fi" ||
		detail.Contact != "u@example.test" || !detail.CreatedAt.Equal(created) {
		t.Fatalf("反馈详情不对：%+v", detail)
	}

	missing := NewFeedbackAdmin(&stubFeedbackStore{getErr: feedback.ErrNotFound}, discardLog())
	rec = httptest.NewRecorder()
	missing.Get(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/feedback/absent", nil), "absent")
	if rec.Code != http.StatusNotFound || problemCodeOf(t, rec) != "not_found" {
		t.Fatalf("编号不存在应回 404，得到 %d %s", rec.Code, rec.Body.String())
	}
}

// TestFeedbackAdminDeletesOnce 核对删除反馈成功后回 204 且不再删第二条；编号不
// 存在时回 404。
func TestFeedbackAdminDeletesOnce(t *testing.T) {
	store := &stubFeedbackStore{}
	admin := NewFeedbackAdmin(store, discardLog())
	rec := httptest.NewRecorder()
	admin.Delete(rec, httptest.NewRequest(http.MethodDelete, "/admin/v1/feedback/f1", nil), "f1")
	if rec.Code != http.StatusNoContent || rec.Body.Len() != 0 || store.deleted != "f1" {
		t.Fatalf("删除应回 204 且无正文：%d %q deleted=%q", rec.Code, rec.Body.String(), store.deleted)
	}

	missing := NewFeedbackAdmin(&stubFeedbackStore{delErr: feedback.ErrNotFound}, discardLog())
	rec = httptest.NewRecorder()
	missing.Delete(rec, httptest.NewRequest(http.MethodDelete, "/admin/v1/feedback/absent", nil), "absent")
	if rec.Code != http.StatusNotFound || problemCodeOf(t, rec) != "not_found" {
		t.Fatalf("重复删除应回 404，得到 %d %s", rec.Code, rec.Body.String())
	}
}
