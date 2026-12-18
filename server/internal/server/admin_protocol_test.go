package server

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
)

func TestAdminProviderProtocolRules(t *testing.T) {
	var dashCalls atomic.Int32
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/api/v1/services/embeddings/text-embedding/text-embedding" {
			http.NotFound(w, r)
			return
		}
		dashCalls.Add(1)
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"embeddings":[{"index":0,"embedding":[0.1,0.2,0.3,0.4]}],"usage":{"total_tokens":2}}`)
	}))
	defer upstream.Close()

	h := newHarness(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken})
	admin := func(method, path string, in, out any, want int) {
		t.Helper()
		if code := h.json(method, path, testAdminToken, in, out); code != want {
			t.Fatalf("%s %s: got %d, want %d", method, path, code, want)
		}
	}

	var created api.AdminProvider
	admin("POST", "/admin/v1/providers", map[string]any{
		"id": "dash", "base_url": upstream.URL + "/api/v1", "protocol": "dashscope", "api_key": "sk-dash",
	}, &created, http.StatusCreated)
	if created.Protocol != api.Dashscope {
		t.Fatalf("created protocol = %q", created.Protocol)
	}
	admin("POST", "/admin/v1/providers", map[string]any{
		"id": "bad-proto", "base_url": "https://plain.example/v1", "protocol": "other",
	}, nil, http.StatusBadRequest)

	// 百炼原生协议只用于嵌入模型，聊天模型即使价格齐全也要拒绝。
	chatRoute := map[string]any{
		"provider_id": "dash", "upstream_model": "chat",
		"input_price": 1000000, "cached_input_price": 1000000, "output_price": 1000000,
	}
	admin("POST", "/admin/v1/models", map[string]any{
		"name": "dash-chat", "kind": "chat", "routes": []any{chatRoute},
	}, nil, http.StatusBadRequest)

	// 来源的错误与模型自测都走原生接口：先配一条嵌入路由，再核对探测响应。
	admin("POST", "/admin/v1/models", map[string]any{
		"name": "dash-embed", "kind": "embedding", "dimensions": 4,
		"routes": []any{map[string]any{
			"provider_id": "dash", "upstream_model": "qwen3.7-text-embedding-flash",
			"max_batch": 20, "input_price": 125000,
		}},
	}, nil, http.StatusCreated)

	var providerProbe api.AdminProbe
	admin("POST", "/admin/v1/providers/dash/test", nil, &providerProbe, http.StatusOK)
	if !providerProbe.Ok {
		t.Fatalf("dashscope provider probe: %+v", providerProbe)
	}
	var modelProbe api.AdminProbe
	admin("POST", "/admin/v1/models/dash-embed/test", nil, &modelProbe, http.StatusOK)
	if !modelProbe.Ok || modelProbe.Dimensions == nil || *modelProbe.Dimensions != 4 {
		t.Fatalf("dashscope model probe: %+v", modelProbe)
	}
	if dashCalls.Load() != 2 {
		t.Fatalf("dashscope native endpoint calls = %d", dashCalls.Load())
	}

	// 已有路由引用来源时不能改协议；删掉模型之后才允许改回 OpenAI 兼容。
	admin("PUT", "/admin/v1/providers/dash", map[string]any{
		"base_url": upstream.URL + "/api/v1", "protocol": "openai",
	}, nil, http.StatusBadRequest)

	admin("POST", "/admin/v1/providers", map[string]any{
		"id": "plain", "base_url": "https://plain.example/v1",
	}, nil, http.StatusCreated)
	admin("POST", "/admin/v1/models", map[string]any{
		"name": "mixed-embed", "kind": "embedding", "dimensions": 4,
		"routes": []any{
			map[string]any{"provider_id": "dash", "upstream_model": "qwen3.7-text-embedding-flash", "input_price": 125000},
			map[string]any{"provider_id": "plain", "upstream_model": "other-model", "input_price": 125000},
		},
	}, nil, http.StatusBadRequest)

	admin("DELETE", "/admin/v1/models/dash-embed", nil, nil, http.StatusNoContent)
	var updated api.AdminProvider
	admin("PUT", "/admin/v1/providers/dash", map[string]any{
		"base_url": upstream.URL + "/api/v1", "protocol": "openai",
	}, &updated, http.StatusOK)
	if updated.Protocol != api.Openai {
		t.Fatalf("updated protocol = %q", updated.Protocol)
	}
}
