package blobs

import (
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/BUPT521/zhixin/server/internal/httpx"
)

type ticketRecord struct {
	ID, User, Hash  string
	Size, Remaining int64
	Expires         time.Time
}

func (t *downloadTickets) save(id string, entry downloadTicket) error {
	if t.dir == "" {
		return nil
	}
	path := filepath.Join(t.dir, fmt.Sprintf("ticket-%04d.json", entry.slot))
	return writeCheckpoint(path, ticketRecord{id, entry.user, entry.sha, entry.size, entry.remaining, entry.expires})
}

// RestoreTickets 仅在启动时调用。每个槽位对应一个固定的文件，重签不延长原票据期限。
func (h *Handler) RestoreTickets(dir string) error {
	if dir == "" {
		return nil
	}
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return err
	}
	t := &h.tickets
	t.dir = dir
	t.index = make(map[string]downloadTicket)
	var latest time.Time
	for _, f := range entries {
		var slot int
		if !f.Type().IsRegular() || !strings.HasPrefix(f.Name(), "ticket-") {
			continue
		}
		if _, err := fmt.Sscanf(f.Name(), "ticket-%04d.json", &slot); err != nil || slot < 0 || slot >= len(t.order) || f.Name() != fmt.Sprintf("ticket-%04d.json", slot) {
			continue
		}
		path := filepath.Join(dir, f.Name())
		raw, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		var c ticketRecord
		if json.Unmarshal(raw, &c) != nil || !validUploadID(c.ID) || c.User == "" || !httpx.ValidSHA256(c.Hash) || c.Size <= 0 || c.Remaining < 0 || c.Remaining > c.Size || !time.Now().Before(c.Expires) {
			if err := os.Remove(path); err != nil {
				return err
			}
			continue
		}
		t.index[c.ID] = downloadTicket{user: c.User, sha: c.Hash, size: c.Size, remaining: c.Remaining, expires: c.Expires, slot: slot}
		t.order[slot] = c.ID
		if c.Expires.After(latest) {
			latest = c.Expires
			t.next = (slot + 1) % len(t.order)
		}
	}
	return nil
}

// 持锁核对并登记票据，释放锁后再响应客户端，避免慢连接阻塞其他账号的下载。
func (t *downloadTickets) claim(id, user, sha string, total, n int64) (bool, error) {
	t.mu.Lock()
	defer t.mu.Unlock()
	item, ok := t.index[id]
	if !ok || item.user != user || item.sha != sha || item.size != total || item.remaining < n || n <= 0 || !time.Now().Before(item.expires) {
		return false, nil
	}
	item.remaining -= n
	if err := t.save(id, item); err != nil {
		return false, err
	}
	t.index[id] = item
	return true, nil
}

// 直连失败后仅允许使用同一票据中转一份原件。先登记已领取的额度，连接中断后
// 只释放还未写出的字节。响应头发出前就拒绝失效或重复的票据，避免静默二次扣量。
func (h *Handler) proxyCredit(w http.ResponseWriter, r *http.Request, user, sha string, total, n int64) (func(int64), bool) {
	id := r.Header.Get(ticketHeader)
	if id == "" {
		return func(int64) {}, true
	}
	t := &h.tickets
	ok, err := t.claim(id, user, sha, total, n)
	if err != nil {
		httpx.WriteProblem(w, r, 503, httpx.CodeUnavailable, "download ticket unavailable")
		return nil, false
	}
	if !ok {
		httpx.WriteProblemExtra(w, r, 409, httpx.CodeConflict, "download ticket expired or unavailable", map[string]any{"reason": "download_ticket_invalid"})
		return nil, false
	}
	if meter, ok := w.(interface{ UsePrepaid(int64) }); ok {
		meter.UsePrepaid(n)
	}
	return func(written int64) {
		if h.observer != nil {
			h.observer("fallback_download", written)
		}
		if written >= n {
			return
		}
		t.mu.Lock()
		defer t.mu.Unlock()
		current, ok := t.index[id]
		if !ok {
			return
		}
		current.remaining += n - written
		t.index[id] = current
		if t.save(id, current) != nil {
			slog.Warn("could not settle download ticket")
		}
	}, true
}

// PurgeTickets clears grants when the owner removes their account or cloud data.
func (h *Handler) PurgeTickets(user string) {
	t := &h.tickets
	t.mu.Lock()
	defer t.mu.Unlock()
	for id, entry := range t.index {
		if entry.user != user {
			continue
		}
		delete(t.index, id)
		t.order[entry.slot] = ""
		if t.dir != "" {
			path := filepath.Join(t.dir, fmt.Sprintf("ticket-%04d.json", entry.slot))
			if err := os.Remove(path); err != nil && !os.IsNotExist(err) {
				h.log.Warn("could not remove download ticket")
			}
		}
	}
}
