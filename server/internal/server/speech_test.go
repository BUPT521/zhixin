package server

import (
	"net/http"
	"testing"
)

func TestSpeechRequiresSessionAndServerKey(t *testing.T) {
	h := newHarness(t, nil)
	token, user := h.register("speech@b.cn")
	h.markContactVerified(user)
	for credential, want := range map[string]int{"": http.StatusUnauthorized, token: http.StatusServiceUnavailable} {
		resp := h.do("GET", "/v1/llm/speech", credential, nil, nil)
		resp.Body.Close()
		if resp.StatusCode != want {
			t.Fatalf("speech HTTP %d, want %d", resp.StatusCode, want)
		}
	}
}
