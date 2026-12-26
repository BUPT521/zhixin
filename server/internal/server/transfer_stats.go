package server

import (
	"net/http"
	"slices"
	"strconv"
	"sync"
	"time"

	"github.com/BUPT521/zhixin/server/internal/httpx"
)

type transferGroup struct {
	Count, Bytes, Failed, Millis int64
	Recent                       [512]int64
}
type transferStats struct {
	mu       sync.Mutex
	since    time.Time
	requests map[string]*transferGroup
	events   map[string]*transferGroup
}

func newTransferStats() *transferStats {
	return &transferStats{since: time.Now().UTC(), requests: make(map[string]*transferGroup), events: make(map[string]*transferGroup)}
}

func (s *transferStats) recordEvent(event string, n int64) {
	switch event {
	case "direct_start", "direct_upload", "multipart_upload", "fallback_upload", "dedup", "resume_upload",
		"direct_download", "fallback_download", "ticket_reuse", "range_download":
	default:
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	g := s.events[event]
	if g == nil {
		g = &transferGroup{}
		s.events[event] = g
	}
	g.Count++
	g.Bytes += max(0, n)
}

func (s *transferStats) recordRequest(r *http.Request, w *transferResponse, elapsed time.Duration) {
	// HEAD 可以匹配 GET 路由，Content-Length 描述的是原件，不会发送正文。
	if r.Method == http.MethodHead {
		return
	}
	// 只按固定类别累计。原始 URL、账号和哈希均不进入统计。
	var kind string
	var n int64
	switch {
	case r.Pattern == "GET /v2/sync/pull", r.Pattern == "POST /v2/sync/push",
		r.Pattern == "POST /v2/sync/rebaseline", r.Pattern == "POST /v2/sync/rebaseline/{session_id}/chunk":
		kind = "sync"
	case r.Pattern == "GET /v1/blobs/{sha256}", r.Pattern == "GET /v1/backups/{id}":
		if w.status == 307 {
			return
		}
		kind = "download"
		if w.status == http.StatusPartialContent && !w.rejected && w.down != nil {
			s.recordEvent("range_download", w.down.transferred)
		}
	case r.Pattern == "PATCH /v1/blobs/uploads/{upload_id}" && r.ContentLength == 0:
		kind = "confirm"
	case r.Pattern == "PUT /v1/blobs/{sha256}", r.Pattern == "PATCH /v1/blobs/uploads/{upload_id}", r.Pattern == "POST /v1/backups":
		kind = "upload"
	default:
		return
	}
	failed := w.rejected || w.status >= 400 || r.Context().Err() != nil
	// Headers may already be committed when the source ends early.
	if kind == "download" && w.down != nil && w.status >= 200 && w.status < 300 {
		if length, err := strconv.ParseInt(w.Header().Get("Content-Length"), 10, 64); err == nil && length != w.down.transferred {
			failed = true
		}
	}
	for _, b := range []*transferBudget{w.up, w.down} {
		if b != nil {
			n += b.transferred
			failed = failed || b.err != nil
		}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	g := s.requests[kind]
	if g == nil {
		g = &transferGroup{}
		s.requests[kind] = g
	}
	ms := max(int64(1), elapsed.Milliseconds())
	g.Recent[g.Count%int64(len(g.Recent))] = ms
	g.Count++
	g.Millis += ms
	g.Bytes += n
	if failed {
		g.Failed++
	}
}

func (s *transferStats) serve(w http.ResponseWriter) {
	snapshot := func(groups map[string]*transferGroup, timing bool) map[string]map[string]int64 {
		out := map[string]map[string]int64{}
		for k, g := range groups {
			row := map[string]int64{"count": g.Count, "bytes": g.Bytes}
			if timing {
				v := slices.Clone(g.Recent[:min(g.Count, 512)])
				slices.Sort(v)
				row["failed"] = g.Failed
				row["p50_ms"] = v[(len(v)-1)/2]
				row["p95_ms"] = v[(95*len(v)+99)/100-1]
				row["bytes_per_second"] = g.Bytes * 1000 / max(1, g.Millis)
			}
			out[k] = row
		}
		return out
	}
	s.mu.Lock()
	data := map[string]any{"since": s.since, "requests": snapshot(s.requests, true), "events": snapshot(s.events, false)}
	s.mu.Unlock()
	httpx.WriteJSON(w, http.StatusOK, data)
}
