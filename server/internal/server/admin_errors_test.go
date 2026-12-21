package server

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
)

func TestAdminErrorsUnconfiguredAndOtherAdminTabsStillWork(t *testing.T) {
	h := newHarness(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken})
	var p problem
	if code := h.json("GET", "/admin/v1/errors/issues", testAdminToken, nil, &p); code != http.StatusServiceUnavailable ||
		p.Code != "errors_not_configured" {
		t.Fatalf("unconfigured errors: code=%d problem=%+v", code, p)
	}
	if code := h.json("GET", "/admin/v1/providers", testAdminToken, nil, nil); code != http.StatusOK {
		t.Fatalf("other admin tab should stay available: %d", code)
	}
}

func TestAdminIssueStatus(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "PUT" || r.Header.Get("Authorization") != "Bearer test-upstream" || r.Header.Get("Content-Type") != "application/json" {
			t.Error("unexpected upstream request")
		}
		if r.URL.Path == "/errors/api/0/organizations/zhixin/issues/8/" {
			http.Error(w, "private", 403)
			return
		}
		if r.URL.Path != "/errors/api/0/organizations/zhixin/issues/7/" {
			t.Errorf("unexpected path %s", r.URL.Path)
		}
		var fields map[string]string
		if err := json.NewDecoder(r.Body).Decode(&fields); err != nil || len(fields) != 1 {
			t.Error("invalid payload")
		}
		_ = json.NewEncoder(w).Encode(map[string]string{"id": "7", "count": "1", "status": fields["status"]})
	}))
	defer upstream.Close()
	h := newHarness(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken, "ZHIXIN_GLITCHTIP_URL": upstream.URL + "/errors", "ZHIXIN_GLITCHTIP_TOKEN": "test-upstream"})
	const path = "/admin/v1/errors/issues/"
	for _, status := range []string{"resolved", "unresolved"} {
		var item api.AdminErrorIssue
		if code := h.json("PUT", path+"7", testAdminToken, map[string]string{"status": status}, &item); code != 200 || item.Id != "7" || item.Resolved != (status == "resolved") {
			t.Fatalf("%s: %d %+v", status, code, item)
		}
	}
	for _, in := range []map[string]string{{}, {"status": "ignored"}, {"status": "resolved", "assignedTo": "unknown"}} {
		if code := h.json("PUT", path+"7", testAdminToken, in, nil); code != 400 {
			t.Fatalf("invalid input: %d", code)
		}
	}
	in := map[string]string{"status": "resolved"}
	if code := h.json("PUT", path+"7", "", in, nil); code != 401 {
		t.Fatalf("no admin: %d", code)
	}
	if code := h.json("PUT", path+"abc", testAdminToken, in, nil); code != 400 {
		t.Fatalf("bad id: %d", code)
	}
	if code := h.json("PUT", path+"8", testAdminToken, in, nil); code != 502 {
		t.Fatalf("forbidden upstream: %d", code)
	}
}

func TestAdminErrorsProxyListDetailAndStack(t *testing.T) {
	eventID := "0123456789abcdef0123456789abcdef"
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer glitchtip-readonly-secret" {
			t.Errorf("upstream received unexpected Authorization header")
			http.Error(w, "bad auth", http.StatusUnauthorized)
			return
		}
		switch r.URL.Path {
		case "/errors/api/0/organizations/zhixin/issues/":
			if r.URL.Query().Get("query") == "is:ignored" {
				http.Error(w, "upstream body with glitchtip-readonly-secret", http.StatusInternalServerError)
				return
			}
			w.Header().Set("Link", `<https://example.test/issues/?cursor=next-cursor>; rel="next"`)
			w.Header().Set("X-Hits", "9")
			_, _ = w.Write([]byte(`[{"id":"7","count":"3","type":"error","status":"unresolved","title":"StateError: boom","metadata":{"type":"StateError"},"firstSeen":"2026-12-18T09:00:00Z","lastSeen":"2026-12-18T10:00:00Z"}]`))
		case "/errors/api/0/organizations/zhixin/issues/7/":
			_, _ = w.Write([]byte(`{"id":"7","count":"3","type":"error","status":"resolved","title":"StateError: boom","metadata":{"type":"StateError"},"firstSeen":"2026-12-18T09:00:00Z","lastSeen":"2026-12-18T10:00:00Z"}`))
		case "/errors/api/0/organizations/zhixin/issues/7/events/":
			w.Header().Set("X-Hits", "1")
			_, _ = w.Write([]byte(`[{"id":"` + eventID + `","event_id":"client-event","date_created":"2026-12-18T09:00:00Z","platform":"flutter","title":"StateError: boom","metadata":{"type":"StateError"}}]`))
		case "/errors/api/0/organizations/zhixin/issues/7/events/" + eventID + "/":
			_, _ = w.Write([]byte(`{"id":"` + eventID + `","eventID":"client-event","dateCreated":"2026-12-18T09:00:00Z","platform":"flutter","title":"StateError: boom","metadata":{"type":"StateError"},"entries":[{"type":"exception","data":{"values":[{"type":"StateError","value":"boom","stacktrace":{"frames":[{"filename":"main.dart","function":"main","package":"zhixin","lineNo":42,"colNo":7,"inApp":true,"vars":{"local":"must-not-leak"}}]}}]}}]}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer upstream.Close()
	h := newHarness(t, map[string]string{
		"ZHIXIN_ADMIN_TOKEN":     testAdminToken,
		"ZHIXIN_GLITCHTIP_URL":   upstream.URL + "/errors",
		"ZHIXIN_GLITCHTIP_TOKEN": "glitchtip-readonly-secret",
	})

	var page api.AdminErrorIssuePage
	if code := h.json("GET", "/admin/v1/errors/issues?status=unresolved&limit=2", testAdminToken, nil, &page); code != http.StatusOK {
		t.Fatalf("list status = %d", code)
	}
	if len(page.Issues) != 1 || page.Issues[0].Id != "7" || page.Issues[0].Type != "StateError" ||
		page.NextCursor != "next-cursor" || !page.HasMore || page.Total != 9 {
		t.Fatalf("page = %+v", page)
	}
	var detail api.AdminErrorIssue
	if code := h.json("GET", "/admin/v1/errors/issues/7", testAdminToken, nil, &detail); code != http.StatusOK || !detail.Resolved {
		t.Fatalf("detail status=%d detail=%+v", code, detail)
	}
	var events api.AdminErrorEventPage
	if code := h.json("GET", "/admin/v1/errors/issues/7/events?limit=20", testAdminToken, nil, &events); code != http.StatusOK ||
		len(events.Events) != 1 || events.Events[0].EventId != "client-event" {
		t.Fatalf("events status=%d events=%+v", code, events)
	}
	resp := h.do("GET", "/admin/v1/errors/issues/7/events/"+eventID, testAdminToken, nil, nil)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("event detail status = %d", resp.StatusCode)
	}
	raw, _ := io.ReadAll(resp.Body)
	if strings.Contains(string(raw), "must-not-leak") || strings.Contains(string(raw), "glitchtip-readonly-secret") ||
		strings.Contains(string(raw), "vars") {
		t.Fatalf("event detail leaked raw or token data: %s", raw)
	}
	var event api.AdminErrorEvent
	if err := json.Unmarshal(raw, &event); err != nil {
		t.Fatal(err)
	}
	if len(event.Frames) != 1 || event.Frames[0].Line != 42 || event.Frames[0].Column != 7 ||
		!event.Frames[0].InApp || event.Frames[0].Package != "zhixin" {
		t.Fatalf("event = %+v", event)
	}

	var p problem
	if code := h.json("GET", "/admin/v1/errors/issues?status=ignored", testAdminToken, nil, &p); code != http.StatusBadGateway ||
		p.Code != "upstream_failed" {
		t.Fatalf("upstream error status=%d problem=%+v", code, p)
	}
	if code := h.json("GET", fmt.Sprintf("/admin/v1/errors/issues/%s", "not-a-number"), testAdminToken, nil, &p); code != http.StatusBadRequest {
		t.Fatalf("invalid issue id status = %d", code)
	}
}
