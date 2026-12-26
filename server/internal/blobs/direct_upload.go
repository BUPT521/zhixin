package blobs

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"strings"
	"time"

	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

type verifiedCopyStore interface {
	SaveVerifiedCopy(ctx context.Context, user, sha string, size int64, source string) error
}

// SetDirectUpload 仅在用户配置了公网签名端点并显式允许直传后由服务端调用。
func (m *UploadManager) SetDirectUpload(signer objectstore.UploadSigner, reserve DownloadBudget) {
	m.signer, m.reserveUpload = signer, reserve
	m.multipart, _ = signer.(objectstore.MultipartStore)
}

func (s *uploadSession) stagingKey() string {
	return objectstore.UserUploadStagingPrefix(s.userID) + s.id
}

// 每个会话最多计费一次，到期时间固定。客户端若丢失 PUT 回执，再次创建时先核对暂存键。
func (m *UploadManager) prepareDirect(ctx context.Context, s *uploadSession, info *UploadInfo) error {
	if s.partSize > 0 {
		if err := m.prepareParts(ctx, s, info); err != nil {
			return err
		}
	} else if err := m.prepareWhole(ctx, s, info); err != nil {
		return err
	}
	if !s.charged {
		if err := reserveDirect(ctx, m.reserveUpload, s.userID, s.size); err != nil {
			return err
		}
		s.charged = true
		if m.observer != nil {
			m.observer("direct_start", s.size)
		}
	}
	return m.saveDirect(s)
}

func (m *UploadManager) prepareWhole(ctx context.Context, s *uploadSession, info *UploadInfo) error {
	part := s.stagingKey() + ".part"
	if s.charged {
		meta, err := m.svc.objects.Stat(ctx, part)
		switch {
		case err == nil && meta.Size == s.size:
			s.offset, info.Offset = s.size, s.size
			return nil
		case err != nil && !errors.Is(err, objectstore.ErrNotFound):
			return err
		}
		s.offset, info.Offset = 0, 0
	}
	url, ref, err := m.signer.PresignUpload(ctx, part, s.size)
	if err != nil {
		return err
	}
	info.directURL = &url
	if ref != "" {
		info.directReferer = &ref
	}
	return nil
}

// PUT 凭证有效时暂存键仍可重写。先复制到服务端私有键，只校验并发布同一份副本。
// 复制在对象存储内完成，应用服务器只经内网流式读一遍，不占本机暂存磁盘。
func (m *UploadManager) commitDirect(ctx context.Context, s *uploadSession) (UploadInfo, bool, error) {
	store, ok := m.store.(verifiedCopyStore)
	if !ok || !s.charged {
		return s.info(), false, ErrUploadBusy
	}
	objects := m.svc.objects
	base := s.stagingKey()
	snapshot := base + ".check"
	if s.partSize > 0 {
		if err := m.completeMultipart(ctx, s); err != nil {
			return s.info(), false, err
		}
		// 只有服务端能完成合并，合并后旧的 UploadPart 地址对该对象失效。
		snapshot = base + ".part"
	} else if err := objects.Copy(ctx, base+".part", snapshot); err != nil {
		if errors.Is(err, objectstore.ErrNotFound) {
			s.offset = 0
			// 客户端重新申请原会话即可重试直传。返回分片偏移会误导客户端改发分片。
			return s.info(), false, ErrUploadBusy
		}
		return s.info(), false, err
	}
	s.offset = s.size
	if err := verifySnapshot(ctx, objects, snapshot, s); err != nil {
		if errors.Is(err, ErrHashMismatch) {
			m.removeSessionLocked(s)
		}
		return s.info(), false, err
	}
	if !m.nowTime().Before(s.expiresAt) {
		m.removeSessionLocked(s)
		return s.info(), false, ErrUploadNotFound
	}
	err := m.svc.commit(ctx, s.userID, s.sha256, s.size, func() error {
		return store.SaveVerifiedCopy(ctx, s.userID, s.sha256, s.size, snapshot)
	})
	if err == nil && m.observer != nil {
		m.observer("direct_upload", s.size)
		if s.partSize > 0 {
			m.observer("multipart_upload", s.size)
		}
	}
	if err == nil || errors.Is(err, ErrStorageFull) {
		m.removeSessionLocked(s)
	}
	return s.info(), err == nil, err
}

func verifySnapshot(ctx context.Context, objects objectstore.Store, key string, s *uploadSession) error {
	rc, meta, err := objects.Open(ctx, key)
	if err != nil {
		return err
	}
	defer rc.Close()
	if meta.Size != s.size {
		return ErrHashMismatch
	}
	h := sha256.New()
	n, err := io.Copy(h, io.LimitReader(rc, s.size+1))
	if err != nil {
		return err
	}
	if n != s.size || hex.EncodeToString(h.Sum(nil)) != s.sha256 {
		return ErrHashMismatch
	}
	return nil
}

func (m *UploadManager) removeDirect(s *uploadSession) error {
	if err := m.forgetDirect(s); err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), releaseTimeout)
	defer cancel()
	if s.multipartID != "" && m.multipart != nil && !s.merged {
		if err := m.multipart.AbortParts(ctx, s.stagingKey()+".part", s.multipartID); err != nil {
			m.log.Warn("could not abort staged multipart upload")
		}
	}
	suffixes := []string{".part"}
	if s.partSize == 0 {
		suffixes = append(suffixes, ".check")
	}
	for _, suffix := range suffixes {
		if err := m.svc.objects.Remove(ctx, s.stagingKey()+suffix); err != nil {
			m.log.Warn("could not remove direct upload; scheduled for cleanup")
		}
	}
	return nil
}

// 只回收本服务暂存前缀内超过最长会话期限的对象，包括进程异常退出和旧地址重传的残留。
func (m *UploadManager) sweepDirect(ctx context.Context) {
	cutoff := m.nowTime().Add(-uploadMaxLifetime)
	objects := m.svc.objects
	if store, ok := m.multipart.(interface {
		SweepParts(context.Context, time.Time) error
	}); ok {
		if err := store.SweepParts(ctx, cutoff); err != nil {
			m.log.Warn("could not list or remove stale multipart uploads")
		}
	}
	var after string
	for ctx.Err() == nil {
		page, err := objects.ListPage(ctx, objectstore.UploadStagingPrefix, after, 128)
		if err != nil {
			m.log.Warn("could not list stale direct uploads")
			return
		}
		if len(page) == 0 {
			return
		}
		for _, obj := range page {
			after = obj.Key
			if obj.ModTime.IsZero() || !obj.ModTime.Before(cutoff) || !strings.HasPrefix(obj.Key, objectstore.UploadStagingPrefix) {
				continue
			}
			if err := objects.Remove(ctx, obj.Key); err != nil {
				m.log.Warn("could not remove expired direct upload")
			}
		}
	}
}
