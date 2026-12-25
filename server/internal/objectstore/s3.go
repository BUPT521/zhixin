package objectstore

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/minio/minio-go/v7"
	"github.com/minio/minio-go/v7/pkg/credentials"
)

// DefaultPresignTTL is the default validity window for direct object-store download URLs.
const DefaultPresignTTL = 5 * time.Minute

// S3 是 S3 兼容对象存储的实现。自建时用 MinIO，换成阿里云 OSS、腾讯云 COS
// 这类兼容接口时只改 endpoint 与密钥（ADR-0016）。
type S3 struct {
	client        *minio.Client
	presignClient *minio.Client
	presignTTL    time.Duration
	referer       string
	bucket        string
}

// S3Config 是连接对象存储需要的全部配置，来自环境变量。
type S3Config struct {
	// Endpoint 是 host[:port]，不带协议；UseSSL 决定用 https 还是 http。
	Endpoint  string
	Bucket    string
	AccessKey string
	SecretKey string
	Region    string
	UseSSL    bool
	// PublicEndpoint 可选：仅用于本地签发客户端直连下载 URL（ADR-0176），读写仍走 Endpoint。
	PublicEndpoint string
	// PublicUseSSL 控制直连下载 URL 的协议；留空时由配置层继承 UseSSL。
	PublicUseSSL bool
	DirectUpload bool
	// PresignTTL 控制直连下载 URL 的有效期；非正数时取 DefaultPresignTTL。
	PresignTTL time.Duration
	// Referer 是发往对象存储的每个请求都带上的 Referer 头，为空时不带。
	// bucket 的防盗链白名单只放站点域名时填它：SDK 调用带 Authorization 本来
	// 不受 Referer 校验，统一带上之后，换成预签名、STS 这类不带 Authorization
	// 的路径时与现在的行为一致（运维手册 §4.15）。
	Referer string
}

// Configured reports whether object storage is configured at all.
func (c S3Config) Configured() bool { return c.Endpoint != "" }

// NewS3 建立客户端。它不访问网络：连通性由 Ping 在就绪检查时确认。
func NewS3(opts S3Config) (*S3, error) {
	if opts.Endpoint == "" || opts.Bucket == "" || opts.AccessKey == "" || opts.SecretKey == "" {
		return nil, errors.New("objectstore: S3 需要 endpoint、bucket、access key 与 secret key")
	}
	options := &minio.Options{
		Creds:  credentials.NewStaticV4(opts.AccessKey, opts.SecretKey, ""),
		Secure: opts.UseSSL,
		Region: opts.Region,
	}
	if opts.Referer != "" {
		base, err := minio.DefaultTransport(opts.UseSSL)
		if err != nil {
			return nil, fmt.Errorf("objectstore: 建对象存储的 HTTP 客户端失败: %w", err)
		}
		options.Transport = refererTransport{base: base, referer: opts.Referer}
	}
	client, err := minio.New(opts.Endpoint, options)
	if err != nil {
		return nil, fmt.Errorf("objectstore: 建 S3 客户端失败: %w", err)
	}
	var presignClient *minio.Client
	presignTTL := opts.PresignTTL
	if presignTTL <= 0 {
		presignTTL = DefaultPresignTTL
	}
	if opts.PublicEndpoint != "" {
		if opts.Region == "" {
			return nil, errors.New("objectstore: 直连签名需要显式指定 region 以确保纯本地签名")
		}
		presignClient, err = minio.New(opts.PublicEndpoint, &minio.Options{
			Creds:  credentials.NewStaticV4(opts.AccessKey, opts.SecretKey, ""),
			Secure: opts.PublicUseSSL,
			Region: opts.Region,
		})
		if err != nil {
			return nil, fmt.Errorf("objectstore: 建 S3 签名客户端失败: %w", err)
		}
	}
	return &S3{
		client:        client,
		presignClient: presignClient,
		presignTTL:    presignTTL,
		referer:       opts.Referer,
		bucket:        opts.Bucket,
	}, nil
}

// PresignGet 在本地为 key 签发短时 GET 下载地址（ADR-0176）；未配置 PublicEndpoint 时
// 返回 ok=false，不发任何网络请求。
func (s *S3) PresignGet(ctx context.Context, key, contentType string) (string, string, bool, error) {
	if s.presignClient == nil {
		return "", "", false, nil
	}
	reqParams := url.Values{}
	if contentType != "" {
		reqParams.Set("response-content-type", contentType)
	}
	u, err := s.presignClient.PresignedGetObject(ctx, s.bucket, key, s.presignTTL, reqParams)
	if err != nil {
		return "", "", false, fmt.Errorf("objectstore: 签发下载地址失败: %w", err)
	}
	return u.String(), s.referer, true, nil
}

// PresignUpload 只准向随机暂存键上传给定长度，正式对象和校验副本不对客户端开放写入。
func (s *S3) PresignUpload(ctx context.Context, key string, size int64) (string, string, error) {
	return s.signUpload(ctx, key, size, nil)
}

func (s *S3) signUpload(ctx context.Context, key string, size int64, query url.Values) (string, string, error) {
	if s.presignClient == nil || !strings.HasPrefix(key, UploadStagingPrefix) || !strings.HasSuffix(key, ".part") || size <= 0 {
		return "", "", errors.New("objectstore: 无效的直传请求")
	}
	headers := http.Header{"Content-Length": {strconv.FormatInt(size, 10)}}
	u, err := s.presignClient.PresignHeader(ctx, http.MethodPut, s.bucket, key, s.presignTTL, query, headers)
	if err != nil {
		return "", "", fmt.Errorf("objectstore: 签发上传地址失败: %w", err)
	}
	if !strings.Contains(";"+u.Query().Get("X-Amz-SignedHeaders")+";", ";content-length;") {
		return "", "", errors.New("objectstore: 上传签名缺少长度约束")
	}
	return u.String(), s.referer, nil
}

// refererTransport 给每个发往对象存储的请求补上 Referer。已有 Referer 的请求
// 不覆盖，请求本体不原地修改，因为 RoundTripper 的约定是不改传进来的请求。
type refererTransport struct {
	base    http.RoundTripper
	referer string
}

func (t refererTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	if t.referer == "" || req.Header.Get("Referer") != "" {
		return t.base.RoundTrip(req)
	}
	clone := req.Clone(req.Context())
	clone.Header.Set("Referer", t.referer)
	return t.base.RoundTrip(clone)
}

func (s *S3) Put(ctx context.Context, key string, data io.Reader, info Info) error {
	res, err := s.client.PutObject(ctx, s.bucket, key, data, info.Size, minio.PutObjectOptions{
		ContentType: info.ContentType,
	})
	if err != nil {
		return fmt.Errorf("objectstore: 上传失败: %w", err)
	}
	if res.Size != info.Size {
		return fmt.Errorf("objectstore: 上传了 %d 字节，与声明的 %d 不符", res.Size, info.Size)
	}
	return nil
}

func (s *S3) Copy(ctx context.Context, src, dst string) error {
	_, err := s.client.CopyObject(ctx,
		minio.CopyDestOptions{Bucket: s.bucket, Object: dst},
		minio.CopySrcOptions{Bucket: s.bucket, Object: src},
	)
	if err != nil {
		return mapNotFound(err)
	}
	return nil
}

func (s *S3) Open(ctx context.Context, key string) (io.ReadCloser, Info, error) {
	obj, err := s.client.GetObject(ctx, s.bucket, key, minio.GetObjectOptions{})
	if err != nil {
		return nil, Info{}, mapNotFound(err)
	}
	// GetObject 是惰性的，先取元数据才能在读取之前发现对象不存在。
	st, err := obj.Stat()
	if err != nil {
		_ = obj.Close()
		return nil, Info{}, mapNotFound(err)
	}
	return obj, Info{Size: st.Size, ContentType: st.ContentType}, nil
}

// OpenRange reads an inclusive byte range [start, end] (end < 0 reads to EOF).
// Info.Size always reports the full object size.
func (s *S3) OpenRange(ctx context.Context, key string, start, end int64) (io.ReadCloser, Info, error) {
	if start < 0 || (end >= 0 && end < start) {
		return nil, Info{}, errors.New("objectstore: invalid byte range")
	}
	st, err := s.client.StatObject(ctx, s.bucket, key, minio.StatObjectOptions{})
	if err != nil {
		return nil, Info{}, mapNotFound(err)
	}
	if start >= st.Size {
		return nil, Info{Size: st.Size, ContentType: st.ContentType}, errors.New("objectstore: byte range out of bounds")
	}
	if end < 0 || end >= st.Size {
		end = st.Size - 1
	}
	opts := minio.GetObjectOptions{}
	if err := opts.SetRange(start, end); err != nil {
		return nil, Info{}, err
	}
	obj, err := s.client.GetObject(ctx, s.bucket, key, opts)
	if err != nil {
		return nil, Info{}, mapNotFound(err)
	}
	return obj, Info{Size: st.Size, ContentType: st.ContentType}, nil
}

func (s *S3) Stat(ctx context.Context, key string) (Info, error) {
	st, err := s.client.StatObject(ctx, s.bucket, key, minio.StatObjectOptions{})
	if err != nil {
		return Info{}, mapNotFound(err)
	}
	return Info{Size: st.Size, ContentType: st.ContentType, ModTime: st.LastModified, ETag: st.ETag, VersionID: st.VersionID}, nil
}

func (s *S3) Remove(ctx context.Context, key string) error {
	return s.removeVersion(ctx, key, "")
}

func (s *S3) removeVersion(ctx context.Context, key, version string) error {
	if err := s.client.RemoveObject(ctx, s.bucket, key, minio.RemoveObjectOptions{VersionID: version}); err != nil {
		return fmt.Errorf("objectstore: 删除失败: %w", err)
	}
	return nil
}

// RemovePrefix 按前缀列出对象并批量删除；删除账号时一次调用即可清完全部附件。
func (s *S3) RemovePrefix(ctx context.Context, prefix string) error {
	if prefix == "" {
		return errors.New("objectstore: 拒绝删除空前缀")
	}
	rmCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	listCh := s.client.ListObjects(rmCtx, s.bucket, minio.ListObjectsOptions{Prefix: prefix, Recursive: true})
	objectsCh := make(chan minio.ObjectInfo, 64)
	var listErr error
	go func() {
		defer close(objectsCh)
		for obj := range listCh {
			if obj.Err != nil {
				listErr = fmt.Errorf("objectstore: 列出前缀 %q 失败: %w", prefix, obj.Err)
				cancel()
				return
			}
			select {
			case objectsCh <- obj:
			case <-rmCtx.Done():
				return
			}
		}
	}()
	var rmErr error
	for res := range s.client.RemoveObjects(rmCtx, s.bucket, objectsCh, minio.RemoveObjectsOptions{}) {
		if res.Err != nil && rmErr == nil {
			rmErr = fmt.Errorf("objectstore: 删除前缀 %q 下的 %q 失败: %w", prefix, res.ObjectName, res.Err)
		}
	}
	if listErr != nil {
		return listErr
	}
	return rmErr
}

// List 按前缀列出对象；没有对象时返回空切片，备份对账靠它读出现有键。
// 写入时间取自 ListObjectsV2 的 LastModified，备份对账据此判断宽限期。
func (s *S3) List(ctx context.Context, prefix string) ([]Object, error) {
	if prefix == "" {
		return nil, errors.New("objectstore: 拒绝列出空前缀")
	}
	out := make([]Object, 0)
	objs := s.client.ListObjects(ctx, s.bucket, minio.ListObjectsOptions{Prefix: prefix, Recursive: true})
	for obj := range objs {
		if obj.Err != nil {
			return nil, fmt.Errorf("objectstore: 列出前缀 %q 失败: %w", prefix, obj.Err)
		}
		out = append(out, Object{Key: obj.Key, ModTime: obj.LastModified, ETag: obj.ETag})
	}
	return out, nil
}

// ListPage 用 StartAfter 从上次的最后一个键继续列举，最多 limit 个对象。对账
// 因此只持有当前一页，不必把整个前缀读进内存。
func (s *S3) ListPage(ctx context.Context, prefix, after string, limit int) ([]Object, error) {
	if prefix == "" {
		return nil, errors.New("objectstore: 拒绝列出空前缀")
	}
	if limit <= 0 {
		return nil, nil
	}
	listCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	out := make([]Object, 0, limit)
	objs := s.client.ListObjects(listCtx, s.bucket, minio.ListObjectsOptions{
		Prefix:     prefix,
		Recursive:  true,
		StartAfter: after,
		MaxKeys:    limit,
	})
	for obj := range objs {
		if obj.Err != nil {
			return nil, fmt.Errorf("objectstore: 列出前缀 %q 失败: %w", prefix, obj.Err)
		}
		out = append(out, Object{Key: obj.Key, ModTime: obj.LastModified, ETag: obj.ETag})
		if len(out) >= limit {
			cancel()
			break
		}
	}
	return out, nil
}

func (s *S3) Ping(ctx context.Context) error {
	ok, err := s.client.BucketExists(ctx, s.bucket)
	if err != nil {
		return fmt.Errorf("objectstore: 对象存储不可达: %w", err)
	}
	if !ok {
		return fmt.Errorf("objectstore: bucket %q 不存在", s.bucket)
	}
	return nil
}

// mapNotFound 把对象存储的“没有这个键”统一成 ErrNotFound，其余的照原样返回。
func mapNotFound(err error) error {
	resp := minio.ToErrorResponse(err)
	if resp.Code == "NoSuchKey" || resp.Code == "NoSuchObject" || resp.Code == "NotFound" || resp.StatusCode == 404 {
		return ErrNotFound
	}
	return err
}
