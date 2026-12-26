package httpx

import (
	"context"
	"crypto/rand"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"regexp"
	"runtime/debug"
	"time"
)

type ctxKey int

const requestIDKey ctxKey = iota

// RequestIDFrom returns the request id stored by RequestID, or "".
func RequestIDFrom(ctx context.Context) string {
	id, _ := ctx.Value(requestIDKey).(string)
	return id
}

var validRequestID = regexp.MustCompile(`^[A-Za-z0-9_-]{8,64}$`)

// RequestID accepts a well-formed X-Request-Id from the client or makes one,
// stores it in the context and echoes it back.
func RequestID(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		id := r.Header.Get("X-Request-Id")
		if !validRequestID.MatchString(id) {
			// crypto/rand.Text 生成 26 个 base32 字符，满足上面的形状校验。
			id = rand.Text()
		}
		w.Header().Set("X-Request-Id", id)
		next.ServeHTTP(w, r.WithContext(context.WithValue(r.Context(), requestIDKey, id)))
	})
}

// statusRecorder remembers the status code and the matched route, and keeps
// http.Flusher working, which the streaming model proxy depends on.
type statusRecorder struct {
	http.ResponseWriter
	status    int
	bytes     int64
	pattern   string
	writeIdle bool
}

// SetPattern records the route matched by net/http. RecordPattern runs inside
// the generated wrapper, where r.Pattern is already set on the request.
func (s *statusRecorder) SetPattern(pattern string) {
	s.pattern = pattern
	switch pattern {
	case "GET /v1/backups/{id}", "GET /v1/blobs/{sha256}", "GET /v2/sync/pull", "POST /v2/sync/push":
		s.writeIdle = true
	}
}

// RecordPattern passes the matched route to the access log. The generated
// wrapper runs after net/http has matched a route, so r.Pattern is already set;
// the recorder is behind SecurityHeaders' cacheGuard, which forwards SetPattern
// to the statusRecorder (S19).
func RecordPattern(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if rec, ok := w.(interface{ SetPattern(string) }); ok {
			rec.SetPattern(r.Pattern)
		}
		next.ServeHTTP(w, r)
	})
}

func (s *statusRecorder) WriteHeader(code int) {
	if s.status == 0 {
		s.status = code
	}
	s.ResponseWriter.WriteHeader(code)
}

func (s *statusRecorder) Write(b []byte) (int, error) {
	if s.status == 0 {
		s.status = http.StatusOK
	}
	if s.writeIdle {
		// Renew only as bytes reach the transport. Do not limit the total transfer time.
		// net/http flushes buffered bytes after the handler returns and then clears the deadline.
		rc := http.NewResponseController(s.ResponseWriter)
		n := 0
		for len(b) > 0 {
			_ = rc.SetWriteDeadline(time.Now().Add(60 * time.Second))
			k, err := s.ResponseWriter.Write(b[:min(len(b), 64<<10)])
			n += k
			s.bytes += int64(k)
			if err != nil {
				return n, err
			}
			if k == 0 {
				return n, io.ErrShortWrite
			}
			b = b[k:]
		}
		return n, nil
	}
	n, err := s.ResponseWriter.Write(b)
	s.bytes += int64(n)
	return n, err
}

func (s *statusRecorder) Flush() { _ = s.FlushError() }

// ResponseController 优先调用 FlushError，逐层返回缓冲区写入网络时的错误。
func (s *statusRecorder) FlushError() error {
	if s.status == 0 {
		s.status = http.StatusOK
	}
	return http.NewResponseController(s.ResponseWriter).Flush()
}

func (s *statusRecorder) HeaderWritten() bool { return s.status != 0 }

func (s *statusRecorder) Unwrap() http.ResponseWriter { return s.ResponseWriter }

// RequestObserver receives per-request telemetry from AccessLogWithObserver.
type RequestObserver interface {
	InFlightInc()
	InFlightDec()
	ObserveHTTP(method, route string, status int, bytes int64, duration time.Duration)
}

// AccessLog logs one line per request. It records the route pattern rather
// than the raw path and never logs bodies, query strings or headers, so
// learning content and tokens stay out of the logs (ADR-0008).
func AccessLog(log *slog.Logger) func(http.Handler) http.Handler {
	return AccessLogWithObserver(log, nil)
}

// AccessLogWithObserver is like AccessLog and optionally forwards the matched
// route pattern, status code, byte count and duration to obs.
func AccessLogWithObserver(log *slog.Logger, obs RequestObserver) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if obs != nil {
				obs.InFlightInc()
				defer obs.InFlightDec()
			}
			start := time.Now()
			rec := &statusRecorder{ResponseWriter: w}
			next.ServeHTTP(rec, r)
			pattern := rec.pattern
			if pattern == "" {
				pattern = r.Pattern
			}
			if pattern == "" {
				pattern = "unmatched"
			}
			dur := time.Since(start)
			if obs != nil {
				obs.ObserveHTTP(r.Method, pattern, rec.status, rec.bytes, dur)
			}
			log.LogAttrs(r.Context(), slog.LevelInfo, "request",
				slog.String("request_id", RequestIDFrom(r.Context())),
				slog.String("route", pattern),
				slog.Int("status", rec.status),
				slog.Int64("bytes", rec.bytes),
				slog.Duration("duration", dur),
			)
		})
	}
}

// Recover turns a panic into a 500 problem and logs the panic value type and a
// bounded stack trace without the panic message, so secrets stay out of logs.
func Recover(log *slog.Logger) func(http.Handler) http.Handler {
	const maxStackBytes = 4096
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			defer func() {
				if v := recover(); v != nil {
					if v == http.ErrAbortHandler {
						panic(v)
					}
					stack := debug.Stack()
					if len(stack) > maxStackBytes {
						stack = stack[:maxStackBytes]
					}
					log.Error("panic",
						slog.String("request_id", RequestIDFrom(r.Context())),
						slog.String("route", r.Pattern),
						slog.String("type", fmt.Sprintf("%T", v)),
						slog.String("stack", string(stack)),
					)
					if rec, ok := w.(interface{ HeaderWritten() bool }); ok && rec.HeaderWritten() {
						return
					}
					if pending, ok := w.(interface{ discardPending() }); ok {
						pending.discardPending()
					}
					WriteProblem(w, r, http.StatusInternalServerError, CodeInternal, "")
				}
			}()
			next.ServeHTTP(w, r)
		})
	}
}

// Chain applies middleware so that the first one listed runs outermost.
func Chain(h http.Handler, mw ...func(http.Handler) http.Handler) http.Handler {
	for i := len(mw) - 1; i >= 0; i-- {
		h = mw[i](h)
	}
	return h
}
