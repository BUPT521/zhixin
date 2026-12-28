package blobs

import (
	"context"
	"errors"
	"fmt"
	"os"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

const (
	minPartSize   = 2 << 20 // 客户端建议值和已有断点的下限。
	minS3PartSize = 5 << 20 // S3 合并分片时要求末片以外的每片至少为 5 MiB。
	maxPartSize   = 16 << 20
	signWindow    = 8
)

type uploadOptions struct {
	direct     bool
	partSize   int64
	fallbackID string
}

// 服务端向 OSS 查询完成的分片。客户端只提供文件摘要、长度和期望的分片大小，
// 不接受其提供的对象键、OSS 会话号、完成清单或校验标签。
func (m *UploadManager) inspectParts(ctx context.Context, s *uploadSession) ([]objectstore.UploadedPart, bool, error) {
	key := s.stagingKey() + ".part"
	parts, err := m.multipart.ListParts(ctx, key, s.multipartID)
	if errors.Is(err, objectstore.ErrNotFound) {
		// 合并成功但响应丢失，旧的 uploadId 随合并失效。
		obj, statErr := m.svc.objects.Stat(ctx, key)
		if statErr == nil && obj.Size == s.size {
			s.offset = s.size
			s.merged = true
			return nil, true, nil
		}
	}
	if err != nil {
		return nil, false, err
	}
	ordered := make([]objectstore.UploadedPart, (s.size-1)/s.partSize+1)
	var offset int64
	for _, part := range parts {
		if part.Number < 1 || part.Number > len(ordered) || part.ETag == "" || ordered[part.Number-1].Number != 0 {
			return nil, false, ErrHashMismatch
		}
		expected := min(s.partSize, s.size-int64(part.Number-1)*s.partSize)
		if part.Size != expected {
			return nil, false, ErrHashMismatch
		}
		ordered[part.Number-1] = part
		offset += part.Size
	}
	if offset > s.offset {
		s.expiresAt = minTime(m.nowTime().Add(uploadSessionTTL), s.deadline)
	}
	s.offset = offset
	return ordered, false, nil
}

func minTime(a, b time.Time) time.Time {
	if a.Before(b) {
		return a
	}
	return b
}

func (m *UploadManager) prepareParts(ctx context.Context, s *uploadSession, info *UploadInfo) error {
	key := s.stagingKey() + ".part"
	var parts []objectstore.UploadedPart
	if s.multipartID == "" {
		id, err := m.multipart.BeginParts(ctx, key)
		if err != nil || id == "" {
			return ErrUploadBusy
		}
		s.multipartID = id
		parts, _, err = m.inspectParts(ctx, s)
		if err != nil {
			return ErrUploadBusy
		}
	} else {
		var err error
		parts, _, err = m.inspectParts(ctx, s)
		if err != nil {
			return err
		}
	}
	missing := make([]api.BlobUploadPart, 0, signWindow)
	more := false
	for i, p := range parts {
		if p.Number != 0 {
			continue
		}
		if len(missing) >= signWindow {
			more = true
			break
		}
		offset := int64(i) * s.partSize
		length := min(s.partSize, s.size-offset)
		signed, ref, err := m.multipart.SignPart(ctx, key, s.multipartID, i+1, length)
		if err != nil {
			return err
		}
		if ref != "" {
			info.directReferer = &ref
		}
		missing = append(missing, api.BlobUploadPart{Number: i + 1, Offset: offset, Size: length, Url: signed})
	}
	info.parts = &missing
	info.moreParts = &more
	info.ChunkSize = s.partSize
	info.Offset = s.offset
	info.ExpiresAt = s.expiresAt.UTC()
	return nil
}

func (m *UploadManager) completeMultipart(ctx context.Context, s *uploadSession) error {
	parts, complete, err := m.inspectParts(ctx, s)
	if err != nil || complete {
		return err
	}
	if s.offset != s.size {
		return ErrUploadBusy
	}
	if err := m.multipart.CompleteParts(ctx, s.stagingKey()+".part", s.multipartID, parts); err != nil {
		return err
	}
	s.merged = true
	return nil
}

// 只转换同一账号、同一摘要和大小的活跃会话。终止原直传后客户端从零分片中转。
// 预付只覆盖该会话的剩余中转字节，重放或跨账号请求不能借用预付。
func (m *UploadManager) fallback(s *uploadSession) error {
	f, err := os.CreateTemp(m.dir, "zhixin-upload-*")
	if err != nil {
		return fmt.Errorf("stage fallback: %w", err)
	}
	oldOffset := s.offset
	s.offset = 0
	s.file = f
	if s.charged {
		s.prepaid = s.size
	}
	if err = m.save(s); err == nil {
		err = m.removeDirect(s)
	}
	if err != nil {
		s.offset = oldOffset
		s.file = nil
		s.prepaid = 0
		_ = f.Close()
		_ = os.Remove(f.Name())
		_ = os.Remove(f.Name() + ".json")
		return err
	}
	s.direct = false
	s.partSize = 0
	s.multipartID = ""
	if m.observer != nil {
		m.observer("fallback_upload", s.size)
	}
	return nil
}
