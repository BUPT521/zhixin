package admin

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/glitchtip"
)

const (
	issuesPath = "/api/0/organizations/zhixin/issues/"
	issueSeven = issuesPath + "7/"
	issueEight = issuesPath + "8/"
	issueNine  = issuesPath + "9/"
	eventsPath = issueSeven + "events/"
)

// fakeGlitchTip 按路径回应客户端请求，覆盖列表、单个问题、状态更新、事件列表
// 与事件详情，以及上游 403、404 与非 JSON 响应。
func fakeGlitchTip(w http.ResponseWriter, r *http.Request) {
	switch {
	case r.URL.Path == issuesPath && r.Method == http.MethodGet:
		w.Header().Set("Link", `<https://errors.test`+issuesPath+`?cursor=next1>; rel="next", `+
			`<https://errors.test`+issuesPath+`?cursor=prev>; rel="previous"`)
		w.Header().Set("X-Hits", "42")
		_, _ = w.Write([]byte(`[
			{"id":7,"count":3,"type":"Error","status":"unresolved","title":"boom",
			 "metadata":{"type":"ValueError"},"firstSeen":"2026-12-20T10:00:00Z","lastSeen":"2026-12-22T10:00:00Z"},
			{"id":"8","count":"5","status":"ignored","message":"muted one",
			 "metadata":{"type":"KeyError","value":"v"},"firstSeen":"2026-12-21T10:00:00Z","lastSeen":"2026-12-21T11:00:00Z"}]`))
	case r.URL.Path == issuesPath:
		http.NotFound(w, r)
	case r.URL.Path == issueSeven && r.Method == http.MethodGet:
		_, _ = w.Write([]byte(`{"id":7,"count":3,"status":"unresolved","title":"boom",
			"metadata":{"type":"ValueError"},"firstSeen":"2026-12-20T10:00:00Z","lastSeen":"2026-12-22T10:00:00Z"}`))
	case r.URL.Path == issueSeven && r.Method == http.MethodPut:
		var body struct {
			Status string `json:"status"`
		}
		_ = json.NewDecoder(r.Body).Decode(&body)
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(`{"id":7,"count":3,"status":"` + body.Status + `","title":"boom"}`))
	case r.URL.Path == issueEight:
		http.Error(w, "forbidden", http.StatusForbidden)
	case r.URL.Path == issueNine:
		http.NotFound(w, r)
	case r.URL.Path == eventsPath:
		w.Header().Set("X-Hits", "9")
		_, _ = w.Write([]byte(`[{"id":"evt1","event_id":"0123456789abcdef0123456789abcdef",
			"date_created":"2026-12-22T09:00:00Z","platform":"go","title":"boom","type":"Error"}]`))
	case r.URL.Path == eventsPath+"0123456789abcdef0123456789abcdef/":
		_, _ = w.Write([]byte(`{"id":"evt1","eventID":"0123456789abcdef0123456789abcdef",
			"dateCreated":"2026-12-22T09:00:00Z","platform":"go","title":"boom","type":"Error",
			"metadata":{"type":"ValueError"},
			"entries":[{"type":"exception","data":{"values":[{"type":"ValueError","value":"bad",
				"stacktrace":{"frames":[
					{"filename":"main.go","function":"main","module":"m","package":"p","lineNo":12,"colNo":3,"inApp":true},
					{"filename":"old.go","function":"f","lineno":4,"colno":5,"in_app":true}]}}]}}]}`))
	default:
		http.NotFound(w, r)
	}
}

// newFakeErrorsAdmin 把管理接口接到假上游，令牌与超时按客户端的正常值班配置。
func newFakeErrorsAdmin(t *testing.T) *ErrorsAdmin {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(fakeGlitchTip))
	t.Cleanup(srv.Close)
	client, err := glitchtip.New(srv.URL, "test-token", time.Second)
	if err != nil {
		t.Fatalf("建客户端：%v", err)
	}
	return NewErrorsAdmin(client, discardLog())
}

// TestErrorsAdminListsIssuesAndEvents 覆盖问题列表、事件列表与事件详情：分页游标、
// X-Hits 总数、字段映射与堆栈帧的安全子集都按契约组装。
func TestErrorsAdminListsIssuesAndEvents(t *testing.T) {
	admin := newFakeErrorsAdmin(t)

	rec := httptest.NewRecorder()
	admin.ListIssues(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/errors/issues", nil),
		api.GetAdminV1ErrorsIssuesParams{})
	if rec.Code != http.StatusOK {
		t.Fatalf("问题列表应回 200，得到 %d：%s", rec.Code, rec.Body.String())
	}
	page := decodeBody[api.AdminErrorIssuePage](t, rec)
	if page.Total != 42 || page.NextCursor != "next1" || !page.HasMore || len(page.Issues) != 2 {
		t.Fatalf("问题列表分页不对：%+v", page)
	}
	first, second := page.Issues[0], page.Issues[1]
	if first.Id != "7" || first.Type != "ValueError" || first.Summary != "boom" ||
		first.EventCount != 3 || first.Resolved || first.Muted {
		t.Fatalf("问题字段映射不对：%+v", first)
	}
	if second.Id != "8" || second.EventCount != 5 || second.Summary != "muted one" || !second.Muted {
		t.Fatalf("第二个问题的字段映射不对：%+v", second)
	}

	rec = httptest.NewRecorder()
	admin.GetIssue(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/errors/issues/7", nil), "7")
	if rec.Code != http.StatusOK {
		t.Fatalf("问题详情应回 200，得到 %d：%s", rec.Code, rec.Body.String())
	}
	issue := decodeBody[api.AdminErrorIssue](t, rec)
	if issue.Id != "7" || issue.Type != "ValueError" || issue.LastSeen.IsZero() {
		t.Fatalf("问题详情不对：%+v", issue)
	}

	rec = httptest.NewRecorder()
	admin.ListEvents(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/errors/issues/7/events", nil),
		"7", api.GetAdminV1ErrorsIssuesIdEventsParams{})
	if rec.Code != http.StatusOK {
		t.Fatalf("事件列表应回 200，得到 %d：%s", rec.Code, rec.Body.String())
	}
	events := decodeBody[api.AdminErrorEventPage](t, rec)
	if events.Total != 9 || len(events.Events) != 1 || events.HasMore {
		t.Fatalf("事件列表分页不对：%+v", events)
	}
	event := events.Events[0]
	if event.Id != "evt1" || event.EventId != "0123456789abcdef0123456789abcdef" ||
		event.Platform != "go" || event.Summary != "boom" || event.Type != "Error" {
		t.Fatalf("事件列表字段映射不对：%+v", event)
	}

	rec = httptest.NewRecorder()
	admin.GetEvent(rec, httptest.NewRequest(http.MethodGet,
		"/admin/v1/errors/issues/7/events/0123456789abcdef0123456789abcdef", nil),
		"7", "0123456789abcdef0123456789abcdef")
	if rec.Code != http.StatusOK {
		t.Fatalf("事件详情应回 200，得到 %d：%s", rec.Code, rec.Body.String())
	}
	detail := decodeBody[api.AdminErrorEvent](t, rec)
	if detail.Id != "evt1" || detail.Type != "ValueError" || len(detail.Frames) != 2 {
		t.Fatalf("事件详情不对：%+v", detail)
	}
	if detail.Frames[0].Line != 12 || detail.Frames[0].Column != 3 || !detail.Frames[0].InApp ||
		detail.Frames[1].Line != 4 || detail.Frames[1].Column != 5 || !detail.Frames[1].InApp {
		t.Fatalf("堆栈帧行列不对：%+v", detail.Frames)
	}
}

// TestErrorsAdminUpdatesIssueStatus 覆盖问题状态更新：resolved 与 unresolved 都
// 转发，未知取值在本地拒绝，上游拒绝写权限时回 502 并说明缺的权限。
func TestErrorsAdminUpdatesIssueStatus(t *testing.T) {
	admin := newFakeErrorsAdmin(t)
	update := func(id, body string) *httptest.ResponseRecorder {
		rec := httptest.NewRecorder()
		admin.UpdateIssue(rec, httptest.NewRequest(http.MethodPut, "/admin/v1/errors/issues/"+id,
			strings.NewReader(body)), id)
		return rec
	}
	rec := update("7", `{"status":"resolved"}`)
	if rec.Code != http.StatusOK {
		t.Fatalf("解决应回 200，得到 %d：%s", rec.Code, rec.Body.String())
	}
	if issue := decodeBody[api.AdminErrorIssue](t, rec); !issue.Resolved || issue.Id != "7" {
		t.Fatalf("更新之后的返回不对：%+v", issue)
	}
	rec = update("7", `{"status":"unresolved"}`)
	if rec.Code != http.StatusOK || decodeBody[api.AdminErrorIssue](t, rec).Resolved {
		t.Fatalf("重新打开应回未解决：%d %s", rec.Code, rec.Body.String())
	}
	rec = update("7", `{"status":"ignored"}`)
	if rec.Code != http.StatusBadRequest || problemCodeOf(t, rec) != "invalid_request" {
		t.Fatalf("未知状态应回 400，得到 %d %s", rec.Code, rec.Body.String())
	}
	rec = update("8", `{"status":"resolved"}`)
	if rec.Code != http.StatusBadGateway || problemCodeOf(t, rec) != "upstream_failed" ||
		!strings.Contains(rec.Body.String(), "event:write") {
		t.Fatalf("上游拒绝写权限应回 502 并说明权限：%d %s", rec.Code, rec.Body.String())
	}
}

// TestErrorsAdminRejectsBadIDsAndBodies 覆盖四个处理器在上游调用之前的校验：
// 编号格式不对、状态取值不在枚举里、请求体不是 JSON 都回 400。
func TestErrorsAdminRejectsBadIDsAndBodies(t *testing.T) {
	admin := newFakeErrorsAdmin(t)
	cases := []struct {
		name string
		call func(*httptest.ResponseRecorder, *http.Request)
	}{
		{"问题编号不是数字", func(rec *httptest.ResponseRecorder, r *http.Request) { admin.GetIssue(rec, r, "abc") }},
		{"更新时编号不是数字", func(rec *httptest.ResponseRecorder, r *http.Request) { admin.UpdateIssue(rec, r, "abc") }},
		{"更新请求体不是 JSON", func(rec *httptest.ResponseRecorder, r *http.Request) {
			admin.UpdateIssue(rec, r, "7")
		}},
		{"事件列表的问题编号不是数字", func(rec *httptest.ResponseRecorder, r *http.Request) {
			admin.ListEvents(rec, r, "abc", api.GetAdminV1ErrorsIssuesIdEventsParams{})
		}},
		{"事件详情的问题编号不是数字", func(rec *httptest.ResponseRecorder, r *http.Request) {
			admin.GetEvent(rec, r, "abc", "0123456789abcdef0123456789abcdef")
		}},
		{"事件编号格式不对", func(rec *httptest.ResponseRecorder, r *http.Request) {
			admin.GetEvent(rec, r, "7", "not-an-event")
		}},
	}
	for _, tc := range cases {
		body := ""
		if tc.name == "更新请求体不是 JSON" {
			body = "broken"
		}
		rec := httptest.NewRecorder()
		tc.call(rec, httptest.NewRequest(http.MethodPut, "/admin/v1/errors/issues/7", strings.NewReader(body)))
		if rec.Code != http.StatusBadRequest || problemCodeOf(t, rec) != "invalid_request" {
			t.Fatalf("%s：应回 400 invalid_request，得到 %d %s", tc.name, rec.Code, rec.Body.String())
		}
	}

	// 更新一个上游已经不存在的问题：allowNotFound 为真时按 404 返回。
	rec := httptest.NewRecorder()
	admin.UpdateIssue(rec, httptest.NewRequest(http.MethodPut, "/admin/v1/errors/issues/9",
		strings.NewReader(`{"status":"resolved"}`)), "9")
	if rec.Code != http.StatusNotFound || problemCodeOf(t, rec) != "not_found" {
		t.Fatalf("更新不存在的应回 404，得到 %d %s", rec.Code, rec.Body.String())
	}

	// 事件列表的上游失败与问题不存在都按 404 返回。
	rec = httptest.NewRecorder()
	admin.ListEvents(rec, httptest.NewRequest(http.MethodGet, "/admin/v1/errors/issues/9/events", nil),
		"9", api.GetAdminV1ErrorsIssuesIdEventsParams{})
	if rec.Code != http.StatusNotFound || problemCodeOf(t, rec) != "not_found" {
		t.Fatalf("不存在的问题下的事件列表应回 404，得到 %d %s", rec.Code, rec.Body.String())
	}
}
