package objectstore

import (
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
)

// newFailingS3 起一个固定应答的 S3 兼容端点，返回指向它的客户端。状态码 403 与
// 404 都是终态错误，SDK 不会重试，用例因此不必等退避；只需要内存里的 httptest
// 服务端，不需要真实 bucket。
func newFailingS3(t *testing.T, status int, code string) *S3 {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/xml")
		w.WriteHeader(status)
		_, _ = io.WriteString(w, `<?xml version="1.0" encoding="UTF-8"?><Error><Code>`+code+
			`</Code><Message>stub failure</Message></Error>`)
	}))
	t.Cleanup(srv.Close)
	endpoint, err := url.Parse(srv.URL)
	if err != nil {
		t.Fatalf("解析测试端点: %v", err)
	}
	client, err := NewS3(S3Config{
		Endpoint:  endpoint.Host,
		Bucket:    "zhixin",
		AccessKey: "access",
		SecretKey: "secret",
	})
	if err != nil {
		t.Fatalf("NewS3: %v", err)
	}
	return client
}

// TestS3WrapsTransportFailures 核对传输层失败时的错误封装：每种操作都返回带操作
// 说明的错误，并且不把存储故障说成“对象不存在”，对账与下载据此区分。
func TestS3WrapsTransportFailures(t *testing.T) {
	client := newFailingS3(t, http.StatusForbidden, "AccessDenied")
	ctx := t.Context()
	key := AttachmentKey("u1", "abcdef")
	body := []byte("payload")

	for _, tc := range []struct {
		name    string
		call    func() error
		wantMsg string
	}{
		{"put", func() error {
			return client.Put(ctx, key, strings.NewReader("payload"), Info{Size: int64(len(body))})
		}, "上传失败"},
		{"copy", func() error {
			return client.Copy(ctx, key, key+".copy")
		}, ""},
		{"open", func() error {
			rc, _, err := client.Open(ctx, key)
			if rc != nil {
				_ = rc.Close()
			}
			return err
		}, ""},
		{"remove", func() error { return client.Remove(ctx, key) }, "删除失败"},
		{"list", func() error {
			_, err := client.List(ctx, AttachmentObjectPrefix)
			return err
		}, "列出前缀"},
		{"list_page", func() error {
			_, err := client.ListPage(ctx, AttachmentObjectPrefix, "", 10)
			return err
		}, "列出前缀"},
		{"remove_prefix", func() error {
			return client.RemovePrefix(ctx, AttachmentPrefix("u1"))
		}, "列出前缀"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			err := tc.call()
			if err == nil {
				t.Fatal("存储返回 403 时应报错")
			}
			if errors.Is(err, ErrNotFound) {
				t.Fatalf("403 不能被当成对象不存在: %v", err)
			}
			if tc.wantMsg != "" && !strings.Contains(err.Error(), tc.wantMsg) {
				t.Fatalf("错误应说明操作（期望包含 %q）: %v", tc.wantMsg, err)
			}
		})
	}
}

// TestS3PingReportsUnreachableAndMissingBucket 核对就绪检查的两种失败：存储不可达
// 与 bucket 不存在分开报错，运维据此判断是网络还是配置问题。
func TestS3PingReportsUnreachableAndMissingBucket(t *testing.T) {
	forbidden := newFailingS3(t, http.StatusForbidden, "AccessDenied")
	if err := forbidden.Ping(t.Context()); err == nil || !strings.Contains(err.Error(), "不可达") {
		t.Fatalf("403 应报存储不可达: %v", err)
	}

	missing := newFailingS3(t, http.StatusNotFound, "NoSuchBucket")
	if err := missing.Ping(t.Context()); err == nil || !strings.Contains(err.Error(), "不存在") {
		t.Fatalf("bucket 不存在应单独报错: %v", err)
	}
}

// TestS3StatKeepsTransportError 核对取元数据时只把“没有这个键”映射成 ErrNotFound，
// 其余错误原样返回，下载路径不会把权限问题报成 404。
func TestS3StatKeepsTransportError(t *testing.T) {
	client := newFailingS3(t, http.StatusForbidden, "AccessDenied")
	_, err := client.Stat(t.Context(), AttachmentKey("u1", "abcdef"))
	if err == nil || errors.Is(err, ErrNotFound) {
		t.Fatalf("403 不能被映射成 ErrNotFound: %v", err)
	}
}
