package llmproxy

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// adminTestEnv 在代理测试环境之上装配管理处理器。处理器直接调用，不经过
// internal/admin 的中间件：这一层只核对校验、保存与刷新快照。
type adminTestEnv struct {
	*testEnv
	admin *Admin
}

func newAdminTestServer(t *testing.T, cfg config.LLMConfig, setup func(Catalog, *config.Box)) *adminTestEnv {
	t.Helper()
	env := newTestServer(t, cfg, setup)
	return &adminTestEnv{testEnv: env, admin: NewAdmin(env.proxy, env.catalog, env.box, 1<<20)}
}

// useCatalog 把处理器与路由器都指向另一个存储实现，用来让读取或写入失败。
func (e *adminTestEnv) useCatalog(c Catalog) {
	e.proxy.router.catalog = c
	e.admin.catalog = c
}

// adminCall 用 body（可以是 api 的输入结构，也可以是 map）调用一个管理方法，
// 返回记录下来的响应。body 为 nil 时请求没有正文。
func adminCall(t *testing.T, body any, handler func(http.ResponseWriter, *http.Request)) *httptest.ResponseRecorder {
	t.Helper()
	var reader io.Reader
	if body != nil {
		raw, err := json.Marshal(body)
		if err != nil {
			t.Fatalf("序列化请求体失败: %v", err)
		}
		reader = bytes.NewReader(raw)
	}
	r := httptest.NewRequest(http.MethodPost, "/admin/v1/llm", reader)
	if body != nil {
		r.Header.Set("Content-Type", "application/json")
	}
	rec := httptest.NewRecorder()
	handler(rec, r)
	return rec
}

// adminProblem 断言响应是指定状态与错误码的 problem，并返回解析后的内容。
func adminProblem(t *testing.T, rec *httptest.ResponseRecorder, wantStatus int, wantCode httpx.Code) api.Problem {
	t.Helper()
	if rec.Code != wantStatus {
		t.Fatalf("期望状态 %d，得到 %d：%s", wantStatus, rec.Code, rec.Body.String())
	}
	var p api.Problem
	if err := json.Unmarshal(rec.Body.Bytes(), &p); err != nil {
		t.Fatalf("解析 problem 失败: %v（%s）", err, rec.Body.String())
	}
	if p.Status != wantStatus || p.Code != wantCode {
		t.Fatalf("期望 %d %s，得到 %d %s", wantStatus, wantCode, p.Status, p.Code)
	}
	return p
}

// adminResponse 断言状态并解出响应正文。
func adminResponse[T any](t *testing.T, rec *httptest.ResponseRecorder, wantStatus int) T {
	t.Helper()
	if rec.Code != wantStatus {
		t.Fatalf("期望状态 %d，得到 %d：%s", wantStatus, rec.Code, rec.Body.String())
	}
	var out T
	if err := json.Unmarshal(rec.Body.Bytes(), &out); err != nil {
		t.Fatalf("解析响应失败: %v（%s）", err, rec.Body.String())
	}
	return out
}

func strPtr(s string) *string { return &s }
func intPtr(v int) *int       { return &v }
func int64Ptr(v int64) *int64 { return &v }
func boolPtr(v bool) *bool    { return &v }

// adminFailingCatalog 在真实存储之上按需让某一次调用失败，用来覆盖管理接口把
// 存储错误交回 500 的分支；没有设置错误的调用照常交给真实存储。
type adminFailingCatalog struct {
	Catalog
	errProviders      error
	errProvider       error
	errModels         error
	errPutProvider    error
	errDeleteProvider error
	errPutModel       error
	errDeleteModel    error
}

func (c adminFailingCatalog) LoadCatalog(ctx context.Context) ([]ProviderRecord, []ModelRecord, error) {
	if c.errProviders != nil {
		return nil, nil, c.errProviders
	}
	if c.errModels != nil {
		return nil, nil, c.errModels
	}
	return c.Catalog.LoadCatalog(ctx)
}

func (c adminFailingCatalog) Provider(ctx context.Context, id string) (ProviderRecord, error) {
	if c.errProvider != nil {
		return ProviderRecord{}, c.errProvider
	}
	return c.Catalog.Provider(ctx, id)
}

func (c adminFailingCatalog) Models(ctx context.Context) ([]ModelRecord, error) {
	if c.errModels != nil {
		return nil, c.errModels
	}
	return c.Catalog.Models(ctx)
}

func (c adminFailingCatalog) PutProvider(ctx context.Context, p ProviderRecord, previous *time.Time) error {
	if c.errPutProvider != nil {
		return c.errPutProvider
	}
	return c.Catalog.PutProvider(ctx, p, previous)
}

func (c adminFailingCatalog) DeleteProvider(ctx context.Context, id string, previous *time.Time) error {
	if c.errDeleteProvider != nil {
		return c.errDeleteProvider
	}
	return c.Catalog.DeleteProvider(ctx, id, previous)
}

func (c adminFailingCatalog) PutModel(ctx context.Context, m ModelRecord, previous *time.Time) error {
	if c.errPutModel != nil {
		return c.errPutModel
	}
	return c.Catalog.PutModel(ctx, m, previous)
}

func (c adminFailingCatalog) DeleteModel(ctx context.Context, name string, previous *time.Time) error {
	if c.errDeleteModel != nil {
		return c.errDeleteModel
	}
	return c.Catalog.DeleteModel(ctx, name, previous)
}
