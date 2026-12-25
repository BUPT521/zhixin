package syncsvc

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/testutil"
)

type eventStore struct {
	stubStore
	pos atomic.Pointer[State]
}

func (s *eventStore) State(_ context.Context, user string) (State, error) {
	if user != "user-1" {
		return State{}, errors.New("unexpected subscriber")
	}
	return *s.pos.Load(), nil
}

type eventSessions struct {
	stubAuthStore
	revoked atomic.Bool
}

func (s *eventSessions) SessionByAccessHash(ctx context.Context, hash string) (auth.Session, error) {
	if s.revoked.Load() {
		return auth.Session{}, auth.ErrNotFound
	}
	return s.stubAuthStore.SessionByAccessHash(ctx, hash)
}

func TestEventsFirstSnapshotChangeAndRevocation(t *testing.T) {
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	sessions := &eventSessions{}
	authSvc := auth.NewService(sessions, time.Hour, 24*time.Hour)
	store := &eventStore{}
	store.pos.Store(&State{Head: 1, Generation: 2})
	store.pushResult = PushResult{Results: []PushRowResult{{Applied: true}}}
	svc := newStubService(store)
	stop, cancel := context.WithCancel(t.Context())
	h := NewHandler(svc, log, 0).SetEventStream(stop.Done(), authSvc)
	ts := httptest.NewServer(testutil.NewServer(syncAPI{sync: h}, auth.Middleware(authSvc, log)))
	defer ts.Close()
	defer cancel()
	client := ts.Client()
	client.Timeout = 4 * time.Second
	open := func() *bufio.Reader {
		t.Helper()
		req, _ := http.NewRequest(http.MethodGet, ts.URL+"/v2/sync/events", nil)
		req.Header.Set("Authorization", "Bearer token")
		req.Header.Set("X-Schema-Version", "43")
		res, err := client.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = res.Body.Close() })
		if res.StatusCode != 200 || res.Header.Get("Content-Type") != "text/event-stream" ||
			res.Header.Get("X-Accel-Buffering") != "no" || !strings.Contains(res.Header.Get("Cache-Control"), "no-store") {
			t.Fatalf("response %d %v", res.StatusCode, res.Header)
		}
		return bufio.NewReader(res.Body)
	}
	check := func(reader *bufio.Reader, generation, head int) {
		t.Helper()
		want := fmt.Sprintf("event: sync\ndata: {\"generation\":%d,\"head\":%d}\n\n", generation, head)
		buf := make([]byte, len(want))
		if _, err := io.ReadFull(reader, buf); err != nil || string(buf) != want {
			t.Fatalf("event %q, error %v", buf, err)
		}
	}
	a, b := open(), open()
	check(a, 2, 1)
	check(b, 2, 1)
	store.pos.Store(&State{Head: 2, Generation: 2})
	if _, err := svc.Push(t.Context(), "user-1", 2, []api.SyncRowInput{stubRow(time.Now())}, "tablet"); err != nil {
		t.Fatal(err)
	}
	check(a, 2, 2)
	check(b, 2, 2)
	store.pos.Store(&State{Head: 0, Generation: 3})
	if err := svc.Reset(t.Context(), "user-1"); err != nil {
		t.Fatal(err)
	}
	check(a, 3, 0)
	check(b, 3, 0)
	sessions.revoked.Store(true)
	store.pos.Store(&State{Head: 1, Generation: 3})
	svc.events.notify("user-1")
	for _, r := range []*bufio.Reader{a, b} {
		if _, err := r.ReadByte(); !errors.Is(err, io.EOF) {
			t.Fatalf("revoked stream: %v", err)
		}
	}
}

func TestEventHubAccountIsolationCoalescingAndRelease(t *testing.T) {
	s := &stubStore{}
	svc := newStubService(s)
	first, release := svc.events.subscribe("a")
	other, releaseOther := svc.events.subscribe("b")
	for i := 1; i < maxAccountStreams; i++ {
		_, done := svc.events.subscribe("a")
		defer done()
	}
	if ch, _ := svc.events.subscribe("a"); ch != nil {
		t.Fatal("accepted too many connections")
	}
	if _, err := svc.Push(t.Context(), "a", 1, []api.SyncRowInput{stubRow(time.Now())}, "dev"); err != nil {
		t.Fatal(err)
	}
	s.rbErr = ErrBaselineChanged
	if _, err := svc.Rebaseline(t.Context(), "a", State{Generation: 1}, []api.SyncRowInput{}, "dev"); !errors.Is(err, ErrBaselineChanged) {
		t.Fatal(err)
	}
	if len(first) != 0 {
		t.Fatal("ignored or failed commit caused notification")
	}
	s.rbErr = nil
	for range 200 {
		if _, err := svc.Rebaseline(t.Context(), "a", State{Generation: 1}, []api.SyncRowInput{}, "dev"); err != nil {
			t.Fatal(err)
		}
	}
	if len(first) != 1 || len(other) != 0 {
		t.Fatal("notifications not coalesced by account")
	}
	<-first
	if _, err := svc.RebaselineCommit(t.Context(), "a", "session", "dev"); err != nil {
		t.Fatal(err)
	}
	if len(first) != 1 || len(other) != 0 {
		t.Fatal("commit not signaled")
	}
	release()
	releaseOther()
	if _, ok := svc.events.streams["b"]; ok {
		t.Fatal("disconnected user retained")
	}
	if ch, done := svc.events.subscribe("a"); ch == nil {
		t.Fatal("subscription slot leaked")
	} else {
		done()
	}
}

func TestEventsChecksSchemaAndSkipsHead(t *testing.T) {
	client, _, _ := newStubSyncClient(t, &stubStore{})
	resp := client.Do(http.MethodGet, "/v2/sync/events", "token", nil, map[string]string{"X-Schema-Version": "44"})
	if resp.StatusCode != 400 {
		t.Fatal(resp.StatusCode)
	}
	if res := client.Do(http.MethodHead, "/v2/sync/events", "token", nil, nil); res.StatusCode != 204 {
		t.Fatal(res.StatusCode)
	}
}
