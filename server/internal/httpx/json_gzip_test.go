package httpx

import (
	"bytes"
	"compress/gzip"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"testing/iotest"
)

func TestDecodeGzipJSON(t *testing.T) {
	pack := func(s string, comment ...string) []byte {
		var b bytes.Buffer
		z := gzip.NewWriter(&b)
		z.Comment = strings.Join(comment, "")
		if _, err := z.Write([]byte(s)); err != nil {
			t.Fatal(err)
		}
		if err := z.Close(); err != nil {
			t.Fatal(err)
		}
		return b.Bytes()
	}
	exact := pack("{}" + strings.Repeat(" ", 126))
	corrupt := bytes.Clone(exact)
	corrupt[len(corrupt)-8] ^= 1
	for _, tc := range []struct {
		name, encoding string
		data           []byte
		status         int
	}{
		{"exact", "GZip", exact, 200},
		{"identity", "identity", []byte("{}"), 200},
		{"overflow", "gzip", pack("{}" + strings.Repeat(" ", 127)), 413},
		{"expansion", "gzip", pack(`{"k":"` + strings.Repeat("a", 65536) + `"}`), 413},
		{"wire", "gzip", pack("{}", strings.Repeat("a", 150)), 413},
		{"trailing", "gzip", append(bytes.Clone(exact), 1), 400},
		{"truncated", "gzip", exact[:len(exact)-1], 400},
		{"checksum", "gzip", corrupt, 400},
		{"multiple", "gzip", append(bytes.Clone(exact), pack("")...), 400},
		{"invalid", "gzip", []byte("{}"), 400},
		{"stacked", "gzip, gzip", exact, 400},
		{"unsupported", "br", []byte("{}"), 400},
		{"extra", "gzip", pack("{}{}"), 400},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r := httptest.NewRequest("POST", "/", bytes.NewReader(tc.data))
			r.Pattern = "POST /v2/sync/rebaseline/{session_id}/chunk"
			r.Header.Set("Content-Encoding", tc.encoding)
			w := httptest.NewRecorder()
			var dst map[string]string
			if ok := DecodeGzipJSON(w, r, 128, &dst); ok != (tc.status == 200) || w.Code != tc.status {
				t.Fatalf("ok=%v status=%d %s", ok, w.Code, w.Body.String())
			}
			if tc.status == 413 {
				p := decodeProblem(t, w)
				if p.Code != CodePayloadTooLarge || p.Extra == nil || (*p.Extra)["resource"] != "sync" {
					t.Fatalf("missing sync size error: %s", w.Body.String())
				}
			}
		})
	}
}

func TestSyncJSONReadDeadline(t *testing.T) {
	for _, encoding := range []string{"identity", "gzip"} {
		t.Run(encoding, func(t *testing.T) {
			var body bytes.Buffer
			if encoding == "gzip" {
				z := gzip.NewWriter(&body)
				if _, err := z.Write([]byte("{}")); err != nil {
					t.Fatal(err)
				}
				if err := z.Close(); err != nil {
					t.Fatal(err)
				}
			} else {
				body.WriteString(`{"rows":[`)
			}
			// 普通 JSON 在正文中途超时，gzip 在核对压缩流尾部时超时。
			r := httptest.NewRequest("POST", "/v2/sync/push", io.MultiReader(&body, iotest.ErrReader(os.ErrDeadlineExceeded)))
			r.Header.Set("Content-Encoding", encoding)
			w := httptest.NewRecorder()
			var dst map[string]any
			if DecodeGzipJSON(w, r, 1024, &dst) {
				t.Fatal("accepted a timed-out request")
			}
			if p := decodeProblem(t, w); w.Code != http.StatusRequestTimeout || p.Code != CodeUnavailable {
				t.Fatalf("read timeout: %d %+v", w.Code, p)
			}
		})
	}
}

func TestOtherJSONLimitsDoNotReportSync(t *testing.T) {
	for _, pattern := range []string{"POST /v1/blobs/uploads", "POST /v1/feedback"} {
		r := httptest.NewRequest("POST", "/", strings.NewReader(`{"value":"too long"}`))
		r.Pattern = pattern
		w := httptest.NewRecorder()
		var dst map[string]string
		if DecodeJSON(w, r, 8, &dst) || w.Code != 413 || decodeProblem(t, w).Extra != nil {
			t.Fatalf("%s: %d %s", pattern, w.Code, w.Body.String())
		}
	}
}
