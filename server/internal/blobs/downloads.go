package blobs

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"sort"
	"strconv"
	"sync"
	"time"

	"golang.org/x/sync/errgroup"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

const ticketHeader = "X-Zhixin-Download-Ticket"

// 票据只证明这次下载已计费，不能替代账号鉴权或延长有效期。缓存满时淘汰最早的票据。
type downloadTicket struct {
	user, sha       string
	size, remaining int64
	slot            int
	expires         time.Time
}

type downloadTickets struct {
	mu    sync.Mutex
	index map[string]downloadTicket
	order [4096]string
	next  int
	dir   string
}

func (t *downloadTickets) valid(ticket, user, sha string, size int64) bool {
	if ticket == "" {
		return false
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	key, ok := t.index[ticket]
	return ok && key.user == user && key.sha == sha && key.size == size && time.Now().Before(key.expires)
}

func (t *downloadTickets) issue(user, sha string, size int64) string {
	id := newUploadID()
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.index == nil {
		t.index = make(map[string]downloadTicket)
	}
	delete(t.index, t.order[t.next])
	t.order[t.next] = id
	entry := downloadTicket{user: user, sha: sha, size: size, remaining: size, slot: t.next, expires: time.Now().Add(30 * time.Minute)}
	t.next = (t.next + 1) % len(t.order)
	t.index[id] = entry
	if t.save(id, entry) != nil {
		slog.Warn("download ticket persistence unavailable")
	}
	return id
}

type transferDenied struct{ retryAfter int64 }

func (*transferDenied) Error() string { return "daily transfer limit reached" }

var errAccounting = errors.New("transfer accounting unavailable")

func reserveDirect(ctx context.Context, reserve DownloadBudget, user string, size int64) error {
	if size == 0 {
		return nil
	}
	retry, ok, err := reserve(ctx, user, size)
	if err != nil {
		return errAccounting
	}
	if !ok {
		return &transferDenied{retry}
	}
	return nil
}

func writeTransferError(w http.ResponseWriter, r *http.Request, direction string, err error) bool {
	var denied *transferDenied
	switch {
	case errors.Is(err, errAccounting):
		httpx.WriteProblem(w, r, http.StatusServiceUnavailable, httpx.CodeUnavailable, errAccounting.Error())
	case errors.As(err, &denied):
		w.Header().Set("Retry-After", strconv.FormatInt(denied.retryAfter, 10))
		httpx.WriteProblemExtra(w, r, http.StatusTooManyRequests, httpx.CodeRateLimited,
			denied.Error(), map[string]any{"reason": "transfer_daily_limit", "resource": direction})
	default:
		return false
	}
	return true
}

// 签名和大小核对全部完成后才预留，额度不足时整批都不计费，也不返回任何地址。
func (h *Handler) authorizeDownloads(w http.ResponseWriter, r *http.Request, user string, items []api.BlobDownload) bool {
	var bytes int64
	for i := range items {
		it := &items[i]
		if !h.tickets.valid(it.Ticket, user, it.Sha256, it.Size) {
			it.Ticket = ""
			bytes += it.Size
		}
	}
	if err := reserveDirect(r.Context(), h.reserveDownload, user, bytes); err != nil {
		writeTransferError(w, r, "download", err)
		return false
	}
	for i := range items {
		it := &items[i]
		if it.Ticket == "" {
			it.Ticket = h.tickets.issue(user, it.Sha256, it.Size)
			if h.observer != nil {
				h.observer("direct_download", it.Size)
			}
		} else if h.observer != nil {
			h.observer("ticket_reuse", it.Size)
		}
	}
	w.Header().Set("Cache-Control", "private, no-store")
	return true
}

func (h *Handler) Downloads(w http.ResponseWriter, r *http.Request) {
	user := auth.MustPrincipal(r.Context()).UserID
	var req api.BlobDownloadsRequest
	if !httpx.DecodeJSON(w, r, 4096, &req) {
		return
	}
	hashes, err := validateExistsHashes(req.Hashes)
	if err != nil || len(req.Hashes) > 4 {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "expected one to four attachment hashes")
		return
	}
	result := api.BlobDownloadsResult{Items: []api.BlobDownload{}}
	if h.presigner == nil || h.reserveDownload == nil {
		httpx.WriteJSON(w, http.StatusOK, result)
		return
	}
	items := make([]api.BlobDownload, len(hashes))
	group, ctx := errgroup.WithContext(r.Context())
	// 入参最多四个，结果仍按客户端顺序返回。签名全部准备好后才开始计费。
	for i, sha := range hashes {
		group.Go(func() error {
			size, err := h.store.Stat(ctx, user, sha)
			if errors.Is(err, ErrNotFound) {
				return nil
			}
			if err != nil {
				return err
			}
			url, ref, ok, err := h.presigner.PresignGet(ctx, user, sha)
			if err != nil || !ok {
				return err
			}
			it := api.BlobDownload{Sha256: sha, Size: size, Url: url}
			if ref != "" {
				it.Referer = &ref
			}
			if req.Tickets != nil {
				it.Ticket = (*req.Tickets)[sha]
			}
			items[i] = it
			return nil
		})
	}
	if err := group.Wait(); err != nil {
		httpx.WriteInternal(w, r, h.log, err)
		return
	}
	for _, it := range items {
		if it.Sha256 != "" {
			result.Items = append(result.Items, it)
		}
	}
	if req.Partial != nil && *req.Partial {
		if err := h.authorizePartial(r.Context(), user, &result); err != nil {
			writeTransferError(w, r, "download", err)
			return
		}
		w.Header().Set("Cache-Control", "private, no-store")
	} else if !h.authorizeDownloads(w, r, user, result.Items) {
		return
	}
	httpx.WriteJSON(w, http.StatusOK, result)
}

// 保持旧客户端整批原子预扣。新客户端在总额度不足时优先满足小文件，
// 不让同批大原件阻塞图片。账本临时出错时只交付已授权项目，缺项由单件接口重试。
func (h *Handler) authorizePartial(ctx context.Context, user string, result *api.BlobDownloadsResult) error {
	var total int64
	for i := range result.Items {
		it := &result.Items[i]
		if !h.tickets.valid(it.Ticket, user, it.Sha256, it.Size) {
			it.Ticket = ""
			total += it.Size
		}
	}
	err := reserveDirect(ctx, h.reserveDownload, user, total)
	var denied *transferDenied
	if err != nil && !errors.As(err, &denied) {
		return err
	}
	if denied != nil {
		sort.SliceStable(result.Items, func(i, j int) bool { return result.Items[i].Size < result.Items[j].Size })
	}
	granted := result.Items[:0]
	var rejected []string
	for _, it := range result.Items {
		if it.Ticket != "" {
			if h.observer != nil {
				h.observer("ticket_reuse", it.Size)
			}
		} else {
			if denied != nil {
				if err := reserveDirect(ctx, h.reserveDownload, user, it.Size); err != nil {
					var exhausted *transferDenied
					if errors.As(err, &exhausted) {
						rejected = append(rejected, it.Sha256)
					} else if len(granted) == 0 {
						return err
					}
					continue
				}
			}
			it.Ticket = h.tickets.issue(user, it.Sha256, it.Size)
			if h.observer != nil {
				h.observer("direct_download", it.Size)
			}
		}
		granted = append(granted, it)
	}
	result.Items = granted
	if len(rejected) > 0 {
		result.Denied = &rejected
	}
	return nil
}
