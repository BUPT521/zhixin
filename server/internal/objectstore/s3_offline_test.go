package objectstore

import (
	"errors"
	"net/http"
	"strings"
	"testing"

	"github.com/minio/minio-go/v7"
)

// TestS3ConfigConfigured 核对“有没有配对象存储”只看 endpoint：部署时按这个判断
// 用 S3 还是本地目录。
func TestS3ConfigConfigured(t *testing.T) {
	if (S3Config{}).Configured() {
		t.Fatal("没有 endpoint 时 Configured 应为假")
	}
	if !(S3Config{Endpoint: "127.0.0.1:9000"}).Configured() {
		t.Fatal("配了 endpoint 时 Configured 应为真")
	}
}

// TestNewS3RejectsInvalidEndpoint 核对端点写错时建客户端就报错，而不是等到第一次
// 请求才发现配置有问题。
func TestNewS3RejectsInvalidEndpoint(t *testing.T) {
	_, err := NewS3(S3Config{Endpoint: "bad endpoint:9000", Bucket: "zhixin", AccessKey: "k", SecretKey: "s"})
	if err == nil {
		t.Fatal("非法 endpoint 应在建客户端时报错")
	}
}

// TestS3RejectsEmptyPrefixOffline 核对不连对象存储就能拒绝的输入：空前缀的列举与
// 清理会读整个 bucket 或清空 bucket，必须在发请求之前报错，limit 不大于 0 时
// 返回空页。
func TestS3RejectsEmptyPrefixOffline(t *testing.T) {
	// Referer 只影响 HTTP 客户端，不访问网络，所以这里不需要起服务端。
	client, err := NewS3(S3Config{
		Endpoint:  "127.0.0.1:9000",
		Bucket:    "zhixin",
		AccessKey: "access",
		SecretKey: "secret",
		Referer:   "https://zhixin.example",
	})
	if err != nil {
		t.Fatalf("NewS3: %v", err)
	}
	ctx := t.Context()
	if err := client.RemovePrefix(ctx, ""); err == nil || !strings.Contains(err.Error(), "空前缀") {
		t.Fatalf("清理空前缀应被拒绝: %v", err)
	}
	if _, err := client.List(ctx, ""); err == nil || !strings.Contains(err.Error(), "空前缀") {
		t.Fatalf("列举空前缀应被拒绝: %v", err)
	}
	if _, err := client.ListPage(ctx, "", "", 10); err == nil || !strings.Contains(err.Error(), "空前缀") {
		t.Fatalf("分页列举空前缀应被拒绝: %v", err)
	}
	for _, limit := range []int{0, -1} {
		page, err := client.ListPage(ctx, "attachments/", "", limit)
		if err != nil || page != nil {
			t.Fatalf("limit=%d 应返回空页: %+v, %v", limit, page, err)
		}
	}
}

// TestS3MapNotFoundClassifiesStorageErrors 核对对象不存在的判定只认服务端给的
// 错误码与 404：其余错误原样返回，下载与对账据此区分“没有这个对象”与“存储故障”。
func TestS3MapNotFoundClassifiesStorageErrors(t *testing.T) {
	for _, tc := range []struct {
		name string
		err  error
		want error
	}{
		{"no_such_key", minio.ErrorResponse{Code: "NoSuchKey"}, ErrNotFound},
		{"no_such_object", minio.ErrorResponse{Code: "NoSuchObject"}, ErrNotFound},
		{"not_found_code", minio.ErrorResponse{Code: "NotFound"}, ErrNotFound},
		{"status_404", minio.ErrorResponse{StatusCode: http.StatusNotFound}, ErrNotFound},
		{"status_503", minio.ErrorResponse{StatusCode: http.StatusServiceUnavailable}, nil},
		{"plain_error", errors.New("connection reset"), nil},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got := mapNotFound(tc.err)
			if tc.want != nil {
				if !errors.Is(got, tc.want) {
					t.Fatalf("mapNotFound(%+v) = %v，期望 %v", tc.err, got, tc.want)
				}
				return
			}
			if got != tc.err {
				t.Fatalf("其余错误应原样返回: %v", got)
			}
		})
	}
}
