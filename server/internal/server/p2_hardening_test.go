package server

import (
	"bytes"
	"net/http"
	"testing"
)

// TestRegisterGlobalBudget 核对注册的实例级上限：桶用完之后即使换邮箱也回 429，
// 且被挡下的请求没有写入账号（用它登录得到凭据错误，而不是登录成功）。
func TestRegisterGlobalBudget(t *testing.T) {
	h := newHarness(t, map[string]string{
		"ZHIXIN_REGISTER_GLOBAL_RATE":  "0.0001",
		"ZHIXIN_REGISTER_GLOBAL_BURST": "2",
	})
	email := func(i int) string { return "reg" + string(rune('a'+i)) + "@b.cn" }
	credentials := func(i int) map[string]string {
		return map[string]string{
			"identifier": email(i), "password": "password1", "code": h.mail.codeFor(t, email(i)),
		}
	}
	for i := 0; i < 2; i++ {
		// 发注册验证码不占实例级名额，占名额的是写账号那一步。
		h.requestRegisterCode(email(i))
		if code := h.json("POST", "/v1/auth/register", "", credentials(i), nil); code != http.StatusCreated {
			t.Fatalf("桶容量 2 之内第 %d 个注册应成功，得到 %d", i+1, code)
		}
	}
	h.requestRegisterCode(email(2))
	resp := h.do("POST", "/v1/auth/register", "", bytes.NewReader(mustJSON(t, credentials(2))),
		map[string]string{"Content-Type": "application/json"})
	if resp.StatusCode != http.StatusTooManyRequests {
		t.Fatalf("超出实例级上限应回 429，得到 %d", resp.StatusCode)
	}
	if got := resp.Header.Get("Retry-After"); got == "" {
		t.Fatal("429 应带 Retry-After")
	}
	// 被挡下的注册不应留下账号：登录得到凭据错误，而不是登录成功。
	if code := h.json("POST", "/v1/auth/login", "", map[string]string{"identifier": email(2), "password": "password1"}, nil); code != http.StatusUnauthorized {
		t.Fatalf("被限流的注册不应写入账号，登录得到 %d", code)
	}
}
