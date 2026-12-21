package httpx

import (
	"net/http/httptest"
	"strings"
	"testing"
)

func TestDecodeJSONBodyBoundaries(t *testing.T) {
	for _, tc := range []struct {
		body   string
		limit  int64
		status int
	}{
		{"null", 4, 400},
		{"{} ", 2, 413},
		{"{} ", 3, 200},
		{"{}{}", 4, 400},
		{"{}", 2, 200},
		{`{"extra":1}`, 20, 400},
	} {
		w := httptest.NewRecorder()
		r := httptest.NewRequest("POST", "/", strings.NewReader(tc.body))
		var dst struct{}
		ok := DecodeJSON(w, r, tc.limit, &dst)
		if ok != (tc.status == 200) || w.Code != tc.status {
			t.Errorf("body %q limit %d: ok=%v status=%d, want %d", tc.body, tc.limit, ok, w.Code, tc.status)
		}
	}
}
