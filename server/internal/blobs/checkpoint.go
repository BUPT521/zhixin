package blobs

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/BUPT521/zhixin/server/internal/httpx"
)

var ErrChunkHash = errors.New("upload chunk checksum mismatch")

func writeCheckpoint(path string, data any) error {
	raw, err := json.Marshal(data)
	if err != nil {
		return err
	}
	tmp := path + ".new"
	if err := os.WriteFile(tmp, raw, 0600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func (m *UploadManager) limit(schema int) int64 {
	if schema == 0 {
		return m.svc.MaxBytes()
	}
	if m.backups != nil && schema == m.backups.SchemaVersion() {
		return m.backups.MaxBytes()
	}
	return 0
}

type checkpoint struct {
	UploadInfo
	Owner, Device, Prefix string
	Schema                int
	Prepaid               int64
	Deadline              time.Time
}

// The data reaches disk before acknowledging an offset. A torn last PATCH
// may leave extra bytes, but never advances the durable prefix.
func (m *UploadManager) save(s *uploadSession) error {
	if m.dir == "" {
		return nil
	}
	if err := s.file.Sync(); err != nil {
		return err
	}
	return m.saveMetadata(s)
}

func (m *UploadManager) saveMetadata(s *uploadSession) error {
	if m.dir == "" {
		return nil
	}
	return writeCheckpoint(s.file.Name()+".json", checkpoint{
		UploadInfo: s.info(), Owner: s.userID, Device: s.device,
		Prefix: hex.EncodeToString(s.hash.Sum(nil)), Schema: s.schema,
		Prepaid: s.prepaid, Deadline: s.deadline,
	})
}

// Restore 只在开始接收请求前运行。完成两类会话的校验后才统一预留暂存空间。
func (m *UploadManager) Restore(dir string) (err error) {
	if dir == "" {
		return nil
	}
	if len(m.sessions) != 0 {
		return ErrUploadBusy
	}
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return err
	}
	m.dir = dir
	defer func() {
		if err == nil {
			return
		}
		// 目录暂时不可读或后续步骤出错时，保留已确认的文件供下一次启动使用。
		for _, s := range m.sessions {
			if s.file != nil {
				_ = s.file.Close()
			}
		}
		clear(m.sessions)
		m.dir = ""
	}()
	if err := m.restoreFiles(entries); err != nil {
		return err
	}
	if err := m.restoreDirect(entries); err != nil {
		return err
	}
	var staged int64
	for _, s := range m.sessions {
		if s.file != nil {
			staged += s.offset
		}
	}
	// 管理员可能在重启前调低了预算。先保留已确认的分片，旧文件释放到
	// 新上限以内之前，不再接收占用暂存空间的新字节。
	reserved := min(staged, m.budgetBytes)
	if !m.tempBudget.TryAcquire(reserved) {
		return ErrUploadBusy
	}
	m.restoreOverage = staged - reserved
	if m.restoreOverage > 0 {
		m.log.Warn("restored uploads exceed temporary storage budget", "staged_bytes", staged, "budget_bytes", m.budgetBytes)
	}
	return nil
}

func (m *UploadManager) restoreFiles(entries []os.DirEntry) error {
	for _, entry := range entries {
		name := entry.Name()
		if !strings.HasPrefix(name, "zhixin-upload-") || !entry.Type().IsRegular() {
			continue
		}
		path := filepath.Join(m.dir, name)
		switch {
		case strings.HasSuffix(name, ".new"):
			_ = os.Remove(path)
		case strings.HasSuffix(name, ".json"):
			if _, e := os.Stat(strings.TrimSuffix(path, ".json")); os.IsNotExist(e) {
				_ = os.Remove(path)
			}
		case !strings.Contains(name, "."):
			ok, err := m.restoreOne(path)
			if err != nil {
				return err
			}
			if !ok {
				_ = os.Remove(path + ".json")
				if err := os.Remove(path); err != nil {
					return err
				}
			}
		}
	}
	return nil
}

func (c checkpoint) valid(now time.Time, limit int64) bool {
	return validUploadID(c.ID) && c.Owner != "" && httpx.ValidSHA256(c.SHA256) &&
		c.Size > 0 && c.Size <= limit && c.Offset >= 0 && c.Offset <= c.Size &&
		c.Prepaid >= 0 && c.Prepaid <= c.Size-c.Offset && (c.Offset > 0 || c.Prepaid > 0) &&
		now.Before(c.ExpiresAt) && !c.ExpiresAt.After(c.Deadline)
}

// 只有确定记录无效才返回 false, nil，读写错误不能触发清理。
func (m *UploadManager) restoreOne(path string) (ok bool, err error) {
	b, err := os.ReadFile(path + ".json")
	if errors.Is(err, os.ErrNotExist) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	var c checkpoint
	if json.Unmarshal(b, &c) != nil || !c.valid(m.nowTime(), m.limit(c.Schema)) ||
		len(m.sessions) >= maxUploadSessions || m.sessions[c.ID] != nil {
		return false, nil
	}
	f, err := os.OpenFile(path, os.O_RDWR, 0600)
	if err != nil {
		return false, err
	}
	defer func() {
		if !ok {
			_ = f.Close()
		}
	}()
	h := sha256.New()
	if _, err := io.CopyN(h, f, c.Offset); err != nil {
		if errors.Is(err, io.EOF) {
			return false, nil
		}
		return false, err
	}
	if hex.EncodeToString(h.Sum(nil)) != c.Prefix {
		return false, nil
	}
	if err := f.Truncate(c.Offset); err != nil {
		return false, err
	}
	m.sessions[c.ID] = &uploadSession{
		id: c.ID, userID: c.Owner, device: c.Device, schema: c.Schema, sha256: c.SHA256,
		size: c.Size, offset: c.Offset, prepaid: c.Prepaid, file: f, hash: h,
		expiresAt: c.ExpiresAt, deadline: c.Deadline,
	}
	return true, nil
}

func (m *UploadManager) shutdown() {
	if m.dir == "" {
		m.CloseAll()
		return
	}
	m.mu.Lock()
	all := make([]*uploadSession, 0, len(m.sessions))
	for _, s := range m.sessions {
		all = append(all, s)
	}
	m.mu.Unlock()
	for _, s := range all {
		s.mu.Lock()
		if s.direct && !s.closed && s.charged {
			s.closed = true
		} else if s.offset == 0 && s.prepaid == 0 || s.closed {
			m.removeSessionLocked(s)
		} else {
			s.closed = true
			_ = s.file.Close()
			s.file = nil
		}
		s.mu.Unlock()
	}
}
