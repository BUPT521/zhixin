package admin

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/glitchtip"
)

// TestErrorsAdminMapsUpstreamNotFound 核对 404 的两种处理：列表里上游 404 按
// 502 处理，单个问题与事件按 404 not_found 返回。
func TestErrorsAdminMapsUpstreamNotFound(t *testing.T) {
	notFound := httptest.NewServer(http.NotFoundHandler())
	t.Cleanup(notFound.Close)
	client, err := glitchtip.New(notFound.URL, "test-token", time.Second)
	if err != nil {
		t.Fatalf("建客户端：%v", err)
	}
	admin := NewErrorsAdmin(client, discardLog())
	rec := httptest.NewRecorder()
	admin.ListIssues(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/errors/issues", nil),
		api.GetAdminV1ErrorsIssuesParams{})
	// 列表路径的上游 404 证明 allowNotFound 为假时落到 upstream_failed。
	if rec.Code != http.StatusBadGateway || problemCodeOf(t, rec) != "upstream_failed" {
		t.Fatalf("列表上游 404 应回 502，得到 %d %s", rec.Code, rec.Body.String())
	}

	admin = newFakeErrorsAdmin(t)
	rec = httptest.NewRecorder()
	admin.GetIssue(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/errors/issues/9", nil), "9")
	if rec.Code != http.StatusNotFound || problemCodeOf(t, rec) != "not_found" {
		t.Fatalf("不存在的问题应回 404，得到 %d %s", rec.Code, rec.Body.String())
	}
	rec = httptest.NewRecorder()
	admin.GetEvent(rec, httptest.NewRequest(http.MethodGet,
		"/admin/v1/errors/issues/9/events/0123456789abcdef0123456789abcdef", nil),
		"9", "0123456789abcdef0123456789abcdef")
	if rec.Code != http.StatusNotFound || problemCodeOf(t, rec) != "not_found" {
		t.Fatalf("不存在的事件应回 404，得到 %d %s", rec.Code, rec.Body.String())
	}
}

// TestErrorsAdminValidatesPagination 覆盖分页参数的边界：条数越界、游标超长与
// 游标带换行都在调上游之前拒绝。
func TestErrorsAdminValidatesPagination(t *testing.T) {
	admin := newFakeErrorsAdmin(t)
	cases := []api.GetAdminV1ErrorsIssuesParams{
		{Limit: ptr(0)},
		{Limit: ptr(maxErrorPageLimit + 1)},
		{Cursor: ptr(strings.Repeat("c", maxCursorLength+1))},
		{Cursor: ptr("ok\r\nbad")},
	}
	for _, params := range cases {
		rec := httptest.NewRecorder()
		admin.ListIssues(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/errors/issues", nil), params)
		if rec.Code != http.StatusBadRequest || problemCodeOf(t, rec) != "invalid_request" {
			t.Fatalf("参数越界应回 400，得到 %d %s", rec.Code, rec.Body.String())
		}
		rec = httptest.NewRecorder()
		admin.ListEvents(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/errors/issues/7/events", nil),
			"7", api.GetAdminV1ErrorsIssuesIdEventsParams{Limit: params.Limit, Cursor: params.Cursor})
		if rec.Code != http.StatusBadRequest {
			t.Fatalf("事件列表参数越界应回 400，得到 %d", rec.Code)
		}
	}
}

// TestErrorsAdminRequiresClientAndRejectsBadUpstream 核对没有配置上游时全部接口
// 回 503，以及上游返回非 JSON 时按 502 upstream_failed 处理。
func TestErrorsAdminRequiresClientAndRejectsBadUpstream(t *testing.T) {
	var notConfigured *ErrorsAdmin
	rec := httptest.NewRecorder()
	notConfigured.ListIssues(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/errors/issues", nil),
		api.GetAdminV1ErrorsIssuesParams{})
	if rec.Code != http.StatusServiceUnavailable || problemCodeOf(t, rec) != "errors_not_configured" {
		t.Fatalf("未配置上游应回 503，得到 %d %s", rec.Code, rec.Body.String())
	}
	for _, call := range []func(*httptest.ResponseRecorder, *http.Request){
		func(rec *httptest.ResponseRecorder, r *http.Request) { notConfigured.GetIssue(rec, r, "7") },
		func(rec *httptest.ResponseRecorder, r *http.Request) { notConfigured.UpdateIssue(rec, r, "7") },
		func(rec *httptest.ResponseRecorder, r *http.Request) {
			notConfigured.ListEvents(rec, r, "7", api.GetAdminV1ErrorsIssuesIdEventsParams{})
		},
		func(rec *httptest.ResponseRecorder, r *http.Request) {
			notConfigured.GetEvent(rec, r, "7", "0123456789abcdef0123456789abcdef")
		},
	} {
		rec = httptest.NewRecorder()
		call(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/errors/issues/7", nil))
		if rec.Code != http.StatusServiceUnavailable || problemCodeOf(t, rec) != "errors_not_configured" {
			t.Fatalf("未配置上游应回 503，得到 %d %s", rec.Code, rec.Body.String())
		}
	}

	bad := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte(`not-json`))
	}))
	t.Cleanup(bad.Close)
	client, err := glitchtip.New(bad.URL, "test-token", time.Second)
	if err != nil {
		t.Fatalf("建客户端：%v", err)
	}
	admin := NewErrorsAdmin(client, discardLog())
	rec = httptest.NewRecorder()
	admin.ListIssues(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/errors/issues", nil),
		api.GetAdminV1ErrorsIssuesParams{})
	if rec.Code != http.StatusBadGateway || problemCodeOf(t, rec) != "upstream_failed" {
		t.Fatalf("上游响应不是 JSON 应回 502，得到 %d %s", rec.Code, rec.Body.String())
	}
}
