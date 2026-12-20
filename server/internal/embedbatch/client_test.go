package embedbatch

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
)

func decodeJSONLine(t *testing.T, line []byte) map[string]any {
	t.Helper()
	var out map[string]any
	if err := json.Unmarshal(line, &out); err != nil {
		t.Fatalf("decode line %q: %v", line, err)
	}
	return out
}

func TestBuildJSONLContract(t *testing.T) {
	inputs := []string{"第一段\n带换行", `第二段带 "引号"`}
	data, ids, err := BuildJSONL(inputs, DefaultModel, DefaultDimensions)
	if err != nil {
		t.Fatalf("BuildJSONL: %v", err)
	}
	if len(ids) != 2 || ids[0] != "zhixin-000001" || ids[1] != "zhixin-000002" {
		t.Fatalf("ids = %#v", ids)
	}
	lines := bytes.Split(bytes.TrimSuffix(data, []byte("\n")), []byte("\n"))
	if len(lines) != len(inputs) {
		t.Fatalf("got %d JSONL lines, want %d", len(lines), len(inputs))
	}
	for i, line := range lines {
		root := decodeJSONLine(t, line)
		if root["custom_id"] != ids[i] || root["method"] != "POST" || root["url"] != EmbeddingsEndpoint {
			t.Fatalf("line %d root = %#v", i+1, root)
		}
		body, ok := root["body"].(map[string]any)
		if !ok {
			t.Fatalf("line %d has no body object", i+1)
		}
		if body["model"] != DefaultModel || body["input"] != inputs[i] ||
			body["dimensions"] != float64(DefaultDimensions) || body["encoding_format"] != "float" {
			t.Fatalf("line %d body = %#v", i+1, body)
		}
		if _, exists := body["purpose"]; exists {
			t.Fatal("batch request must not forward the native purpose field")
		}
		if strings.Contains(string(line), `"purpose"`) {
			t.Fatal("batch request carries a purpose field at an unexpected level")
		}
	}
}

func TestBuildJSONLRejectsInvalidInput(t *testing.T) {
	if _, _, err := BuildJSONL(nil, DefaultModel, 1024); err == nil {
		t.Fatal("empty input accepted")
	}
	if _, _, err := BuildJSONL([]string{""}, DefaultModel, 1024); err == nil {
		t.Fatal("empty text accepted")
	}
	if _, _, err := BuildJSONL([]string{"x"}, "  ", 1024); err == nil {
		t.Fatal("empty model accepted")
	}
	if _, _, err := BuildJSONL([]string{"x"}, DefaultModel, -1); err == nil {
		t.Fatal("negative dimensions accepted")
	}
	tooMany := make([]string, MaxRequests+1)
	for i := range tooMany {
		tooMany[i] = "x"
	}
	if _, _, err := BuildJSONL(tooMany, DefaultModel, 1024); err == nil {
		t.Fatal("request over provider limit accepted")
	}
	if _, _, err := BuildJSONL([]string{strings.Repeat("x", MaxLineBytes)}, DefaultModel, 1024); err == nil {
		t.Fatal("line over provider limit accepted")
	}
}

func TestNewClientValidation(t *testing.T) {
	for _, tc := range []struct {
		name, base, key string
		ok              bool
	}{
		{"https", "https://dashscope.aliyuncs.com/compatible-mode/v1/", "sk-key", true},
		{"loopback http", "http://127.0.0.1:1234/compatible-mode/v1", "sk-key", true},
		{"localhost http", "http://localhost:1234/v1", "sk-key", true},
		{"public http", "http://dashscope.aliyuncs.com/compatible-mode/v1", "sk-key", false},
		{"empty key", "https://example.com/v1", "  ", false},
		{"no path", "https://example.com", "sk-key", false},
		{"query", "https://example.com/v1?key=x", "sk-key", false},
		{"userinfo", "https://user:pass@example.com/v1", "sk-key", false},
		{"relative", "/compatible-mode/v1", "sk-key", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			client, err := NewClient(tc.base, tc.key, nil)
			if tc.ok && err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			if !tc.ok && err == nil {
				t.Fatal("expected validation error")
			}
			if tc.ok && strings.HasSuffix(client.baseURL, "/") {
				t.Fatalf("base URL retains a trailing slash: %q", client.baseURL)
			}
			if tc.name == "public http" && err != nil && strings.Contains(err.Error(), tc.key) {
				t.Fatal("validation error contains the API key")
			}
		})
	}
}

type fakeProvider struct {
	t            *testing.T
	apiKey       string
	input        []byte
	uploaded     bool
	created      bool
	retrieves    atomic.Int32
	failRetrieve bool
}

func (f *fakeProvider) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	f.t.Helper()
	if r.Header.Get("Authorization") != "Bearer "+f.apiKey {
		w.WriteHeader(http.StatusUnauthorized)
		_, _ = io.WriteString(w, `{"error":{"code":"InvalidApiKey","message":"Invalid API-key provided."}}`)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	switch {
	case r.Method == http.MethodPost && r.URL.Path == "/compatible-mode/v1/files":
		if err := r.ParseMultipartForm(8 << 20); err != nil {
			f.t.Errorf("parse multipart: %v", err)
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		if r.FormValue("purpose") != "batch" {
			f.t.Errorf("purpose = %q", r.FormValue("purpose"))
		}
		file, _, err := r.FormFile("file")
		if err != nil {
			f.t.Errorf("form file: %v", err)
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		got, _ := io.ReadAll(file)
		_ = file.Close()
		if !bytes.Equal(got, f.input) {
			f.t.Error("uploaded JSONL differs from input")
		}
		f.uploaded = true
		_, _ = io.WriteString(w, `{"id":"file-batch-input1","object":"file","bytes":`+fmt.Sprint(len(got))+`,"purpose":"batch"}`)
	case r.Method == http.MethodPost && r.URL.Path == "/compatible-mode/v1/batches":
		if f.failRetrieve {
			w.WriteHeader(http.StatusBadRequest)
			_, _ = io.WriteString(w, `{"error":{"code":"BadRequest","message":"bad create"}}`)
			return
		}
		var body struct {
			InputFileID      string            `json:"input_file_id"`
			Endpoint         string            `json:"endpoint"`
			CompletionWindow string            `json:"completion_window"`
			Metadata         map[string]string `json:"metadata"`
		}
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			f.t.Errorf("decode create: %v", err)
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		if body.InputFileID != "file-batch-input1" || body.Endpoint != "/v1/embeddings" ||
			body.CompletionWindow != "24h" || body.Metadata["ds_name"] != "test-probe" {
			f.t.Errorf("create body = %+v", body)
		}
		f.created = true
		_, _ = io.WriteString(w, `{"id":"batch_abc","object":"batch","endpoint":"/v1/embeddings","input_file_id":"file-batch-input1","completion_window":"24h","status":"validating","request_counts":{"total":0,"completed":0,"failed":0}}`)
	case r.Method == http.MethodGet && r.URL.Path == "/compatible-mode/v1/batches/batch_abc":
		if f.retrieves.Add(1) == 1 {
			_, _ = io.WriteString(w, `{"id":"batch_abc","object":"batch","status":"in_progress","request_counts":{"total":2,"completed":0,"failed":0}}`)
			return
		}
		_, _ = io.WriteString(w, `{"id":"batch_abc","object":"batch","status":"completed","output_file_id":"file-batch_output1","request_counts":{"total":2,"completed":2,"failed":0}}`)
	case r.Method == http.MethodGet && r.URL.Path == "/compatible-mode/v1/files/file-batch_output1/content":
		if !f.uploaded || !f.created {
			f.t.Error("output downloaded before upload/create")
		}
		w.Header().Set("Content-Type", "application/jsonl")
		_, _ = w.Write(fakeOutput())
	case r.Method == http.MethodPost && r.URL.Path == "/compatible-mode/v1/batches/batch_abc/cancel":
		_, _ = io.WriteString(w, `{"id":"batch_abc","object":"batch","status":"cancelling"}`)
	default:
		f.t.Errorf("unexpected request %s %s", r.Method, r.URL.Path)
		w.WriteHeader(http.StatusNotFound)
	}
}

func fakeOutput() []byte {
	return []byte(strings.Join([]string{
		`{"id":"r2","custom_id":"zhixin-000002","response":{"status_code":200,"request_id":"req2","body":{"object":"list","data":[{"object":"embedding","index":0,"embedding":[0,1,0,0]}],"usage":{"prompt_tokens":4,"total_tokens":4}}},"error":null}`,
		`{"id":"r1","custom_id":"zhixin-000001","response":{"status_code":200,"request_id":"req1","body":{"object":"list","data":[{"object":"embedding","index":0,"embedding":[1,0,0,0]}],"usage":{"prompt_tokens":2,"total_tokens":2}}},"error":null}`,
	}, "\n") + "\n")
}

func TestBatchClientFullFlow(t *testing.T) {
	inputs := []string{"alpha", "beta"}
	jsonl, ids, err := BuildJSONL(inputs, DefaultModel, 4)
	if err != nil {
		t.Fatal(err)
	}
	if len(ids) != 2 {
		t.Fatalf("ids = %v", ids)
	}
	fake := &fakeProvider{t: t, apiKey: "sk-test-secret", input: jsonl}
	server := httptest.NewServer(fake)
	defer server.Close()
	client, err := NewClient(server.URL+"/compatible-mode/v1/", fake.apiKey, server.Client())
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	file, err := client.UploadFile(ctx, "probe.jsonl", jsonl)
	if err != nil {
		t.Fatalf("UploadFile: %v", err)
	}
	if file.ID != "file-batch-input1" {
		t.Fatalf("upload id = %q", file.ID)
	}
	batch, err := client.CreateBatch(ctx, file.ID, "test-probe")
	if err != nil {
		t.Fatalf("CreateBatch: %v", err)
	}
	if batch.ID != "batch_abc" || batch.Terminal() {
		t.Fatalf("created batch = %+v", batch)
	}
	first, err := client.RetrieveBatch(ctx, batch.ID)
	if err != nil || first.Status != "in_progress" || first.Terminal() {
		t.Fatalf("first retrieve = %+v, %v", first, err)
	}
	second, err := client.RetrieveBatch(ctx, batch.ID)
	if err != nil || second.Status != "completed" || !second.Terminal() || second.OutputFileID == "" {
		t.Fatalf("second retrieve = %+v, %v", second, err)
	}
	output, err := client.DownloadFile(ctx, second.OutputFileID, 4096)
	if err != nil {
		t.Fatalf("DownloadFile: %v", err)
	}
	report, err := ParseOutput(output, ids, 4)
	if err != nil {
		t.Fatalf("ParseOutput: %v", err)
	}
	if len(report.Embeddings) != 2 || len(report.Failures) != 0 || len(report.Missing) != 0 {
		t.Fatalf("report = %+v", report)
	}
	if report.Embeddings[0].CustomID != ids[0] || report.Embeddings[0].Vector[0] != 1 ||
		report.Embeddings[1].CustomID != ids[1] || report.Embeddings[1].Vector[1] != 1 {
		t.Fatalf("results not matched to input order: %+v", report.Embeddings)
	}
	if report.PromptTokens != 6 || report.TotalTokens != 6 {
		t.Fatalf("token totals = %d/%d", report.PromptTokens, report.TotalTokens)
	}
	cancelled, err := client.CancelBatch(ctx, batch.ID)
	if err != nil || cancelled.Status != "cancelling" {
		t.Fatalf("CancelBatch = %+v, %v", cancelled, err)
	}
}

func TestBatchClientErrorsAndLimits(t *testing.T) {
	var calls atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		w.Header().Set("Content-Type", "application/json")
		if strings.HasSuffix(r.URL.Path, "/batches/embedding-limit") {
			w.WriteHeader(http.StatusUnauthorized)
			_, _ = io.WriteString(w, `{"error":{"code":"InvalidApiKey","message":"bad credential"}}`)
			return
		}
		if strings.HasSuffix(r.URL.Path, "/files/big/content") {
			_, _ = io.WriteString(w, "0123456789")
			return
		}
		w.WriteHeader(http.StatusTeapot)
		_, _ = io.WriteString(w, `not json`)
	}))
	defer server.Close()
	client, err := NewClient(server.URL+"/v1", "sk-do-not-leak", server.Client())
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	if _, err := client.UploadFile(ctx, "x", nil); err == nil || calls.Load() != 0 {
		t.Fatalf("empty upload made a request or returned no error: %v", err)
	}
	if _, err := client.CreateBatch(ctx, "", ""); err == nil || calls.Load() != 0 {
		t.Fatal("empty input file id accepted")
	}
	if _, err := client.CreateBatch(ctx, "file", strings.Repeat("名", 101)); err == nil || calls.Load() != 0 {
		t.Fatal("overlong task name accepted")
	}
	if _, err := client.RetrieveBatch(ctx, ""); err == nil || calls.Load() != 0 {
		t.Fatal("empty batch id accepted")
	}
	if _, err := client.CancelBatch(ctx, ""); err == nil || calls.Load() != 0 {
		t.Fatal("empty cancel id accepted")
	}
	if _, err := client.DownloadFile(ctx, "", 10); err == nil || calls.Load() != 0 {
		t.Fatal("empty file id accepted")
	}
	_, err = client.RetrieveBatch(ctx, "embedding-limit")
	var apiErr *APIError
	if !errors.As(err, &apiErr) || apiErr.Status != http.StatusUnauthorized ||
		apiErr.Code != "InvalidApiKey" || apiErr.Message != "bad credential" {
		t.Fatalf("API error = %#v, %v", apiErr, err)
	}
	if strings.Contains(err.Error(), "sk-do-not-leak") {
		t.Fatal("API error leaked the key")
	}
	got, err := client.DownloadFile(ctx, "big", 4)
	if err == nil || got != nil || !strings.Contains(err.Error(), "exceeds") {
		t.Fatalf("oversize download = %q, %v", got, err)
	}
	_, err = client.RetrieveBatch(ctx, "other")
	if !errors.As(err, &apiErr) || apiErr.Status != http.StatusTeapot || apiErr.Message == "" {
		t.Fatalf("non-JSON API failure = %v", err)
	}
}

func TestSyncEmbeddingsAndCosine(t *testing.T) {
	var calls atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		if r.Method != http.MethodPost || r.URL.Path != "/compatible-mode/v1/embeddings" {
			t.Errorf("unexpected %s %s", r.Method, r.URL.Path)
			w.WriteHeader(http.StatusNotFound)
			return
		}
		if r.Header.Get("Authorization") != "Bearer sk-sync" {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		var body struct {
			Model          string   `json:"model"`
			Input          []string `json:"input"`
			Dimensions     int      `json:"dimensions"`
			EncodingFormat string   `json:"encoding_format"`
		}
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			t.Errorf("decode sync request: %v", err)
		}
		if body.Model != DefaultModel || len(body.Input) != 2 || body.Dimensions != 2 || body.EncodingFormat != "float" {
			t.Errorf("sync body = %+v", body)
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"object":"list","data":[{"object":"embedding","index":1,"embedding":[0,1]},{"object":"embedding","index":0,"embedding":[1,0]}],"model":"qwen3.7-text-embedding-flash","usage":{"prompt_tokens":3,"total_tokens":3}}`)
	}))
	defer server.Close()
	client, err := NewClient(server.URL+"/compatible-mode/v1", "sk-sync", server.Client())
	if err != nil {
		t.Fatal(err)
	}
	result, err := client.SyncEmbeddings(context.Background(), DefaultModel, 2, []string{"a", "b"})
	if err != nil {
		t.Fatalf("SyncEmbeddings: %v", err)
	}
	if len(result.Vectors) != 2 || result.Vectors[0][0] != 1 || result.Vectors[1][1] != 1 || result.TotalTokens != 3 {
		t.Fatalf("sync result = %+v", result)
	}
	if calls.Load() != 1 {
		t.Fatalf("calls = %d", calls.Load())
	}
	cos, err := Cosine(result.Vectors[0], result.Vectors[1])
	if err != nil || cos != 0 {
		t.Fatalf("orthogonal cosine = %v, %v", cos, err)
	}
	cos, err = Cosine(result.Vectors[0], result.Vectors[0])
	if err != nil || cos != 1 {
		t.Fatalf("self cosine = %v, %v", cos, err)
	}
	if _, err := Cosine([]float32{1}, []float32{1, 2}); err == nil {
		t.Fatal("different dimensions accepted")
	}
	if _, err := Cosine([]float32{0, 0}, []float32{1, 0}); err == nil {
		t.Fatal("zero vector accepted")
	}
	before := calls.Load()
	if _, err := client.SyncEmbeddings(context.Background(), DefaultModel, 2, make([]string, 21)); err == nil || calls.Load() != before {
		t.Fatal("sync comparison over 20 inputs should fail before network")
	}
}
