package llmproxy

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/testutil"
)

func TestStreamTiming(t *testing.T) {
	p, clock, _ := newFakePacer()
	p.wait(48)
	p.wait(1)
	clockAdvance := time.Second
	*clock = clock.Add(clockAdvance)
	p.wait(48)
	p.sleepContext = func(context.Context, time.Duration) bool { *clock = clock.Add(3 * time.Millisecond); return false }
	if p.waitContext(context.Background(), 1) {
		t.Fatal("canceled wait succeeded")
	}
	s := p.stats
	if s.waits.Count != 2 || s.waits.TotalUS != 203000 || s.waits.MaxUS != 200000 || s.canceled != 1 || s.recoveries != 1 {
		t.Fatalf("waits: %+v", s)
	}
	s.event(*clock)
	for _, us := range []int{1000, 1001, 50000, 200000, 1000000, 1000001} {
		s.event(s.last.Add(time.Duration(us) * time.Microsecond))
	}
	if s.gaps.Bins != [6]int{1, 1, 1, 1, 1, 1} || s.gaps.Count != 6 {
		t.Fatalf("gaps: %+v", s.gaps)
	}
}

func TestStreamStatsFailover(t *testing.T) {
	primary := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		event := sseEvent(`{"type":"response.created","padding":"` + strings.Repeat("private", 4096) + `"}`)
		fmt.Fprint(w, strings.Repeat(event, maxPreludeBytes/len(event)+1))
	})
	env, _, _ := newPreludeTestServer(t, 5*time.Second, primary, streamReply("私密"))
	var logs bytes.Buffer
	env.proxy.log = slog.New(slog.NewJSONHandler(&logs, nil))
	token := signIn(t, env.authSvc, "stream-stats@b.cn")
	resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token, bytes.NewReader(chatBody(true)), roundBudgetHeaders(5000))
	testutil.ReadBody(t, resp)
	for _, secret := range []string{"private", "私密", token, "stream-stats@b.cn", "response.created", "k1", "k2"} {
		if strings.Contains(logs.String(), secret) {
			t.Fatal("sensitive stream data in log")
		}
	}
	rows := readStreamStats(t, logs.Bytes())
	if len(rows) != 2 || rows[0].Provider != "primary" || rows[0].Result != "prelude_limit" || rows[0].Overflows != 1 || rows[0].Tail != nil ||
		rows[1].Provider != "backup" || rows[1].Result != "completed" || rows[1].Gaps.Count != 1 || rows[1].Runes != 2 || rows[1].Tail == nil || rows[1].Overflows != 0 {
		t.Fatalf("unexpected stream stats: %+v", rows)
	}
}

type streamStatRecord struct {
	Msg, Provider, Result string
	Gaps, Waits           durationBuckets
	Overflows             int
	Runes                 int    `json:"text_runes"`
	Tail                  *int64 `json:"tail_us"`
}

func readStreamStats(t *testing.T, logs []byte) []streamStatRecord {
	t.Helper()
	var rows []streamStatRecord
	for line := range bytes.Lines(logs) {
		var r streamStatRecord
		if err := json.Unmarshal(line, &r); err != nil {
			t.Fatal(err)
		}
		if r.Msg == "stream_stats" {
			rows = append(rows, r)
		}
	}
	return rows
}

func TestStreamStatsReasoningCompaction(t *testing.T) {
	var s streamStats
	g := scanPrelude(strings.NewReader(sseEvent(`{"type":"response.reasoning_summary_text.delta","delta":"thinking"}`)+sseEvent(`{"type":"response.output_text.delta","delta":"text"}`)), 32, 1024, &s)
	if !g.ready || s.compactions != 1 || s.overflows != 0 || s.gaps.Count != 1 {
		t.Fatalf("compaction: %+v", s)
	}
	if s.gateResult(prelude{err: errReasoningPreludeTooLarge}) != "scan_limit" || s.overflows != 1 {
		t.Fatal("missing scan limit")
	}
}
