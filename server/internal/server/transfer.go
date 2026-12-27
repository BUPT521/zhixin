package server

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"strconv"
	"sync"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/blobs"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/routepolicy"
)

type transferStore interface {
	ReserveTransfer(ctx context.Context, userID, direction string, day time.Time, bytes, limit, globalLimit int64) (bool, error)
	ReleaseTransfer(ctx context.Context, userID, direction string, day time.Time, bytes int64) error
}

type transferConfig struct {
	stats                                    *transferStats
	upload, download                         dailyTransferLimit
	PerAccount, PerIP, Global, RateLimitKeys int
}

// 直签和中转按相同的 UTC 自然日预留同方向的账号与全站额度。
// 直签按签发量计，只有中转需要在请求结束后退回未传输的部分。
type dailyTransferLimit struct {
	direction       string
	account, global int64
}

func transferDay() time.Time {
	return time.Now().UTC().Truncate(24 * time.Hour)
}

func transferRetryAfter(day time.Time) int64 {
	return max(1, day.Add(24*time.Hour).Unix()-time.Now().Unix())
}

func (l dailyTransferLimit) reserve(ctx context.Context, store transferStore, user string, day time.Time, n int64) (bool, error) {
	if n <= 0 || n > min(l.account, l.global) {
		return false, nil
	}
	return store.ReserveTransfer(ctx, user, l.direction, day, n, l.account, l.global)
}

func (l dailyTransferLimit) direct(store transferStore) blobs.DownloadBudget {
	return func(ctx context.Context, user string, size int64) (int64, bool, error) {
		day := transferDay()
		ok, err := l.reserve(ctx, store, user, day, size)
		if err != nil {
			return 0, false, err
		}
		if !ok {
			return transferRetryAfter(day), false, nil
		}
		return 0, true, nil
	}
}

// A separate pool per direction keeps uploads from occupying download slots.
// Only in-flight requests retain an entry, bounded by the instance limit.
type transferSlots struct {
	mu     sync.Mutex
	active map[string]int
}

func (s *transferSlots) acquire(cfg transferConfig, user, ip string) func() {
	s.mu.Lock()
	defer s.mu.Unlock()
	keys := [...]string{"all", "user:" + user, "ip:" + ip}
	if s.active[keys[0]] >= cfg.Global || s.active[keys[1]] >= cfg.PerAccount || s.active[keys[2]] >= cfg.PerIP {
		return nil
	}
	for _, key := range keys {
		s.active[key]++
	}
	return func() {
		s.mu.Lock()
		defer s.mu.Unlock()
		for _, key := range keys {
			s.active[key]--
			if s.active[key] == 0 {
				delete(s.active, key)
			}
		}
	}
}

func transferLimits(store transferStore, cfg transferConfig, clientHost func(*http.Request) string) api.MiddlewareFunc {
	accounts := newLimiter(32, 128, cfg.RateLimitKeys)
	addresses := newLimiter(128, 512, cfg.RateLimitKeys)
	uploads := transferSlots{active: make(map[string]int)}
	downloads := transferSlots{active: make(map[string]int)}
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			// A committed mutation must always be able to return its confirmation.
			upload := routepolicy.IsUpload(r.Pattern) || r.Pattern == "PUT /v1/sync/devices"
			download := false
			switch r.Pattern {
			case "POST /v1/blobs/exists":
				upload, download = true, true
			case "POST /v1/blobs/downloads", "GET /v1/backups", "GET /v1/backups/{id}", "GET /v1/blobs/{sha256}",
				"HEAD /v1/blobs/{sha256}", "GET /v1/blobs/uploads/{upload_id}",
				"GET /v1/sync/devices", "GET /v2/sync/state", "GET /v2/sync/pull":
				download = true
			}
			if !upload && !download {
				next.ServeHTTP(w, r)
				return
			}
			user, ip := auth.MustPrincipal(r.Context()).UserID, clientHost(r)
			if delay := addresses.Take(ip); delay > 0 {
				httpx.TooMany(w, r, delay)
				return
			}
			if delay := accounts.Take(user); delay > 0 {
				httpx.TooMany(w, r, delay)
				return
			}
			day := transferDay()
			out := &transferResponse{ResponseWriter: w, req: r}
			if cfg.stats != nil {
				started := time.Now()
				defer func() { cfg.stats.recordRequest(r, out, time.Since(started)) }()
			}
			if upload {
				release := uploads.acquire(cfg, user, ip)
				if release == nil {
					out.rejected = true
					httpx.TooMany(w, r, 1)
					return
				}
				defer release()
				out.up = &transferBudget{store: store, user: user, day: day, limit: cfg.upload}
				defer out.up.finish()
				size := r.ContentLength
				if size == 0 && r.Body != http.NoBody {
					size = -1
				}
				r.Body = &transferBody{ReadCloser: r.Body, budget: out.up, ctx: r.Context(), size: size}
			}
			if download {
				release := downloads.acquire(cfg, user, ip)
				if release == nil {
					out.rejected = true
					httpx.TooMany(w, r, 1)
					return
				}
				defer release()
				if r.Pattern == "POST /v1/blobs/downloads" {
					// 批量签发时处理器按对象总大小一次性预留额度，确认响应不能再被拦截。
					next.ServeHTTP(w, r)
					return
				}
				out.down = &transferBudget{store: store, user: user, day: day, limit: cfg.download}
				defer out.down.finish()
			}
			next.ServeHTTP(out, r)
			out.commit()
		})
	}
}

var errTransferLimit = errors.New("daily transfer limit reached")

type transferBudget struct {
	store                        transferStore
	user                         string
	day                          time.Time
	limit                        dailyTransferLimit
	unused, prepaid, transferred int64
	err                          error
}

func (b *transferBudget) reserve(ctx context.Context, n int64) error {
	if n <= 0 {
		return nil
	}
	ok, err := b.limit.reserve(ctx, b.store, b.user, b.day, n)
	if err != nil {
		return err
	}
	if !ok {
		return errTransferLimit
	}
	b.unused += n
	return nil
}

// A disconnect cancels the request context. Settle the unused part even then.
// A failed refund keeps the conservative reservation until the UTC day ends.
func (b *transferBudget) finish() {
	if b.unused <= 0 || b.prepaid > 0 {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	if err := b.store.ReleaseTransfer(ctx, b.user, b.limit.direction, b.day, b.unused); err != nil {
		slog.Error("transfer refund failed", "direction", b.limit.direction, "bytes", b.unused)
	}
}

type transferBody struct {
	io.ReadCloser
	ctx     context.Context
	budget  *transferBudget
	size    int64
	started bool
}

// UsePrepaid 仅由通过会话或票据校验的处理器调用。中转断开时不能退还原先预留的直连额度。
func (body *transferBody) UsePrepaid(n int64) {
	if n > 0 && n == body.size && !body.started && body.budget.unused == 0 {
		body.budget.unused = n
		body.budget.prepaid = n
		body.size = 0
	}
}

func (w *transferResponse) UsePrepaid(n int64) {
	if n > 0 && w.down != nil && !w.committed && w.down.prepaid == 0 {
		w.down.unused = n
		w.down.prepaid = n
	}
}

func (body *transferBody) Read(p []byte) (int, error) {
	b := body.budget
	if b.err != nil || len(p) == 0 {
		return 0, b.err
	}
	// Reserve lazily so an invalid request rejected before its first read
	// does not touch the ledger. Unknown-length uploads use bounded windows.
	if b.unused == 0 {
		if body.size == 0 {
			return 0, io.EOF
		}
		window := body.size
		var n int
		var err error
		if window < 0 {
			window = min(1<<20, b.limit.account, b.limit.global)
			// A chunked upload may report EOF only on the read after an
			// exact window. Probe before renewing, but do not deliver the
			// byte until its reservation succeeds.
			if body.started {
				n, err = body.ReadCloser.Read(p[:1])
				if n == 0 {
					return 0, err
				}
			}
			body.started = true
		}
		b.err = b.reserve(body.ctx, window)
		if body.size < 0 && b.err == errTransferLimit {
			// At the boundary, distinguish EOF from a last short block that
			// can still fit. Never pass unreserved bytes to the handler.
			// Coalesce small transport reads without masking a truncated body.
			p = p[:min(len(p), 32<<10)]
			for n < len(p) && err == nil {
				var count int
				count, err = body.ReadCloser.Read(p[n:])
				n += count
				if count == 0 {
					break
				}
			}
			b.err = b.reserve(body.ctx, int64(n))
		}
		if b.err != nil {
			return 0, b.err
		}
		if n > 0 || err != nil {
			b.unused -= int64(n)
			b.transferred += int64(n)
			return n, err
		}
		if body.size > 0 {
			body.size = 0
		}
	}
	n, err := body.ReadCloser.Read(p[:min(int64(len(p)), b.unused)])
	b.unused -= int64(n)
	b.transferred += int64(n)
	return n, err
}

// Delay success headers until the first Write. Files declare Content-Length
// (including byte ranges), while each sync page is one JSON encoder write.
type transferResponse struct {
	http.ResponseWriter
	req                 *http.Request
	up, down            *transferBudget
	status              int
	committed, rejected bool
}

func (w *transferResponse) WriteHeader(code int) {
	if w.status == 0 {
		w.status = code
	}
}

func (w *transferResponse) commit() {
	if w.committed {
		return
	}
	w.committed = true
	for _, b := range []*transferBudget{w.up, w.down} {
		if b == nil || b.err == nil {
			continue
		}
		w.rejected = true
		for _, key := range []string{"Content-Length", "Content-Range", "Accept-Ranges", "ETag", "X-Content-SHA256", "X-Schema-Version"} {
			w.Header().Del(key)
		}
		if b.err != errTransferLimit {
			httpx.WriteProblem(w.ResponseWriter, w.req, http.StatusServiceUnavailable, httpx.CodeUnavailable, "transfer accounting unavailable")
			return
		}
		retry := transferRetryAfter(b.day)
		w.Header().Set("Retry-After", strconv.FormatInt(retry, 10))
		httpx.WriteProblemExtra(w.ResponseWriter, w.req, http.StatusTooManyRequests, httpx.CodeRateLimited,
			"daily transfer limit reached", map[string]any{"reason": "transfer_daily_limit", "resource": b.limit.direction})
		return
	}
	w.WriteHeader(http.StatusOK)
	w.ResponseWriter.WriteHeader(w.status)
}

func (w *transferResponse) prepare(need int64) error {
	w.WriteHeader(http.StatusOK)
	if w.req.Method == http.MethodHead || w.rejected {
		w.commit()
		return io.ErrClosedPipe
	}
	b := w.down
	if b != nil && w.status >= 200 && w.status < 300 {
		if !w.committed {
			length, _ := strconv.ParseInt(w.Header().Get("Content-Length"), 10, 64)
			need = max(need, length)
		}
		b.err = b.reserve(w.req.Context(), need-b.unused)
	}
	w.commit()
	if w.rejected || (b != nil && b.err != nil) {
		return io.ErrClosedPipe
	}
	return nil
}

// For lazy object readers, reserve before io.Copy starts fetching object data.
// The writer-only view avoids recursion and keeps partial writes metered.
func (w *transferResponse) ReadFrom(src io.Reader) (int64, error) {
	if w.Header().Get("Content-Length") != "" {
		if err := w.prepare(0); err != nil {
			return 0, err
		}
	}
	return io.Copy(struct{ io.Writer }{w}, src)
}

func (w *transferResponse) Write(p []byte) (int, error) {
	if err := w.prepare(int64(len(p))); err != nil {
		return 0, err
	}
	n, err := w.ResponseWriter.Write(p)
	if w.down != nil && w.status >= 200 && w.status < 300 {
		w.down.unused -= int64(n)
		w.down.transferred += int64(n)
	}
	return n, err
}
