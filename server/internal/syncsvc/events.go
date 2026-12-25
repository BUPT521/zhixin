package syncsvc

import (
	"fmt"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

const (
	maxAccountStreams = 8
	maxEventStreams   = 1024
)

// 仅在本进程内分发唤醒信号。慢连接只保留一次待处理的唤醒，发送时重新读取
// 当前游标，因此提交先后次序与通知次序不一致时也不会发送过时的游标。
type eventHub struct {
	mu      sync.Mutex
	streams map[string]map[chan struct{}]struct{}
	total   int
}

func (e *eventHub) subscribe(user string) (<-chan struct{}, func()) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.total >= maxEventStreams || len(e.streams[user]) >= maxAccountStreams {
		return nil, nil
	}
	if e.streams == nil {
		e.streams = make(map[string]map[chan struct{}]struct{})
	}
	if e.streams[user] == nil {
		e.streams[user] = make(map[chan struct{}]struct{})
	}
	ch := make(chan struct{}, 1)
	e.streams[user][ch] = struct{}{}
	e.total++
	return ch, func() {
		e.mu.Lock()
		defer e.mu.Unlock()
		delete(e.streams[user], ch)
		if len(e.streams[user]) == 0 {
			delete(e.streams, user)
		}
		e.total--
	}
}

func (e *eventHub) notify(user string) {
	e.mu.Lock()
	defer e.mu.Unlock()
	for ch := range e.streams[user] {
		select {
		case ch <- struct{}{}:
		default:
		}
	}
}

// SetEventStream 在服务关闭时终止长连接，在发送后续游标前复核访问令牌。
func (h *Handler) SetEventStream(stop <-chan struct{}, sessions *auth.Service) *Handler {
	h.stopEvents, h.eventAuth = stop, sessions
	return h
}

func (h *Handler) Events(w http.ResponseWriter, r *http.Request, schema int) {
	if err := h.svc.CheckSchemaVersion(schema); err != nil {
		h.writeSchemaMismatch(w, r, "events")
		return
	}
	if r.Method == http.MethodHead {
		w.WriteHeader(http.StatusNoContent)
		return
	}
	ctx := r.Context()
	p := auth.MustPrincipal(ctx)
	// 先订阅再读首次快照，避免从打开连接到首次读取之间丢失通知。
	events, release := h.svc.events.subscribe(p.UserID)
	if events == nil {
		httpx.TooMany(w, r, 30)
		return
	}
	defer release()
	current, err := h.svc.State(ctx, p.UserID)
	if err != nil {
		httpx.WriteInternal(w, r, h.log, err)
		return
	}

	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Accel-Buffering", "no")
	controller := http.NewResponseController(w)
	write := func(message string) bool {
		_ = controller.SetWriteDeadline(time.Now().Add(10 * time.Second))
		_, err := fmt.Fprint(w, message)
		ok := err == nil && controller.Flush() == nil
		_ = controller.SetWriteDeadline(time.Time{})
		return ok
	}
	send := func() bool {
		return write(fmt.Sprintf("event: sync\ndata: {\"generation\":%d,\"head\":%d}\n\n", current.Generation, current.Head))
	}
	if !send() {
		return
	}
	heartbeat := time.NewTicker(15 * time.Second)
	defer heartbeat.Stop()
	// 长时间没有改动也定期重新建立经过鉴权的连接。
	lifetime := time.NewTimer(5 * time.Minute)
	defer lifetime.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-h.stopEvents:
			return
		case <-lifetime.C:
			return
		case <-heartbeat.C:
			if !write(": keep-alive\n\n") {
				return
			}
		case <-events:
			token := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
			if h.eventAuth == nil {
				return
			}
			caller, err := h.eventAuth.Authenticate(ctx, token)
			if err != nil || caller.UserID != p.UserID || caller.SessionID != p.SessionID {
				return
			}
			next, err := h.svc.State(ctx, p.UserID)
			if err != nil {
				return
			}
			if next.Generation != current.Generation || next.Head != current.Head {
				current = next
				if !send() {
					return
				}
			}
		}
	}
}
