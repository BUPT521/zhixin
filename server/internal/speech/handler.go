package speech

import (
	"context"
	"encoding/json"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/coder/websocket"
	"github.com/coder/websocket/wsjson"
	"golang.org/x/time/rate"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

const (
	frameBytes  = 5120 // 160 ms at 16 kHz, mono PCM16
	maxFrames   = 375
	maxSessions = 8
)

type Handler struct {
	shutdown                context.Context
	key, resource, endpoint string
	requireContact          bool
	starts                  *httpx.Limiter
	mu                      sync.Mutex
	active                  map[string]bool
}

func New(shutdown context.Context, key, resource string, requireContact bool, maxKeys int) *Handler {
	return &Handler{shutdown: shutdown, key: key, resource: resource, endpoint: endpoint, requireContact: requireContact,
		starts: httpx.New(rate.Every(time.Minute), 10, time.Hour, maxKeys),
		active: make(map[string]bool)}
}

func (h *Handler) acquire(user string) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	if len(h.active) >= maxSessions || h.active[user] {
		return false
	}
	h.active[user] = true
	return true
}

func (h *Handler) release(user string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	delete(h.active, user)
}

func (h *Handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	p := auth.MustPrincipal(r.Context())
	if h.key == "" {
		httpx.WriteProblem(w, r, 503, httpx.CodeUnavailable, "speech is not configured")
		return
	}
	if h.requireContact && !p.ContactVerified {
		httpx.WriteProblem(w, r, 403, httpx.CodeContactUnverified, "verify your contact first")
		return
	}
	if r.Method == http.MethodHead {
		w.WriteHeader(http.StatusNoContent)
		return
	}
	if r.Method != http.MethodGet || !strings.EqualFold(r.Header.Get("Upgrade"), "websocket") {
		httpx.WriteProblem(w, r, 400, httpx.CodeInvalidRequest, "WebSocket upgrade required")
		return
	}
	if delay := h.starts.Take(p.UserID); delay > 0 || !h.acquire(p.UserID) {
		w.Header().Set("Retry-After", strconv.FormatInt(max(1, delay), 10))
		httpx.WriteProblem(w, r, 429, httpx.CodeRateLimited, "speech session limit reached")
		return
	}
	defer h.release(p.UserID)
	client, err := websocket.Accept(w, r, nil)
	if err != nil {
		return
	}
	defer client.CloseNow()
	client.SetReadLimit(frameBytes)
	// Upgraded connections outlive HTTP shutdown unless explicitly cancelled.
	ctx, cancel := context.WithTimeout(h.shutdown, 85*time.Second)
	defer cancel()
	// The user can cancel while the upstream handshake is still in progress.
	input := readMessages(ctx, client, cancel)
	upstream, err := h.connect(ctx)
	if err != nil {
		send(ctx, client, event{Type: "error", Code: "upstream_failed"})
		return
	}
	defer upstream.CloseNow()
	if send(ctx, client, event{Type: "ready"}) != nil {
		return
	}
	if code := relay(ctx, client, upstream, input); code != "" {
		send(ctx, client, event{Type: "error", Code: code})
	}
}

type event struct {
	Type string `json:"type"`
	Text string `json:"text,omitempty"`
	Code string `json:"code,omitempty"`
}

func send(ctx context.Context, conn *websocket.Conn, e event) error {
	ctx, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()
	return wsjson.Write(ctx, conn, e)
}

type message struct {
	kind websocket.MessageType
	data []byte
}

// Each direction has one reader. A slow peer applies backpressure rather than
// queuing an entire recording. Only the relay writes or changes session state.
func readMessages(ctx context.Context, conn *websocket.Conn, onClose context.CancelFunc) <-chan message {
	out := make(chan message)
	go func() {
		defer close(out)
		if onClose != nil {
			defer onClose()
		}
		for {
			kind, data, err := conn.Read(ctx)
			if err != nil {
				return
			}
			select {
			case out <- message{kind, data}:
			case <-ctx.Done():
				return
			}
		}
	}()
	return out
}

func relay(ctx context.Context, client, upstream *websocket.Conn, input <-chan message) string {
	results := readMessages(ctx, upstream, nil)
	idle := time.NewTimer(10 * time.Second)
	defer idle.Stop()
	frames := 0
	finished := false
	pace := rate.NewLimiter(rate.Every(160*time.Millisecond), 12)
	for {
		select {
		case <-ctx.Done():
			return ""
		case <-idle.C:
			return "timeout"
		case m, ok := <-input:
			if !ok {
				return ""
			}
			if finished {
				return "invalid_audio"
			}
			kind := byte(0x20)
			if m.kind == websocket.MessageText {
				var cmd struct {
					Type string `json:"type"`
				}
				if json.Unmarshal(m.data, &cmd) != nil || cmd.Type != "finish" || frames == 0 {
					return "invalid_audio"
				}
				kind, m.data, finished = 0x22, nil, true
			} else {
				if len(m.data) != frameBytes || frames >= maxFrames || !pace.Allow() {
					return "invalid_audio"
				}
				frames++
			}
			idle.Reset(10 * time.Second)
			writeCtx, done := context.WithTimeout(ctx, 4*time.Second)
			err := upstream.Write(writeCtx, websocket.MessageBinary, packet(kind, 0, m.data))
			done()
			if err != nil {
				return "upstream_failed"
			}
		case m, ok := <-results:
			if !ok || m.kind != websocket.MessageBinary {
				return "upstream_failed"
			}
			text, final, err := decode(m.data)
			if err != nil || (final && !finished) {
				return "upstream_failed"
			}
			if final {
				if strings.TrimSpace(text) == "" {
					return "no_speech"
				}
				send(ctx, client, event{Type: "final", Text: text})
				return ""
			}
			if text != "" && send(ctx, client, event{Type: "partial", Text: text}) != nil {
				return ""
			}
		}
	}
}
