package blobs

import (
	"crypto/sha256"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// 私有目录中只保存账号和服务端会话标识，临时 URL、Referer 与凭据不落盘。
type directCheckpoint struct {
	ID, Owner, Hash, Multipart string
	Size, PartSize, Offset     int64
	Expires, Deadline          time.Time
}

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

func (m *UploadManager) saveDirect(s *uploadSession) error {
	if m.dir == "" {
		return nil
	}
	return writeCheckpoint(filepath.Join(m.dir, "direct-"+s.id+".json"), directCheckpoint{s.id, s.userID, s.sha256, s.multipartID, s.size, s.partSize, s.offset, s.expiresAt, s.deadline})
}

func (m *UploadManager) forgetDirect(s *uploadSession) error {
	if m.dir != "" {
		if err := m.removeFile(filepath.Join(m.dir, "direct-"+s.id+".json")); err != nil && !os.IsNotExist(err) {
			m.log.Warn("could not remove direct upload checkpoint; will retry")
			return ErrUploadBusy
		}
	}
	return nil
}

func (m *UploadManager) restoreDirect(entries []os.DirEntry) error {
	for _, f := range entries {
		if !f.Type().IsRegular() || !strings.HasPrefix(f.Name(), "direct-") || !strings.HasSuffix(f.Name(), ".json") {
			continue
		}
		name := filepath.Join(m.dir, f.Name())
		raw, err := os.ReadFile(name)
		if err != nil {
			return err
		}
		var c directCheckpoint
		if json.Unmarshal(raw, &c) != nil || !validUploadID(c.ID) || f.Name() != "direct-"+c.ID+".json" || c.Owner == "" || !httpx.ValidSHA256(c.Hash) ||
			c.Size <= 0 || c.Size > m.limit(0) || c.Offset < 0 || c.Offset > c.Size ||
			!m.nowTime().Before(c.Expires) || c.Expires.After(c.Deadline) || len(m.sessions) >= maxUploadSessions || m.sessions[c.ID] != nil ||
			(c.Multipart == "" && c.PartSize != 0) || (c.Multipart != "" && (c.PartSize < minPartSize || c.PartSize > maxPartSize || (c.Size-1)/c.PartSize >= 10000)) {
			if err := os.Remove(name); err != nil {
				return err
			}
			continue
		}
		// 重启后重新向存储服务查询分片，本地 offset 仅用于判断是否出现新进度。
		m.sessions[c.ID] = &uploadSession{id: c.ID, userID: c.Owner, sha256: c.Hash, multipartID: c.Multipart, size: c.Size, partSize: c.PartSize, offset: c.Offset, hash: sha256.New(), expiresAt: c.Expires, deadline: c.Deadline, direct: true, charged: true}
	}
	return nil
}
