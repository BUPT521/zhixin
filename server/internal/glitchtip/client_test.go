package glitchtip

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

const (
	testToken = "read-token-should-never-leak"
	testEvent = "0123456789abcdef0123456789abcdef"
)

func TestListIssuesAuthPaginationAndMapping(t *testing.T) {
	var gotPath, gotAuth, gotStatus, gotLimit, gotCursor string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotPath, gotAuth = r.URL.Path, r.Header.Get("Authorization")
		gotStatus, gotLimit, gotCursor = r.URL.Query().Get("query"), r.URL.Query().Get("limit"), r.URL.Query().Get("cursor")
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("X-Hits", "9")
		w.Header().Set("Link", `{<https://example.test/issues/?limit=2>; rel="previous"; results="false", <https://example.test/issues/?cursor=next-page&limit=2>; rel="next"; results="true"}`)
		_, _ = w.Write([]byte(`[{"id":"7","count":"3","type":"error","status":"unresolved","title":"StateError: boom","metadata":{"type":"StateError","value":"boom"},"firstSeen":"2026-12-18T09:00:00Z","lastSeen":"2026-12-18T10:00:00Z"}]`))
	}))
	defer server.Close()

	client, err := New(server.URL+"/errors", testToken, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	page, err := client.ListIssues(context.Background(), ListQuery{Status: "unresolved", Limit: 2, Cursor: "abc"})
	if err != nil {
		t.Fatal(err)
	}
	if gotPath != "/errors/api/0/organizations/zhixin/issues/" || gotAuth != "Bearer "+testToken {
		t.Fatalf("path=%q auth=%q", gotPath, gotAuth)
	}
	if gotStatus != "is:unresolved" || gotLimit != "2" || gotCursor != "abc" {
		t.Fatalf("query status=%q limit=%q cursor=%q", gotStatus, gotLimit, gotCursor)
	}
	if page.NextCursor != "next-page" || page.Total != 9 || len(page.Issues) != 1 {
		t.Fatalf("page = %+v", page)
	}
	issue := page.Issues[0]
	if issue.ID != "7" || issue.Type != "StateError" || issue.Summary != "StateError: boom" ||
		issue.EventCount != 3 || issue.Resolved || issue.Muted || issue.FirstSeen.IsZero() {
		t.Fatalf("issue = %+v", issue)
	}
}

func TestListAndGetEventsOnlyExposeSafeFrameFields(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/errors/api/0/organizations/zhixin/issues/7/events/" {
			w.Header().Set("X-Hits", "2")
			w.Header().Set("Link", `<https://example.test/events/?cursor=c2>; rel="next"`)
			_, _ = w.Write([]byte(`[{"id":"evt-1","event_id":"a1","date_created":"2026-12-18T09:00:00Z","platform":"flutter","title":"StateError: boom","metadata":{"type":"StateError"}}]`))
			return
		}
		if r.URL.Path == "/errors/api/0/organizations/zhixin/issues/7/events/"+testEvent+"/" {
			_, _ = w.Write([]byte(`{"id":"evt-detail","eventID":"a1","dateCreated":"2026-12-18T09:00:00Z","platform":"flutter","title":"StateError: boom","type":"error","metadata":{"type":"StateError"},"entries":[{"type":"exception","data":{"values":[{"type":"StateError","value":"boom","stacktrace":{"frames":[{"filename":"main.dart","function":"main","package":"zhixin","lineNo":42,"colNo":7,"inApp":true,"vars":{"secret":"must-not-leak"}},{"filename":"runner.dart","function":"run","lineno":10,"colno":3,"in_app":false}]}}]}}]}`))
			return
		}
		http.NotFound(w, r)
	}))
	defer server.Close()
	client, err := New(server.URL+"/errors", testToken, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	events, err := client.ListEvents(context.Background(), "7", ListQuery{Limit: 20})
	if err != nil {
		t.Fatal(err)
	}
	if len(events.Events) != 1 || events.Events[0].EventID != "a1" || events.Events[0].Type != "StateError" || events.NextCursor != "c2" || events.Total != 2 {
		t.Fatalf("events = %+v", events)
	}
	detail, err := client.GetEvent(context.Background(), "7", testEvent)
	if err != nil {
		t.Fatal(err)
	}
	if detail.EventID != "a1" || detail.Type != "StateError" || len(detail.Frames) != 2 {
		t.Fatalf("detail = %+v", detail)
	}
	if detail.Frames[0].Filename != "main.dart" || detail.Frames[0].Line != 42 ||
		detail.Frames[0].Column != 7 || !detail.Frames[0].InApp || detail.Frames[0].Package != "zhixin" {
		t.Fatalf("frame = %+v", detail.Frames[0])
	}
	if detail.Frames[1].Line != 10 || detail.Frames[1].Column != 3 || detail.Frames[1].InApp {
		t.Fatalf("snake case frame = %+v", detail.Frames[1])
	}
	encoded, _ := json.Marshal(detail)
	if strings.Contains(string(encoded), "must-not-leak") || strings.Contains(string(encoded), "vars") {
		t.Fatalf("event detail leaked local variables: %s", encoded)
	}
}

func TestClientMapsUpstreamFailuresWithoutSecrets(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Query().Get("case") {
		case "status":
			http.Error(w, "upstream internals "+testToken, http.StatusInternalServerError)
		case "notfound":
			http.Error(w, "missing", http.StatusNotFound)
		case "badjson":
			_, _ = w.Write([]byte(`{"not":"a list"}`))
		case "large":
			_, _ = w.Write([]byte(strings.Repeat("x", int(maxResponseBytes)+1)))
		case "slow":
			time.Sleep(150 * time.Millisecond)
			_, _ = w.Write([]byte(`[]`))
		default:
			_, _ = w.Write([]byte(`[]`))
		}
	}))
	defer server.Close()
	client, err := New(server.URL+"/errors", testToken, 3*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	slowClient, err := New(server.URL+"/errors", testToken, 40*time.Millisecond)
	if err != nil {
		t.Fatal(err)
	}
	call := func(c *Client, query, path string) error {
		_, err := c.get(context.Background(), c.endpoint(path)+"?"+query, nil, &[]Issue{})
		if err == nil {
			t.Fatalf("%s: want error", query)
		}
		if strings.Contains(err.Error(), testToken) || strings.Contains(err.Error(), "upstream internals") {
			t.Fatalf("%s: error leaked upstream detail: %v", query, err)
		}
		return err
	}
	var statusErr *StatusError
	if err := call(client, "case=status", "issues"); !errors.As(err, &statusErr) || statusErr.StatusCode != 500 {
		t.Fatalf("status error = %T %v", err, err)
	}
	if err := call(client, "case=notfound", "issues"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("notfound = %v", err)
	}
	if err := call(client, "case=badjson", "issues"); !errors.Is(err, ErrInvalidResponse) {
		t.Fatalf("badjson = %v", err)
	}
	if err := call(client, "case=large", "issues"); !errors.Is(err, ErrResponseTooLarge) {
		t.Fatalf("large = %v", err)
	}
	if err := call(slowClient, "case=slow", "issues"); err == nil || errors.Is(err, ErrNotFound) ||
		errors.Is(err, ErrInvalidResponse) {
		t.Fatalf("slow = %v", err)
	}
}

func TestNewRejectsPartialAndBadInputs(t *testing.T) {
	if _, err := New("", "token", time.Second); err == nil {
		t.Fatal("empty URL should fail")
	}
	if _, err := New("ftp://example.test", "token", time.Second); err == nil {
		t.Fatal("non-http URL should fail")
	}
	if _, err := New("https://example.test", "bad token", time.Second); err == nil {
		t.Fatal("token with whitespace should fail")
	}
	client, err := New("https://example.test/errors/", "token", 0)
	if err != nil || client.base != "https://example.test/errors" {
		t.Fatalf("client=%+v err=%v", client, err)
	}
}

func TestMetaFromHeaderIgnoresResultsFalseNextLink(t *testing.T) {
	h := http.Header{}
	h.Set("Link", `<https://example.test/issues/?cursor=prev>; rel="previous"; results="true", <https://example.test/issues/?cursor=done>; rel="next"; results="false"`)
	if got := metaFromHeader(h); got.NextCursor != "" {
		t.Fatalf("results=false 时 NextCursor 应为空，得到 %q", got.NextCursor)
	}
}

func TestRejectNonLoopbackHTTP(t *testing.T) {
	for _, url := range []string{"http://example.test", "http://192.0.2.1", "http://localhost.example.test"} {
		if _, err := New(url, "test-token", 0); err == nil {
			t.Errorf("accepted %s", url)
		}
	}
}
