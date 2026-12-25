package objectstore

import (
	"context"
	"errors"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/minio/minio-go/v7"
)

// UploadedPart 仅来自服务端向对象存储发出的 ListParts，不接受客户端提交的 ETag。
type UploadedPart struct {
	Number int
	Size   int64
	ETag   string
}

type MultipartStore interface {
	BeginParts(context.Context, string) (string, error)
	ListParts(context.Context, string, string) ([]UploadedPart, error)
	SignPart(context.Context, string, string, int, int64) (string, string, error)
	CompleteParts(context.Context, string, string, []UploadedPart) error
	AbortParts(context.Context, string, string) error
}

func (s *S3) BeginParts(ctx context.Context, key string) (string, error) {
	if s.presignClient == nil || !strings.HasPrefix(key, UploadStagingPrefix) || !strings.HasSuffix(key, ".part") {
		return "", errors.New("invalid multipart staging key")
	}
	return (minio.Core{Client: s.client}).NewMultipartUpload(ctx, s.bucket, key, minio.PutObjectOptions{ContentType: "application/octet-stream"})
}

func (s *S3) SignPart(ctx context.Context, key, id string, number int, size int64) (string, string, error) {
	if id == "" || number < 1 || number > 10000 {
		return "", "", errors.New("invalid multipart request")
	}
	return s.signUpload(ctx, key, size, url.Values{"partNumber": {strconv.Itoa(number)}, "uploadId": {id}})
}

func (s *S3) ListParts(ctx context.Context, key, id string) ([]UploadedPart, error) {
	core := minio.Core{Client: s.client}
	parts := []UploadedPart{}
	for marker := 0; ; {
		list, err := core.ListObjectParts(ctx, s.bucket, key, id, marker, 1000)
		if err != nil {
			if minio.ToErrorResponse(err).Code == "NoSuchUpload" {
				return nil, ErrNotFound
			}
			return nil, err
		}
		for _, p := range list.ObjectParts {
			parts = append(parts, UploadedPart{p.PartNumber, p.Size, p.ETag})
		}
		if !list.IsTruncated {
			return parts, nil
		}
		if list.NextPartNumberMarker <= marker || list.NextPartNumberMarker > 10000 || len(parts) > 10000 {
			return nil, errors.New("invalid multipart page")
		}
		marker = list.NextPartNumberMarker
	}
}

func (s *S3) CompleteParts(ctx context.Context, key, id string, parts []UploadedPart) error {
	done := make([]minio.CompletePart, len(parts))
	for i, p := range parts {
		done[i] = minio.CompletePart{PartNumber: p.Number, ETag: p.ETag}
	}
	_, err := (minio.Core{Client: s.client}).CompleteMultipartUpload(ctx, s.bucket, key, id, done, minio.PutObjectOptions{ContentType: "application/octet-stream"})
	return err
}

func (s *S3) AbortParts(ctx context.Context, key, id string) error {
	err := (minio.Core{Client: s.client}).AbortMultipartUpload(ctx, s.bucket, key, id)
	if minio.ToErrorResponse(err).Code == "NoSuchUpload" {
		return nil
	}
	return err
}

// 进程在发起分片后、保存会话前退出时，普通的对象枚举无法发现未合并的分片。
func (s *S3) SweepParts(ctx context.Context, cutoff time.Time) error {
	core := minio.Core{Client: s.client}
	var key, id string
	for {
		page, err := core.ListMultipartUploads(ctx, s.bucket, UploadStagingPrefix, key, id, "", 128)
		if err != nil {
			return err
		}
		for _, u := range page.Uploads {
			if !u.Initiated.IsZero() && u.Initiated.Before(cutoff) && strings.HasPrefix(u.Key, UploadStagingPrefix) && strings.HasSuffix(u.Key, ".part") {
				if err := s.AbortParts(ctx, u.Key, u.UploadID); err != nil {
					return err
				}
			}
		}
		if !page.IsTruncated {
			return nil
		}
		if key == page.NextKeyMarker && id == page.NextUploadIDMarker {
			return errors.New("invalid multipart upload page")
		}
		key, id = page.NextKeyMarker, page.NextUploadIDMarker
	}
}
