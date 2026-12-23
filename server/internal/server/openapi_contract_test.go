package server

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	"go.yaml.in/yaml/v4"
)

type openAPISpec struct {
	Paths map[string]map[string]any `yaml:"paths"`
}

func loadOpenAPISpec(t *testing.T) openAPISpec {
	t.Helper()
	raw, err := os.ReadFile(filepath.Join("..", "..", "api", "openapi.yaml"))
	if err != nil {
		t.Fatalf("读取 openapi.yaml 失败: %v", err)
	}
	var spec openAPISpec
	if err := yaml.Unmarshal(raw, &spec); err != nil {
		t.Fatalf("解析 openapi.yaml 失败: %v", err)
	}
	if len(spec.Paths) == 0 {
		t.Fatal("openapi.yaml 未解析出任何路径")
	}
	return spec
}

func assertProblemContract(t *testing.T, resp *http.Response, wantStatus int) map[string]any {
	t.Helper()
	if resp.StatusCode != wantStatus {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("status = %d, want %d, body = %s", resp.StatusCode, wantStatus, string(body))
	}
	ct := resp.Header.Get("Content-Type")
	if !strings.HasPrefix(ct, "application/problem+json") {
		t.Fatalf("Content-Type = %q, want application/problem+json", ct)
	}
	var body map[string]any
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		t.Fatalf("解码 problem+json 失败: %v", err)
	}
	for _, key := range []string{"type", "title", "status", "detail"} {
		v, ok := body[key]
		if !ok || v == nil || v == "" {
			t.Fatalf("problem+json 缺少必填字段 %q: %+v", key, body)
		}
	}
	if got, ok := body["status"].(float64); !ok || int(got) != wantStatus {
		t.Fatalf("problem.status = %v, want %d", body["status"], wantStatus)
	}
	return body
}

// TestOpenAPIContractRoutesRegistered 核对 openapi.yaml 中的每条路径与 HTTP 方法
// 在 Build 装配后的路由器上都已注册（不返回 404/405，且带有效身份时能进入真实处理链）。
func TestOpenAPIContractRoutesRegistered(t *testing.T) {
	spec := loadOpenAPISpec(t)
	h := newHarness(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken})
	token, userID := h.register("contract@b.cn")
	h.markContactVerified(userID)

	concretePath := func(tmpl string) string {
		r := strings.NewReplacer(
			"{id}", "00000000-0000-0000-0000-000000000000",
			"{session_id}", "00000000-0000-0000-0000-000000000000",
			"{event_id}", "00000000-0000-0000-0000-000000000000",
			"{upload_id}", strings.Repeat("a", 32),
			"{sha256}", strings.Repeat("a", 64),
			"{name}", "zhixin-chat",
		)
		return r.Replace(tmpl)
	}

	httpMethods := map[string]bool{
		"get": true, "post": true, "put": true, "patch": true, "delete": true, "head": true,
	}

	for pathTmpl, ops := range spec.Paths {
		for method := range ops {
			lower := strings.ToLower(method)
			if !httpMethods[lower] {
				continue
			}
			upper := strings.ToUpper(lower)
			reqPath := concretePath(pathTmpl)
			tok := token
			if strings.HasPrefix(pathTmpl, "/admin/") {
				tok = testAdminToken
			}
			var body io.Reader
			var hdr map[string]string
			if upper == http.MethodPost || upper == http.MethodPut || upper == http.MethodPatch {
				body = strings.NewReader("{}")
				hdr = map[string]string{"Content-Type": "application/json"}
			}
			resp := h.do(upper, reqPath, tok, body, hdr)
			// 路由级未匹配会返回 Go stdlib ServeMux 的 text/plain 404 或 405。
			// 对已注册但目标记录不存在返回 404 problem+json 的接口，Content-Type 必须是 application/problem+json。
			ct := resp.Header.Get("Content-Type")
			if resp.StatusCode == http.StatusMethodNotAllowed {
				t.Fatalf("%s %s 返回 405 Method Not Allowed，疑似未按契约注册", upper, pathTmpl)
			}
			if resp.StatusCode == http.StatusNotFound && !strings.HasPrefix(ct, "application/problem+json") &&
				!(upper == http.MethodHead && ct == "") {
				t.Fatalf("%s %s 返回非契约 404 (Content-Type=%q)，疑似路由未注册", upper, pathTmpl, ct)
			}
		}
	}
}

// TestOpenAPIContractValidationAndDefaults 覆盖 CONTRACT-01：未知字段拒绝、
// problem+json 字段形状、max_output_tokens 默认值与上下限、同步分页上下限。
func TestOpenAPIContractValidationAndDefaults(t *testing.T) {
	var mu sync.Mutex
	var lastUpstreamBody map[string]any
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/v1/responses":
			var req map[string]any
			if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
				http.Error(w, err.Error(), http.StatusBadRequest)
				return
			}
			mu.Lock()
			lastUpstreamBody = req
			mu.Unlock()
			if stream, _ := req["stream"].(bool); stream {
				w.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
				fmt.Fprint(w, "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"hi\"}\n\n")
				fmt.Fprint(w, "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":{\"usage\":{\"input_tokens\":5,\"output_tokens\":2}}}\n\n")
				return
			}
			w.Header().Set("Content-Type", "application/json")
			fmt.Fprint(w, `{"id":"resp-1","object":"response","output":[],"usage":{"input_tokens":5,"output_tokens":2}}`)
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer upstream.Close()

	h := newHarness(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken})
	if code := h.json("POST", "/admin/v1/providers", testAdminToken, map[string]any{
		"id": "contract-up", "base_url": upstream.URL + "/v1", "api_key": "sk-test",
	}, nil); code != http.StatusCreated {
		t.Fatalf("create provider: %d", code)
	}
	if code := h.json("POST", "/admin/v1/models", testAdminToken, map[string]any{
		"name": "zhixin-chat",
		"kind": "chat",
		"routes": []map[string]any{{
			"provider_id": "contract-up", "upstream_model": "deepseek-chat",
			"supports_tools": true, "supports_images": true,
			"input_price": 1000000, "cached_input_price": 1000000, "output_price": 1000000,
		}},
	}, nil); code != http.StatusCreated {
		t.Fatalf("create model: %d", code)
	}

	token, userID := h.register("contract-body@b.cn")
	h.markContactVerified(userID)

	// 1. 未知字段被拒绝并返回标准 problem+json
	resp := h.do("POST", "/v1/auth/login", "", strings.NewReader(`{"identifier":"contract-body@b.cn","password":"password1","extra_field":1}`),
		map[string]string{"Content-Type": "application/json"})
	assertProblemContract(t, resp, http.StatusBadRequest)

	// 2. max_output_tokens 越界（< 16 或 > 32768）返回 400 problem+json
	for _, badTokens := range []int{15, 32769} {
		payload := fmt.Sprintf(`{"model":"zhixin-chat","input":[{"role":"user","content":"hello"}],"max_output_tokens":%d}`, badTokens)
		resp = h.do("POST", "/v1/llm/responses", token, strings.NewReader(payload),
			map[string]string{"Content-Type": "application/json"})
		assertProblemContract(t, resp, http.StatusBadRequest)
	}

	// 3. 省略 max_output_tokens 时使用契约默认值 4096，且 store 固定写成 false
	resp = h.do("POST", "/v1/llm/responses", token, strings.NewReader(`{"model":"zhixin-chat","input":[{"role":"user","content":"hello"}],"store":true}`),
		map[string]string{"Content-Type": "application/json"})
	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("non-stream responses status = %d, body = %s", resp.StatusCode, string(body))
	}
	if ct := resp.Header.Get("Content-Type"); !strings.HasPrefix(ct, "application/json") {
		t.Fatalf("non-stream Content-Type = %q, want application/json", ct)
	}
	mu.Lock()
	gotMax, _ := lastUpstreamBody["max_output_tokens"].(float64)
	gotStore, hasStore := lastUpstreamBody["store"].(bool)
	mu.Unlock()
	if int(gotMax) != 4096 {
		t.Fatalf("default max_output_tokens = %v, want 4096", gotMax)
	}
	if !hasStore || gotStore {
		t.Fatalf("forwarded store = %v (present=%v), want false", gotStore, hasStore)
	}

	// 4. 流式请求返回 text/event-stream
	resp = h.do("POST", "/v1/llm/responses", token, strings.NewReader(`{"model":"zhixin-chat","input":[{"role":"user","content":"hello"}],"stream":true}`),
		map[string]string{"Content-Type": "application/json", "Accept-Encoding": "gzip"})
	if resp.Header.Get("Content-Encoding") != "" || resp.Header.Get("X-Content-Type-Options") != "nosniff" {
		t.Fatalf("SSE headers: %v", resp.Header)
	}
	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("stream responses status = %d, body = %s", resp.StatusCode, string(body))
	}
	if ct := resp.Header.Get("Content-Type"); !strings.HasPrefix(ct, "text/event-stream") {
		t.Fatalf("stream Content-Type = %q, want text/event-stream", ct)
	}
	streamBytes, _ := io.ReadAll(resp.Body)
	if !bytes.Contains(streamBytes, []byte("response.completed")) {
		t.Fatalf("stream body missing response.completed: %s", string(streamBytes))
	}

	// 5. 同步拉取 limit 越界（0 或 1001）返回 400 problem+json
	for _, limit := range []int{0, 1001} {
		resp = h.do("GET", fmt.Sprintf("/v2/sync/pull?after_seq=0&limit=%d", limit), token, nil, nil)
		assertProblemContract(t, resp, http.StatusBadRequest)
	}
}
