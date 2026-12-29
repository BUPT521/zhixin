package llmproxy

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/url"
	"reflect"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
)

func TestResponsesAcceptAppHistory(t *testing.T) {
	// Mirrors app/lib/ai/llm_protocol.dart _items, including a previous tool exchange.
	const input = `[
		{"type":"message","role":"user","content":[
			{"type":"input_text","text":"Explain"},
			{"type":"input_image","image_url":"data:image/jpeg;base64,/9j/2Q=="}
		]},
		{"type":"message","role":"assistant","content":"Looking up the page"},
		{"type":"function_call","name":"search","call_id":"call-1","arguments":"{\"query\":\"page\"}"},
		{"type":"function_call_output","call_id":"call-1","output":"{\"result\":\"page 1\"}"}
	]`
	fields := map[string]json.RawMessage{"input": json.RawMessage(input)}
	var want, got any
	if !normalizeChatInput(fields) || json.Unmarshal([]byte(input), &want) != nil ||
		json.Unmarshal(fields["input"], &got) != nil || !reflect.DeepEqual(got, want) {
		t.Fatal("app history was rejected or altered")
	}
}

func TestProviderRejectionOmitsUntrustedBody(t *testing.T) {
	p := newChatUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "private-content-sentinel", http.StatusBadRequest)
	}, nil, &stubPDFQuota{})
	var logs bytes.Buffer
	p.log = slog.New(slog.NewJSONHandler(&logs, nil))
	response := callResponses(t.Context(), p, `{"model":"chat","input":[]}`, RequestOptions{})
	if response.Code != 400 || !strings.Contains(logs.String(), "模型来源拒绝") || strings.Contains(logs.String()+response.Body.String(), "private-content-sentinel") {
		t.Fatalf("status=%d logs=%s", response.Code, logs.String())
	}
	p.UpdatePDF(config.LLMConfig{PDFParserProvider: "http", PDFParserURL: "https://username:password@example.com/private-path?other-secret=hidden"})
	if strings.Contains(logs.String(), "private-path") || strings.Contains(logs.String(), "password") || strings.Contains(logs.String(), "other-secret") {
		t.Fatal("logged PDF parser credentials")
	}
}

func TestHostedOCRResultOrigin(t *testing.T) {
	p := newPaddleOCRHostedParser("test", nil, 0)
	for raw, ok := range map[string]bool{
		"https://ocr.bcebos.com/result?signature=opaque": true,
		"http://ocr.bcebos.com/result":                   false,
		"https://ocr.bcebos.com.example.org/result":      false,
		"https://account@ocr.bcebos.com/result":          false,
		"https://ocr.bcebos.com:8443/result":             false,
		"https://127.0.0.1/result":                       false,
	} {
		u, err := url.Parse(raw)
		if err != nil {
			t.Fatal(err)
		}
		if p.allowResultURL(u) != ok {
			t.Errorf("unexpected URL classification %q", raw)
		}
	}
}

func TestEmbeddingsKeepResponseBudgetThroughWrite(t *testing.T) {
	p := newEmbedUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {
		io.WriteString(w, `{"data":[{"index":0,"embedding":[1,2]}],"usage":{"prompt_tokens":3,"total_tokens":3}}`)
	}, ProviderProtocolOpenAI, 2, 1, 1<<20, &stubPDFQuota{})
	p.mem = newByteBudget(3 << 20)
	req := httptest.NewRequest(http.MethodPost, "/v1/llm/embeddings", strings.NewReader(`{"model":"emb","purpose":"query","input":"hi"}`))
	req = req.WithContext(auth.WithPrincipal(req.Context(), auth.Principal{UserID: "u1"}))
	w := &budgetWriter{header: http.Header{}, mem: p.mem}
	p.Embeddings(w, req, api.PostV1LlmEmbeddingsParams{XZhixinWorkload: "query"})
	if w.status != 200 || w.used < p.embedBytes() || p.mem.inUse() != 0 {
		t.Fatalf("status=%d held=%d after=%d", w.status, w.used, p.mem.inUse())
	}
}

func TestPDFCacheAndNewResultsShareByteLimit(t *testing.T) {
	data := []byte("%PDF-test")
	hash := fmt.Sprintf("%x", sha256.Sum256(data))
	cache := &pdfPartialFailCache{pdfFakeBlobs: &pdfFakeBlobs{files: map[string][]byte{hash: data}}, cached: map[int]CachedPDFPage{2: {Number: 2, Content: strings.Repeat("x", paddleOCRMaxResultBytes-1)}}}
	p := newPDFTestProxy(config.LLMConfig{MicroYuanPerPoint: 10000, PDFParserProfile: "v1"}, &pdfFakeQuota{limit: 100000}, cache, nil, &pdfSpanParser{})
	rec := callParsePDF(p, api.PdfParseRequest{Sha256: hash, PageFrom: 1, PageTo: 2}, map[string]string{"X-Zhixin-PDF-Reuse": "1"})
	if rec.Code != http.StatusRequestEntityTooLarge || len(cache.saved) != 0 {
		t.Fatalf("status=%d saved=%d", rec.Code, len(cache.saved))
	}
}

type brokenResponseWriter struct{ *httptest.ResponseRecorder }

func (brokenResponseWriter) Write(p []byte) (int, error) { return 0, io.ErrClosedPipe }

func TestEmbeddingReleasesChargeOnDownstreamWriteFailure(t *testing.T) {
	quota := &stubPDFQuota{}
	p := newEmbedUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {
		io.WriteString(w, `{"data":[{"index":0,"embedding":[1,2]}],"usage":{"prompt_tokens":3,"total_tokens":3}}`)
	}, ProviderProtocolOpenAI, 2, 1, 1<<20, quota)
	req := httptest.NewRequest(http.MethodPost, "/v1/llm/embeddings", strings.NewReader(`{"model":"emb","purpose":"query","input":"hi"}`))
	req = req.WithContext(auth.WithPrincipal(req.Context(), auth.Principal{UserID: "u1"}))
	w := brokenResponseWriter{httptest.NewRecorder()}
	p.Embeddings(w, req, api.PostV1LlmEmbeddingsParams{XZhixinWorkload: "query"})
	if w.Code != 200 || quota.settled != 0 {
		t.Fatalf("status=%d charged=%d", w.Code, quota.settled)
	}
}
