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
	b, err := json.Marshal(checkpoint{s.info(), s.userID, s.device, hex.EncodeToString(s.hash.Sum(nil)), s.schema, s.prepaid, s.deadline})
	if err != nil {
		return err
	}
	name := s.file.Name() + ".json"
	if err = os.WriteFile(name+".new", b, 0600); err != nil {
		return err
	}
	return os.Rename(name+".new", name)
}

// Restore runs before serving requests. The configured directory is private
// to one instance. Only verified file prefixes count against the shared budget.
func (m *UploadManager) Restore(dir string) error {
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
	m.dir = dir
	for _, entry := range entries {
		name := entry.Name()
		if !strings.HasPrefix(name, "zhixin-upload-") || !entry.Type().IsRegular() {
			continue
		}
		path := filepath.Join(dir, name)
		if strings.HasSuffix(name, ".new") {
			_ = os.Remove(path)
			continue
		}
		if strings.HasSuffix(name, ".json") {
			if _, e := os.Stat(strings.TrimSuffix(path, ".json")); os.IsNotExist(e) {
				_ = os.Remove(path)
			}
			continue
		}
		if strings.Contains(name, ".") {
			continue
		}
		if !m.restoreOne(path) {
			_ = os.Remove(path + ".json")
			if err := os.Remove(path); err != nil {
				return err
			}
		}
	}
	return m.restoreDirect(entries)
}

func (m *UploadManager) restoreOne(path string) bool {
	var c checkpoint
	b, e := os.ReadFile(path + ".json")
	if e != nil || json.Unmarshal(b, &c) != nil || !validUploadID(c.ID) || c.Owner == "" || !httpx.ValidSHA256(c.SHA256) ||
		c.Size <= 0 || c.Offset < 0 || c.Offset > c.Size || c.Prepaid < 0 || c.Prepaid > c.Size-c.Offset || (c.Offset == 0 && c.Prepaid == 0) || c.Size > m.limit(c.Schema) || !m.nowTime().Before(c.ExpiresAt) || c.ExpiresAt.After(c.Deadline) ||
		len(m.sessions) >= maxUploadSessions || m.sessions[c.ID] != nil {
		return false
	}
	f, e := os.OpenFile(path, os.O_RDWR, 0600)
	if e != nil {
		return false
	}
	h := sha256.New()
	if _, e = io.CopyN(h, f, c.Offset); e != nil || hex.EncodeToString(h.Sum(nil)) != c.Prefix || f.Truncate(c.Offset) != nil || !m.tempBudget.TryAcquire(c.Offset) {
		_ = f.Close()
		return false
	}
	m.sessions[c.ID] = &uploadSession{id: c.ID, userID: c.Owner, device: c.Device, schema: c.Schema, sha256: c.SHA256, size: c.Size, offset: c.Offset, prepaid: c.Prepaid, file: f, hash: h, expiresAt: c.ExpiresAt, deadline: c.Deadline}
	return true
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
