package httpx

import (
	"bytes"
	"compress/gzip"
	"net/http/httptest"
	"strings"
	"testing"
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
			r.Header.Set("Content-Encoding", tc.encoding)
			w := httptest.NewRecorder()
			var dst map[string]string
			if ok := DecodeGzipJSON(w, r, 128, &dst); ok != (tc.status == 200) || w.Code != tc.status {
				t.Fatalf("ok=%v status=%d %s", ok, w.Code, w.Body.String())
			}
		})
	}
}
