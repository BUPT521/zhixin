package backup

import (
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/testutil"
)

// failingStore 让用例把一次请求停在备份存储的某个方法上。嵌入的 Store 保持
// nil：没有被期望调用的方法一旦被调用就会 panic，提示用例补桩。
type failingStore struct {
	Store
	putErr       error
	listErr      error
	openErr      error
	deleteErr    error
	deleteAllErr error
}

func (f failingStore) Put(context.Context, string, Meta, io.Reader, int) error {
	return f.putErr
}

func (f failingStore) List(context.Context, string) ([]Meta, error) { return nil, f.listErr }

func (f failingStore) Open(context.Context, string, string) (Meta, io.ReadCloser, error) {
	return Meta{}, nil, f.openErr
}

func (f failingStore) Delete(context.Context, string, string) error { return f.deleteErr }

func (f failingStore) DeleteAll(context.Context, string) error { return f.deleteAllErr }

// newFailureServer 用给定的存储替身装配处理器；登录方式仍走 PostgreSQL 测试库，
// 只替换备份存储这一层。
func newFailureServer(t *testing.T, st Store) (*testutil.Client, *auth.Service) {
	t.Helper()
	store := OpenTestStore(t)
	authSvc := auth.NewService(store.Auth, time.Hour, 24*time.Hour)
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	handler := NewHandler(NewService(st, objectstore.NewMemory(), testMaxBytes, testKept, testSchemaVersion), log)
	return testutil.NewClient(t, testutil.NewServer(
		testAPI{h: handler},
		auth.Middleware(authSvc, log),
	)), authSvc
}

// TestHandlerReportsStorageFailures 守住存储层失败时的形状：备份的读写删除任何
// 一步出错都回 500 internal，而不是把空列表或空 zip 当作成功，让客户端以为云端
// 数据已经写进去或已经清空。
func TestHandlerReportsStorageFailures(t *testing.T) {
	down := errors.New("backup storage unavailable")
	validID := strings.Repeat("a", 32)
	tests := []struct {
		name string
		st   failingStore
		call func(t *testing.T, c *testutil.Client, token string) *http.Response
	}{
		{
			name: "upload",
			st:   failingStore{putErr: down},
			call: func(t *testing.T, c *testutil.Client, token string) *http.Response {
				return upload(t, c, token, []byte("zip"), testSchemaVersion)
			},
		},
		{
			name: "list",
			st:   failingStore{listErr: down},
			call: func(_ *testing.T, c *testutil.Client, token string) *http.Response {
				return c.Do(http.MethodGet, "/v1/backups", token, nil, nil)
			},
		},
		{
			name: "download",
			st:   failingStore{openErr: down},
			call: func(_ *testing.T, c *testutil.Client, token string) *http.Response {
				return c.Do(http.MethodGet, "/v1/backups/"+validID, token, nil, nil)
			},
		},
		{
			name: "delete",
			st:   failingStore{deleteErr: down},
			call: func(_ *testing.T, c *testutil.Client, token string) *http.Response {
				return c.Do(http.MethodDelete, "/v1/backups/"+validID, token, nil, nil)
			},
		},
		{
			name: "delete all",
			st:   failingStore{deleteAllErr: down},
			call: func(_ *testing.T, c *testutil.Client, token string) *http.Response {
				return c.Do(http.MethodDelete, "/v1/backups", token, nil, nil)
			},
		},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			c, authSvc := newFailureServer(t, tc.st)
			token := signIn(t, authSvc, "fail-"+strings.ReplaceAll(tc.name, " ", "-")+"@b.cn")
			resp := tc.call(t, c, token)
			if resp.StatusCode != http.StatusInternalServerError {
				resp.Body.Close()
				t.Fatalf("%s 存储失败应回 500，得到 %d", tc.name, resp.StatusCode)
			}
			p := testutil.ReadProblem(t, resp)
			if p.Status != http.StatusInternalServerError || p.Code != string(httpx.CodeInternal) {
				t.Fatalf("%s 存储失败应回 problem internal，得到 %+v", tc.name, p)
			}
		})
	}
}

// TestHandlerRejectsMalformedContentHash 守住 X-Content-SHA256 的形状校验：只有 64
// 位小写十六进制才进入落盘，大写、过短、非十六进制与空值都在 400 停下，不产生
// 一次临时文件之外的写入。
func TestHandlerRejectsMalformedContentHash(t *testing.T) {
	c, authSvc := newTestServer(t)
	token := signIn(t, authSvc, "hash@b.cn")

	for _, sha := range []string{
		strings.Repeat("a", 63), strings.Repeat("A", 64),
		strings.Repeat("g", 64), "not-a-hash", "",
	} {
		resp := c.Do(http.MethodPost, "/v1/backups", token, strings.NewReader("zip"), map[string]string{
			"Content-Type":     "application/zip",
			"X-Content-SHA256": sha,
			"X-Schema-Version": "30",
		})
		p := testutil.ReadProblem(t, resp)
		if resp.StatusCode != http.StatusBadRequest || p.Code != string(httpx.CodeInvalidRequest) {
			t.Fatalf("哈希 %q 应回 400 invalid_request，得到 %d %+v", sha, resp.StatusCode, p)
		}
		if sha != "" && !strings.Contains(p.Detail, "64 lowercase hex") {
			t.Fatalf("哈希 %q 的错误说明应指出格式要求，得到 %q", sha, p.Detail)
		}
	}
	// 全部被拒之后账号下仍然没有备份。
	if items := listBackups(t, c, token); len(items) != 0 {
		t.Fatalf("非法哈希不应留下备份：%+v", items)
	}
}

func TestUploadRejectsEmptyBackupBeforeRetention(t *testing.T) {
	h := NewHandler(NewService(failingStore{}, objectstore.NewMemory(), testMaxBytes, 1, testSchemaVersion), slog.Default())
	params := api.PostV1BackupsParams{
		XContentSHA256: fmt.Sprintf("%x", sha256.Sum256(nil)),
		XSchemaVersion: testSchemaVersion,
	}
	for _, length := range []int64{0, -1} {
		req := httptest.NewRequest(http.MethodPost, "/v1/backups", http.NoBody)
		req.ContentLength = length
		req = req.WithContext(auth.WithPrincipal(req.Context(), auth.Principal{UserID: "u1"}))
		w := httptest.NewRecorder()
		h.Upload(w, req, params)
		if w.Code != http.StatusBadRequest {
			t.Fatalf("ContentLength=%d，摘要匹配的空包应在存储前被拒绝，得到 %d", length, w.Code)
		}
		if problem := testutil.ReadProblem(t, w.Result()); problem.Code != string(httpx.CodeInvalidRequest) {
			t.Fatalf("空包应回 invalid_request，得到 %+v", problem)
		}
	}
}

// TestHandlerEmptyBackupListIsArray 守住空清单的形状：没有备份时 backups 是空数组
// 而不是 null 或省略，客户端不需要为空字段另写分支。
func TestHandlerEmptyBackupListIsArray(t *testing.T) {
	c, authSvc := newTestServer(t)
	token := signIn(t, authSvc, "empty@b.cn")

	body := string(testutil.ReadBody(t, c.Do(http.MethodGet, "/v1/backups", token, nil, nil)))
	if !strings.Contains(body, `"backups":[]`) {
		t.Fatalf("空清单应是空数组，得到 %s", body)
	}
}

// TestHandlerUploadStoresExactSizeLimit 守住大小上限的边界：等于上限的包体可以
// 上传并记录确切字节数，比上限多一个字节回 413。上限按配置的 MaxBytes 判断，不
// 依赖 Content-Length。
func TestHandlerUploadStoresExactSizeLimit(t *testing.T) {
	c, authSvc := newTestServer(t)
	token := signIn(t, authSvc, "limit@b.cn")

	exact := make([]byte, testMaxBytes)
	for i := range exact {
		exact[i] = 'x'
	}
	resp := upload(t, c, token, exact, testSchemaVersion)
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("恰好等于上限应接受，得到 %d", resp.StatusCode)
	}
	items := listBackups(t, c, token)
	if len(items) != 1 || items[0].Size == nil || *items[0].Size != int64(testMaxBytes) {
		t.Fatalf("备份记录的字节数应是 %d：%+v", testMaxBytes, items)
	}

	resp = upload(t, c, token, append(exact, 'x'), testSchemaVersion)
	p := testutil.ReadProblem(t, resp)
	if p.Status != http.StatusRequestEntityTooLarge || p.Code != string(httpx.CodePayloadTooLarge) {
		t.Fatalf("超过上限一个字节应回 413，得到 %+v", p)
	}
	// 被拒的超限上传不能淘汰已有备份。
	if items := listBackups(t, c, token); len(items) != 1 {
		t.Fatalf("超限上传不应改变已有备份：%+v", items)
	}
}
