package blobs

import (
	"context"
	"errors"
	"net/http"
	"strconv"
	"sync"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

const ticketHeader = "X-Zhixin-Download-Ticket"

// 票据只证明这次下载已计费，不能替代账号鉴权或延长有效期。缓存满时淘汰最早的票据。
type downloadTicket struct {
	user, sha string
	size      int64
	expires   time.Time
}

type downloadTickets struct {
	mu    sync.Mutex
	index map[string]downloadTicket
	order [4096]string
	next  int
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
	t.next = (t.next + 1) % len(t.order)
	t.index[id] = downloadTicket{user, sha, size, time.Now().Add(30 * time.Minute)}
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
	for _, sha := range hashes {
		size, err := h.store.Stat(r.Context(), user, sha)
		if errors.Is(err, ErrNotFound) {
			continue
		}
		if err != nil {
			httpx.WriteInternal(w, r, h.log, err)
			return
		}
		url, ref, ok, err := h.presigner.PresignGet(r.Context(), user, sha)
		if err != nil {
			httpx.WriteInternal(w, r, h.log, err)
			return
		}
		if !ok {
			break
		}
		it := api.BlobDownload{Sha256: sha, Size: size, Url: url}
		if ref != "" {
			it.Referer = &ref
		}
		if req.Tickets != nil {
			it.Ticket = (*req.Tickets)[sha]
		}
		result.Items = append(result.Items, it)
	}
	if h.authorizeDownloads(w, r, user, result.Items) {
		httpx.WriteJSON(w, http.StatusOK, result)
	}
}
