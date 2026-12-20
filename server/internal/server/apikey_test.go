package server

import (
	"fmt"
	"net/http"
	"testing"
)

// issueKey 签发一把模型代理密钥，返回编号与明文。
func issueKey(t *testing.T, h *harness, token, name string) (id, key string) {
	t.Helper()
	var created struct {
		ID  string `json:"id"`
		Key string `json:"key"`
	}
	if code := h.json("POST", "/v1/me/api-keys", token,
		map[string]string{"name": name, "password": "password1"}, &created); code != http.StatusCreated {
		t.Fatalf("create key %s: %d", name, code)
	}
	if created.ID == "" || created.Key == "" {
		t.Fatalf("签发结果不完整：%+v", created)
	}
	return created.ID, created.Key
}

// TestAPIKeyScopeRevocation 核对两扇门的凭据边界（ADR-0063、ADR-0156 决定 3）：
// 开放门 /v1/open/* 只接受模型代理密钥，应用门 /v1/llm/* 与云端 PDF 精细解析
// 只接受访问令牌；撤销之后密钥立刻失效，删号时随账号一起消失。
func TestAPIKeyScopeRevocation(t *testing.T) {
	provider, _ := fakeProvider(t)
	h := newHarness(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken})
	h.configureModel(provider.URL+"/v1", "zhixin-chat")
	token, userID := h.seedAccount("apikey@b.cn", false)
	chat := map[string]any{"model": "zhixin-chat", "input": []any{}}

	firstID, key := issueKey(t, h, token, "脚本")

	// 开放门的元数据接口只读模型列表，不要求登录方式已验证。
	if code := h.json("GET", "/v1/open/models", key, nil, nil); code != http.StatusOK {
		t.Fatalf("models with key: %d", code)
	}
	// 反向越权：访问令牌调用开放门返回 key_required。
	var denied problem
	if code := h.json("POST", "/v1/open/responses", token, chat, &denied); code != http.StatusForbidden {
		t.Fatalf("访问令牌调用开放门应回 403，得到 %d", code)
	}
	if denied.Code != "key_required" {
		t.Fatalf("错误码应为 key_required，得到 %+v", denied)
	}
	// 应用门与云端 PDF 解析不接受密钥。
	for _, call := range []struct {
		method, path string
		body         any
	}{
		{"GET", "/v1/llm/models", nil},
		{"POST", "/v1/llm/responses", chat},
		{"POST", "/v1/materials/pdf/parse", map[string]any{"sha256": fmt.Sprintf("%064d", 0), "page_from": 1, "page_to": 1}},
	} {
		var scoped problem
		if code := h.json(call.method, call.path, key, call.body, &scoped); code != http.StatusForbidden {
			t.Fatalf("%s %s with key: %d", call.method, call.path, code)
		}
		if scoped.Code != "key_scope_denied" {
			t.Fatalf("%s %s 的错误码应为 key_scope_denied，得到 %+v", call.method, call.path, scoped)
		}
	}

	// 账号没有确认过登录方式时，开放门与账号共用同一道验证门槛。
	if code := h.json("POST", "/v1/open/responses", key, chat, &denied); code != http.StatusForbidden {
		t.Fatalf("未验证账号用密钥聊天应回 403，得到 %d", code)
	}
	if denied.Code != "contact_unverified" {
		t.Fatalf("错误码应为 contact_unverified，得到 %+v", denied)
	}
	h.markContactVerified(userID)

	// 撤销之后立刻不能再用，重复撤销按找不到处理。
	if code := h.json("DELETE", "/v1/me/api-keys/"+firstID, token, nil, nil); code != http.StatusNoContent {
		t.Fatalf("revoke: %d", code)
	}
	if code := h.json("GET", "/v1/open/models", key, nil, nil); code != http.StatusUnauthorized {
		t.Fatalf("撤销之后应回 401，得到 %d", code)
	}
	if code := h.json("DELETE", "/v1/me/api-keys/"+firstID, token, nil, nil); code != http.StatusNotFound {
		t.Fatalf("重复撤销应回 404，得到 %d", code)
	}

	// 撤销全部：两把一起失效，密钥自己不能调用这个接口。
	_, first := issueKey(t, h, token, "甲")
	_, second := issueKey(t, h, token, "乙")
	if code := h.json("DELETE", "/v1/me/api-keys", first, nil, nil); code != http.StatusForbidden {
		t.Fatalf("密钥调用撤销全部应回 403，得到 %d", code)
	}
	if code := h.json("DELETE", "/v1/me/api-keys", token, nil, nil); code != http.StatusNoContent {
		t.Fatalf("撤销全部：%d", code)
	}
	for _, item := range []string{first, second} {
		if code := h.json("GET", "/v1/open/models", item, nil, nil); code != http.StatusUnauthorized {
			t.Fatalf("撤销全部之后密钥应失效，得到 %d", code)
		}
	}

	// 删号之后密钥随账号一起消失。
	_, third := issueKey(t, h, token, "第三把")
	if code := h.json("DELETE", "/v1/me", token, map[string]string{"password": "password1"}, nil); code != http.StatusNoContent {
		t.Fatalf("delete account: %d", code)
	}
	if code := h.json("GET", "/v1/open/models", third, nil, nil); code != http.StatusUnauthorized {
		t.Fatalf("删号之后密钥应失效，得到 %d", code)
	}
}
