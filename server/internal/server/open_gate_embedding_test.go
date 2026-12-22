package server

import (
	"net/http"
	"testing"
)

// TestOpenGateEmbeddingsRoute 核对开放门的嵌入转发：配置一个嵌入模型之后，用
// 模型代理密钥可以按 OpenAI 形状取到向量，购买积分放行；访问令牌调用同一路由
// 回 403 key_required（ADR-0156 决定 3）。
func TestOpenGateEmbeddingsRoute(t *testing.T) {
	provider, _ := fakeProvider(t)
	h := newPaidOpenHarness(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken})
	if code := h.json("POST", "/admin/v1/providers", testAdminToken, map[string]any{
		"id": "up", "base_url": provider.URL + "/v1", "api_key": "test-key",
	}, nil); code != http.StatusCreated {
		t.Fatalf("post provider: %d", code)
	}
	if code := h.json("POST", "/admin/v1/models", testAdminToken, map[string]any{
		"name": "zhixin-embed", "kind": "embedding", "dimensions": 3,
		"routes": []map[string]any{{
			"provider_id": "up", "upstream_model": "text-embedding-v4",
			"max_batch": 10, "weight": 1, "input_price": 2500000,
		}},
	}, nil); code != http.StatusCreated {
		t.Fatalf("post embedding model: %d", code)
	}

	token, _ := h.seedAccount("open-embed@b.cn", true)
	_, key := issueKey(t, h, token, "脚本")

	body := map[string]any{
		"model": "zhixin-embed", "input": []string{"第一段", "第二段"}, "purpose": "document",
	}
	var out struct {
		Model string `json:"model"`
		Data  []struct {
			Embedding []float64 `json:"embedding"`
		} `json:"data"`
	}
	if code := h.json("POST", "/v1/open/embeddings", key, body, &out); code != http.StatusOK {
		t.Fatalf("open embeddings: %d", code)
	}
	if out.Model != "zhixin-embed" || len(out.Data) != 2 || len(out.Data[0].Embedding) != 3 {
		t.Fatalf("开放门嵌入结果不对：%+v", out)
	}

	// 访问令牌不能走开放门。
	var p problem
	if code := h.json("POST", "/v1/open/embeddings", token, body, &p); code != http.StatusForbidden ||
		p.Code != "key_required" {
		t.Fatalf("访问令牌调用开放门应回 403 key_required，得到 %d %+v", code, p)
	}
}
