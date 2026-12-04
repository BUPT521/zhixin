package llmproxy

import (
	"bytes"
	"context"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/secretbox"
)

// budgetWriter 记录写响应时实例预算的占用：非流式正文写回期间，读取响应时预留的
// 字节必须还在账上。
type budgetWriter struct {
	header http.Header
	status int
	body   bytes.Buffer
	mem    *byteBudget
	used   int64
	wrote  bool
}

func (w *budgetWriter) Header() http.Header { return w.header }
func (w *budgetWriter) WriteHeader(status int) {
	if !w.wrote {
		w.status = status
		w.wrote = true
	}
}
func (w *budgetWriter) Write(p []byte) (int, error) {
	if !w.wrote {
		w.WriteHeader(http.StatusOK)
	}
	w.used = w.mem.inUse()
	return w.body.Write(p)
}

// TestHandlerHoldsResponseBudgetWhileWriting 守住非流式正文的实例预算生命周期：
// 占位从读取响应时开始，要等到写回结束才归还，写回期间不能提前释放。
func TestHandlerHoldsResponseBudgetWhileWriting(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"id":"r","object":"response","status":"completed","output":[],"usage":{"total_tokens":5}}`))
	}))
	defer upstream.Close()

	cfg := baseConfig()
	cfg.MaxRequestBytes = 1024
	cfg.MaxResponseBytes = 4096
	cfg.MaxInstanceBytes = 1 << 20
	env := newTestServer(t, cfg, func(c *MemoryCatalog, box *secretbox.Box) {
		putProvider(t, c, box, "up", upstream.URL, "sk-server")
		putModel(t, c, ModelRecord{Name: "deepseek-flash", Kind: KindChat, Routes: []Route{{ProviderID: "up", UpstreamModel: "deepseek-flash"}}})
	})
	token, err := env.authSvc.Register(context.Background(), "budget-write@b.cn", "password1", "")
	if err != nil {
		t.Fatal(err)
	}
	principal, err := env.authSvc.Authenticate(context.Background(), token.AccessToken)
	if err != nil {
		t.Fatal(err)
	}

	body := []byte(`{"model":"deepseek-flash","input":[{"role":"user","content":"hi"}]}`)
	req := httptest.NewRequest(http.MethodPost, "/v1/llm/responses", bytes.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	req = req.WithContext(auth.WithPrincipal(req.Context(), principal))
	w := &budgetWriter{header: http.Header{}, mem: env.proxy.mem}
	env.proxy.Responses(w, req, RequestOptions{})
	if w.status != http.StatusOK {
		t.Fatalf("响应状态应为 200，得到 %d：%s", w.status, w.body.String())
	}
	if !w.wrote || w.body.Len() == 0 {
		t.Fatal("没有写出响应正文")
	}
	if w.used < cfg.MaxResponseBytes {
		t.Fatalf("写回期间应仍占用 %d 字节的响应预算，实际只占 %d 字节", cfg.MaxResponseBytes, w.used)
	}
	if used := env.proxy.mem.inUse(); used != 0 {
		t.Fatalf("请求结束之后实例预算应全部归还，仍有 %d 字节", used)
	}
}
