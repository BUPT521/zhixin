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
		for _, method := range []string{"GET", "HEAD"} {
			resp := h.do(method, "/v1/llm/speech", credential, nil, nil)
			resp.Body.Close()
			if resp.StatusCode != want {
				t.Fatalf("%s speech HTTP %d, want %d", method, resp.StatusCode, want)
			}
		}
	}
}

func TestSpeechAvailability(t *testing.T) {
	h := newHarness(t, map[string]string{"ZHIXIN_SPEECH_API_KEY": "test-key"})
	token, user := h.seedAccount("voice@example.org", false)
	for _, want := range []int{http.StatusForbidden, http.StatusNoContent} {
		if want == http.StatusNoContent {
			h.markContactVerified(user)
		}
		resp := h.do("HEAD", "/v1/llm/speech", token, nil, nil)
		resp.Body.Close()
		if resp.StatusCode != want {
			t.Fatalf("speech availability HTTP %d, want %d", resp.StatusCode, want)
		}
	}
}
