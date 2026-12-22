package glitchtip

import (
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

type failingReader struct{ err error }

func (f failingReader) Read([]byte) (int, error) { return 0, f.err }
func (f failingReader) Close() error             { return nil }

func TestGetIssueAndSetResolved(t *testing.T) {
	var gotMethod, gotPath, gotBody string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotMethod, gotPath = r.Method, r.URL.Path
		switch r.URL.Path {
		case "/errors/api/0/organizations/zhixin/issues/42/":
			if r.Method == http.MethodGet {
				_, _ = w.Write([]byte(`{"id":42,"count":11,"type":"warning","status":"ignored","message":"fallback msg","metadata":{}}`))
				return
			}
			var body map[string]string
			_ = json.NewDecoder(r.Body).Decode(&body)
			gotBody = body["status"]
			_, _ = w.Write([]byte(`{"id":"42","count":"11","type":"error","status":"` + body["status"] + `","metadata":{"type":"RangeError","value":"out of bounds"}}`))
		case "/errors/api/0/organizations/zhixin/issues/bad-count/":
			_, _ = w.Write([]byte(`{"id":"bad-count","count":"abc","status":"unresolved"}`))
		case "/errors/api/0/organizations/zhixin/issues/mismatch-id/":
			_, _ = w.Write([]byte(`{"id":"other","count":"1","status":"resolved"}`))
		case "/errors/api/0/organizations/zhixin/issues/mismatch-status/":
			_, _ = w.Write([]byte(`{"id":"mismatch-status","count":"1","status":"unresolved"}`))
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(server.Close)

	client, err := New(server.URL+"/errors", testToken, time.Second)
	if err != nil {
		t.Fatal(err)
	}

	issue, err := client.GetIssue(t.Context(), "42")
	if err != nil {
		t.Fatal(err)
	}
	if issue.ID != "42" || issue.EventCount != 11 || issue.Type != "warning" ||
		issue.Summary != "fallback msg" || !issue.Muted || issue.Resolved {
		t.Fatalf("GetIssue(42) = %+v", issue)
	}

	if _, err := client.GetIssue(t.Context(), "missing"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("GetIssue(missing) = %v, want ErrNotFound", err)
	}
	if _, err := client.GetIssue(t.Context(), "bad-count"); !errors.Is(err, ErrInvalidResponse) {
		t.Fatalf("GetIssue(bad-count) = %v, want ErrInvalidResponse", err)
	}

	resolved, err := client.SetResolved(t.Context(), "42", true)
	if err != nil {
		t.Fatal(err)
	}
	if gotMethod != http.MethodPut || gotPath != "/errors/api/0/organizations/zhixin/issues/42/" || gotBody != "resolved" {
		t.Fatalf("SetResolved(true) sent method=%q path=%q status=%q", gotMethod, gotPath, gotBody)
	}
	if !resolved.Resolved || resolved.Muted || resolved.Type != "RangeError" || resolved.Summary != "out of bounds" {
		t.Fatalf("SetResolved(true) = %+v", resolved)
	}

	unresolved, err := client.SetResolved(t.Context(), "42", false)
	if err != nil {
		t.Fatal(err)
	}
	if gotBody != "unresolved" || unresolved.Resolved || unresolved.Muted {
		t.Fatalf("SetResolved(false) body=%q issue=%+v", gotBody, unresolved)
	}

	if _, err := client.SetResolved(t.Context(), "mismatch-id", true); !errors.Is(err, ErrInvalidResponse) {
		t.Fatalf("SetResolved(mismatch-id) = %v, want ErrInvalidResponse", err)
	}
	if _, err := client.SetResolved(t.Context(), "mismatch-status", true); !errors.Is(err, ErrInvalidResponse) {
		t.Fatalf("SetResolved(mismatch-status) = %v, want ErrInvalidResponse", err)
	}
	if _, err := client.SetResolved(t.Context(), "missing", true); !errors.Is(err, ErrNotFound) {
		t.Fatalf("SetResolved(missing) = %v, want ErrNotFound", err)
	}
}

func TestFlexibleStringUnmarshalJSON(t *testing.T) {
	var fs flexibleString
	if err := fs.UnmarshalJSON([]byte("null")); err != nil || fs != "" {
		t.Fatalf("null: got %q err=%v", fs, err)
	}
	if err := fs.UnmarshalJSON([]byte(`"99"`)); err != nil || fs != "99" {
		t.Fatalf("string: got %q err=%v", fs, err)
	}
	if err := fs.UnmarshalJSON([]byte(` 123 `)); err != nil || fs != "123" {
		t.Fatalf("number: got %q err=%v", fs, err)
	}
	if err := fs.UnmarshalJSON([]byte(`"unterminated`)); err == nil {
		t.Fatal("expected error for malformed quoted string")
	}
}

func TestListAndEventFallbacksAndErrors(t *testing.T) {
	var gotQuery string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotQuery = r.URL.RawQuery
		switch r.URL.Path {
		case "/errors/api/0/organizations/zhixin/issues/":
			if r.URL.Query().Get("cursor") == "err" {
				w.WriteHeader(http.StatusBadGateway)
				return
			}
			_, _ = w.Write([]byte(`[{"id":"1","count":"bad","status":"unresolved"}]`))
		case "/errors/api/0/organizations/zhixin/issues/7/events/":
			if r.URL.Query().Get("cursor") == "err" {
				w.WriteHeader(http.StatusServiceUnavailable)
				return
			}
			_, _ = w.Write([]byte(`[
				{"id":"e1","type":"warning","message":"event msg","metadata":{}},
				{"id":"e2","type":"error","metadata":{"value":"meta val"}}
			]`))
		case "/errors/api/0/organizations/zhixin/issues/7/events/fallback/":
			_, _ = w.Write([]byte(`{
				"id":"e3","eventID":"ev3","platform":"dart","type":"error","metadata":{},
				"entries":[
					{"type":"message","data":{"values":[{"type":"Ignored","value":"nope"}]}},
					{"type":"exception","data":{"values":[
						{"type":"Empty","value":"no frames","stacktrace":{"frames":[]}},
						{"type":"TimeoutException","value":"timed out","stacktrace":{"frames":[{"filename":"net.dart","function":"fetch","lineNo":12}]}}
					]}}
				]
			}`))
		case "/errors/api/0/organizations/zhixin/issues/7/events/raw-fallback/":
			_, _ = w.Write([]byte(`{"id":"e4","type":"default","message":"msg summary","metadata":{},"entries":[]}`))
		case "/errors/api/0/organizations/zhixin/issues/7/events/meta-fallback/":
			_, _ = w.Write([]byte(`{"id":"e5","type":"default","metadata":{"value":"meta summary"},"entries":[]}`))
		case "/errors/api/0/organizations/zhixin/issues/7/events/fail/":
			w.WriteHeader(http.StatusInternalServerError)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(server.Close)

	client, err := New(server.URL+"/errors", testToken, time.Second)
	if err != nil {
		t.Fatal(err)
	}

	if _, err := client.ListIssues(t.Context(), ListQuery{Status: "all"}); !errors.Is(err, ErrInvalidResponse) {
		t.Fatalf("ListIssues(bad count) = %v, want ErrInvalidResponse", err)
	}
	if strings.Contains(gotQuery, "query=") {
		t.Fatalf("status=all should omit query param, got %q", gotQuery)
	}
	var statusErr *StatusError
	if _, err := client.ListIssues(t.Context(), ListQuery{Cursor: "err"}); !errors.As(err, &statusErr) || statusErr.StatusCode != 502 {
		t.Fatalf("ListIssues(502) = %T %v", err, err)
	}

	events, err := client.ListEvents(t.Context(), "7", ListQuery{})
	if err != nil {
		t.Fatal(err)
	}
	if len(events.Events) != 2 || events.Events[0].Type != "warning" || events.Events[0].Summary != "event msg" ||
		events.Events[1].Summary != "meta val" {
		t.Fatalf("events = %+v", events.Events)
	}
	if _, err := client.ListEvents(t.Context(), "7", ListQuery{Cursor: "err"}); !errors.As(err, &statusErr) || statusErr.StatusCode != 503 {
		t.Fatalf("ListEvents(503) = %T %v", err, err)
	}

	d1, err := client.GetEvent(t.Context(), "7", "fallback")
	if err != nil {
		t.Fatal(err)
	}
	if d1.Type != "TimeoutException" || d1.Summary != "timed out" || len(d1.Frames) != 1 || d1.Frames[0].Filename != "net.dart" {
		t.Fatalf("GetEvent(fallback) = %+v", d1)
	}
	d2, err := client.GetEvent(t.Context(), "7", "raw-fallback")
	if err != nil {
		t.Fatal(err)
	}
	if d2.Type != "default" || d2.Summary != "msg summary" {
		t.Fatalf("GetEvent(raw-fallback) = %+v", d2)
	}
	d3, err := client.GetEvent(t.Context(), "7", "meta-fallback")
	if err != nil {
		t.Fatal(err)
	}
	if d3.Summary != "meta summary" {
		t.Fatalf("GetEvent(meta-fallback) = %+v", d3)
	}
	if _, err := client.GetEvent(t.Context(), "7", "fail"); !errors.As(err, &statusErr) || statusErr.StatusCode != 500 {
		t.Fatalf("GetEvent(500) = %T %v", err, err)
	}
}

func TestClientTransportAndHeaderEdgeCases(t *testing.T) {
	t.Run("does not follow redirects", func(t *testing.T) {
		followed := false
		target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			followed = true
			_, _ = w.Write([]byte(`[]`))
		}))
		t.Cleanup(target.Close)
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			http.Redirect(w, r, target.URL, http.StatusFound)
		}))
		t.Cleanup(server.Close)

		client, err := New(server.URL, testToken, time.Second)
		if err != nil {
			t.Fatal(err)
		}
		var statusErr *StatusError
		_, err = client.ListIssues(t.Context(), ListQuery{})
		if !errors.As(err, &statusErr) || statusErr.StatusCode != http.StatusFound {
			t.Fatalf("expected 302 StatusError, got %T %v", err, err)
		}
		if followed {
			t.Fatal("client must not follow redirects")
		}
	})

	t.Run("body read failure omits token", func(t *testing.T) {
		client, err := New("https://glitchtip.example.test", testToken, time.Second)
		if err != nil {
			t.Fatal(err)
		}
		client.http.Transport = roundTripFunc(func(_ *http.Request) (*http.Response, error) {
			return &http.Response{
				StatusCode: http.StatusOK,
				Body:       failingReader{err: errors.New("stream reset " + testToken)},
				Header:     make(http.Header),
			}, nil
		})
		_, err = client.ListIssues(t.Context(), ListQuery{})
		if err == nil || !strings.Contains(err.Error(), "could not be read") || strings.Contains(err.Error(), testToken) {
			t.Fatalf("unexpected read error: %v", err)
		}
	})

	t.Run("invalid request URL and endpoint fallback omit token", func(t *testing.T) {
		client := &Client{base: "http://example.test/\x7f", token: testToken, http: &http.Client{}}
		if got := client.endpoint("issues"); !strings.HasSuffix(got, "/api/0/organizations/"+Organization+"/") {
			t.Fatalf("endpoint fallback = %q", got)
		}
		_, err := client.request(t.Context(), http.MethodGet, "http://example.test/\x7f", nil, &[]Issue{})
		if err == nil || !strings.Contains(err.Error(), "could not be created") || strings.Contains(err.Error(), testToken) {
			t.Fatalf("unexpected request-create error: %v", err)
		}
	})

	t.Run("metaFromHeader skips malformed next URL", func(t *testing.T) {
		h := http.Header{}
		h.Set("Link", `<http://[::1:bad>; rel="next", <https://example.test/issues/?cursor=ok>; rel="next"`)
		got := metaFromHeader(h)
		if got.NextCursor != "ok" {
			t.Fatalf("NextCursor = %q, want ok", got.NextCursor)
		}
	})
}
