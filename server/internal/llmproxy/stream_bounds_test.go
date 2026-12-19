package llmproxy

import (
	"bufio"
	"bytes"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"testing/iotest"
	"time"

	"github.com/BUPT521/zhixin/server/internal/testutil"
)

func TestStreamEventBoundaries(t *testing.T) {
	const delta = "data: {\"type\":\r\ndata: \"response.output_text.delta\",\"delta\":\"答\"}\r\n"
	block := ":" + strings.Repeat("x", maxStreamEventBytes-len(delta)-3) + "\r\n" + delta + "\r\n"
	rd := bufio.NewReaderSize(strings.NewReader(block+firstDelta), 31)
	got, err := readStreamEvent(rd)
	if err != nil || string(got) != block {
		t.Fatalf("exact boundary: %d bytes, %v", len(got), err)
	}
	for _, input := range []string{delta + "\r\n", delta} {
		gate := readPrelude(iotest.OneByteReader(strings.NewReader(input)), maxPreludeBytes, defaultPreludeScanBytes)
		if !gate.ready || string(gate.buf) != input {
			t.Fatalf("split input: %+v", gate)
		}
	}
	gate := readPrelude(strings.NewReader(block+firstDelta), maxPreludeBytes, defaultPreludeScanBytes)
	if !gate.ready || string(gate.buf) != block+firstDelta {
		t.Fatalf("lost buffered data: %d", len(gate.buf))
	}
}

func TestStreamInvalidEvent(t *testing.T) {
	for _, tc := range []struct {
		name, body string
		want       error
	}{
		{"line", strings.Repeat("a", maxStreamEventBytes+1), errStreamEventTooLarge},
		{"many lines", strings.TrimSuffix(firstDelta, "\n") + strings.Repeat(":123456\n", maxStreamEventBytes/8) + "\n", errStreamEventTooLarge},
		{"bad encoding", "data: \xff\n\n", errStreamEncoding},
		{"truncated rune", "data: \xe4\xb8", errStreamEncoding},
	} {
		t.Run(tc.name, func(t *testing.T) {
			gate := readPrelude(strings.NewReader(tc.body), maxPreludeBytes, defaultPreludeScanBytes)
			if gate.ready || !errors.Is(gate.err, tc.want) {
				t.Fatalf("gate: %v", gate.err)
			}
			rec := httptest.NewRecorder()
			result, end, _, failed := (&Proxy{}).copyStream(rec, strings.NewReader(firstDelta+tc.body))
			rest, ok := strings.CutPrefix(rec.Body.String(), firstDelta)
			if !ok || failed || result.success || end.outcome().scope != routeFailure {
				t.Fatalf("end=%v, bytes=%d", end, rec.Body.Len())
			}
			checkFailure(t, rest, "upstream_disconnected", "")
		})
	}
}

func TestStreamProtocolFallback(t *testing.T) {
	for _, tc := range []struct{ kind, body string }{
		{"text/html", "<html>error</html>"},
		{"application/json", `{"error":{"message":"bad"}}`},
		{"text/plain", firstDelta},
		{"text/event-stream; invalid", firstDelta},
		{"text/event-stream; charset=utf-8", strings.Repeat("x", maxStreamEventBytes+1)},
	} {
		t.Run(tc.kind, func(t *testing.T) {
			primary := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				w.Header().Set("Content-Type", tc.kind)
				fmt.Fprint(w, tc.body)
				if tc.kind == "text/html" || tc.kind == "application/json" {
					w.(http.Flusher).Flush()
					select {
					case <-r.Context().Done():
					case <-time.After(2 * time.Second):
						t.Error("等待错误页结束才换路")
					}
				}
			})
			env, hits, backup := newPreludeTestServer(t, 3*time.Second, primary, streamReply("备用"))
			token := signIn(t, env.authSvc, "stream-bounds@b.cn")
			resp := env.c.Do(http.MethodPost, "/v1/llm/responses", token, bytes.NewReader(chatBody(true)), roundBudgetHeaders(10000))
			body := testutil.ReadBody(t, resp)
			if resp.StatusCode != 200 || hits.Load() != 1 || backup.Load() != 1 || !bytes.Contains(body, []byte("备用")) || bytes.Contains(body, []byte(firstDelta)) {
				t.Fatalf("status=%d hits=%d backup=%d", resp.StatusCode, hits.Load(), backup.Load())
			}
		})
	}
}
