package blobs

import (
	"bytes"
	"context"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/testutil"
)

// newFaultServer 装配只注入调用者的处理器链：鉴权由固定的 Principal 代替，用例
// 因此不必建库，只需要一个能按需失败的附件存储。
func newFaultServer(t *testing.T, store Store, maxBytes, accountBytes int64) *testutil.Client {
	t.Helper()
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	svc := NewService(store, maxBytes).SetAccountBytes(accountBytes)
	handler := NewHandler(store, svc, log)
	return testutil.NewClient(t, testutil.NewServer(
		testAPI{h: handler},
		func(next http.Handler) http.Handler {
			return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				next.ServeHTTP(w, r.WithContext(auth.WithPrincipal(r.Context(), auth.Principal{UserID: "u1"})))
			})
		},
	))
}

// TestHandlerHeadAnswersByStatusOnly 核对 HEAD 分支：路径里的哈希格式不对是 400，
// 存储故障是 500，命中时给出字节数。HEAD 没有响应体，错误也只给状态码。
func TestHandlerHeadAnswersByStatusOnly(t *testing.T) {
	data := []byte("head-body")
	t.Run("hit", func(t *testing.T) {
		store := &faultyBlobStore{statFn: func(context.Context, string, string) (int64, error) {
			return int64(len(data)), nil
		}}
		resp := newFaultServer(t, store, 1<<20, 0).Do(http.MethodHead, "/v1/blobs/"+shaA, "", nil, nil)
		if resp.StatusCode != http.StatusOK || resp.Header.Get("Content-Length") != "9" {
			t.Fatalf("命中 HEAD = %d，长度 %q", resp.StatusCode, resp.Header.Get("Content-Length"))
		}
	})

	t.Run("malformed_hash", func(t *testing.T) {
		resp := newFaultServer(t, &faultyBlobStore{}, 1<<20, 0).Do(http.MethodHead, "/v1/blobs/not-a-hash", "", nil, nil)
		if resp.StatusCode != http.StatusBadRequest {
			t.Fatalf("非法哈希 HEAD = %d，期望 400", resp.StatusCode)
		}
	})

	t.Run("store_failure", func(t *testing.T) {
		store := &faultyBlobStore{statFn: func(context.Context, string, string) (int64, error) {
			return 0, errors.New("object storage timeout")
		}}
		resp := newFaultServer(t, store, 1<<20, 0).Do(http.MethodHead, "/v1/blobs/"+shaA, "", nil, nil)
		if resp.StatusCode != http.StatusInternalServerError {
			t.Fatalf("存储故障 HEAD = %d，期望 500", resp.StatusCode)
		}
	})
}

// TestHandlerGetDistinguishesMissingAndFailure 核对下载的两类失败：没有这个附件
// 回 404 not_found，存储故障回 500 internal，不把故障报成“不存在”。
func TestHandlerGetDistinguishesMissingAndFailure(t *testing.T) {
	for _, tc := range []struct {
		name    string
		openFn  func(context.Context, string, string) (io.ReadCloser, int64, error)
		want    int
		wantErr httpx.Code
	}{
		{
			name: "missing",
			openFn: func(context.Context, string, string) (io.ReadCloser, int64, error) {
				return nil, 0, ErrNotFound
			},
			want:    http.StatusNotFound,
			wantErr: httpx.CodeNotFound,
		},
		{
			name: "store_failure",
			openFn: func(context.Context, string, string) (io.ReadCloser, int64, error) {
				return nil, 0, errors.New("object storage timeout")
			},
			want:    http.StatusInternalServerError,
			wantErr: httpx.CodeInternal,
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			store := &faultyBlobStore{openFn: tc.openFn}
			p := testutil.ReadProblem(t, newFaultServer(t, store, 1<<20, 0).
				Do(http.MethodGet, "/v1/blobs/"+shaA, "", nil, nil))
			if p.Status != tc.want || p.Code != string(tc.wantErr) {
				t.Fatalf("GET = %d %q，期望 %d %q", p.Status, p.Code, tc.want, tc.wantErr)
			}
		})
	}
}

// TestHandlerPutRejectsMalformedHash 核对上传入口先校验路径哈希：格式不对时直接
// 400 invalid_request，不读请求体也不碰存储。
func TestHandlerPutRejectsMalformedHash(t *testing.T) {
	store := &faultyBlobStore{}
	c := newFaultServer(t, store, 1<<20, 0)
	p := testutil.ReadProblem(t, c.Do(http.MethodPut, "/v1/blobs/XYZ", "", strings.NewReader("x"), nil))
	if p.Status != http.StatusBadRequest || p.Code != string(httpx.CodeInvalidRequest) {
		t.Fatalf("非法哈希 PUT = %d %q", p.Status, p.Code)
	}
	if store.reserveCalls != 0 || store.saveCalls != 0 {
		t.Fatalf("非法哈希不应进入存储: reserve=%d save=%d", store.reserveCalls, store.saveCalls)
	}
}

// TestHandlerPutReportsStoreFailure 核对写入失败的 500：保存报错又不是账号总量
// 超限时，回 500 internal 并回滚预留，客户端不会看到 413。
func TestHandlerPutReportsStoreFailure(t *testing.T) {
	saveErr := errors.New("disk full")
	store := &faultyBlobStore{saveFn: func(context.Context, string, string, int64, io.Reader) error {
		return saveErr
	}}
	body := []byte("attachment-bytes")
	p := testutil.ReadProblem(t, newFaultServer(t, store, 1<<20, 1<<30).
		Do(http.MethodPut, "/v1/blobs/"+blobSHA(body), "", bytes.NewReader(body), nil))
	if p.Status != http.StatusInternalServerError || p.Code != string(httpx.CodeInternal) {
		t.Fatalf("写入失败 PUT = %d %q", p.Status, p.Code)
	}
	if store.releaseCalls != 1 {
		t.Fatalf("保存失败应回滚一次预留，实际 %d 次", store.releaseCalls)
	}
}

// TestHandlerExistsReportsStoreFailure 核对批量存在查询的 500：索引读不出来时不能
// 把全部哈希都报成不存在，否则客户端会重传一遍。
func TestHandlerExistsReportsStoreFailure(t *testing.T) {
	store := &faultyBlobStore{existsFn: func(context.Context, string, []string) ([]string, error) {
		return nil, errors.New("attachment index unavailable")
	}}
	p := testutil.ReadProblem(t, newFaultServer(t, store, 1<<20, 0).
		Do(http.MethodPost, "/v1/blobs/exists", "", strings.NewReader(`{"hashes":["`+shaA+`"]}`),
			map[string]string{"Content-Type": "application/json"}))
	if p.Status != http.StatusInternalServerError || p.Code != string(httpx.CodeInternal) {
		t.Fatalf("索引故障 exists = %d %q", p.Status, p.Code)
	}
}

// TestHandlerExistsReturnsEmptyArray 核对没有命中时返回空数组而不是 null，客户端
// 不必区分两种“都没有”。
func TestHandlerExistsReturnsEmptyArray(t *testing.T) {
	store := &faultyBlobStore{existsFn: func(context.Context, string, []string) ([]string, error) {
		return nil, nil
	}}
	resp := newFaultServer(t, store, 1<<20, 0).Do(http.MethodPost, "/v1/blobs/exists", "",
		strings.NewReader(`{"hashes":["`+shaA+`"]}`), map[string]string{"Content-Type": "application/json"})
	body := string(testutil.ReadBody(t, resp))
	if resp.StatusCode != http.StatusOK || !strings.Contains(body, `"existing":[]`) {
		t.Fatalf("没有命中 = %d %s", resp.StatusCode, body)
	}
}
