package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
)

func TestDryRunReadsNoKeyAndWritesNoState(t *testing.T) {
	dir := t.TempDir()
	state := filepath.Join(dir, "probe.json")
	var stdout, stderr bytes.Buffer
	code := run([]string{"-dry-run", "-state", state}, func(name string) string {
		t.Fatalf("dry-run read environment variable %q", name)
		return ""
	}, &stdout, &stderr)
	if code != 0 {
		t.Fatalf("dry-run exit = %d, stderr = %s", code, stderr.String())
	}
	if !strings.Contains(stdout.String(), "inputs=3") || !strings.Contains(stdout.String(), "dry-run: ok") {
		t.Fatalf("stdout = %s", stdout.String())
	}
	if _, err := os.Stat(state); !os.IsNotExist(err) {
		t.Fatalf("dry-run wrote state: %v", err)
	}
	for _, secret := range []string{"牛顿第二定律", "番茄炒蛋"} {
		if strings.Contains(stdout.String(), secret) || strings.Contains(stderr.String(), secret) {
			t.Fatal("dry-run printed input text")
		}
	}
}

func TestMissingKeyMakesNoNetworkRequest(t *testing.T) {
	var requests atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		w.WriteHeader(http.StatusTeapot)
	}))
	defer server.Close()
	state := filepath.Join(t.TempDir(), "probe.json")
	var stdout, stderr bytes.Buffer
	code := run([]string{"-base-url", server.URL + "/compatible-mode/v1", "-state", state, "-poll", "1s"}, func(string) string { return "" }, &stdout, &stderr)
	if code == 0 || !strings.Contains(stderr.String(), "DASHSCOPE_API_KEY is not set") {
		t.Fatalf("missing key exit = %d, stderr = %s", code, stderr.String())
	}
	if requests.Load() != 0 {
		t.Fatalf("requests = %d, want 0", requests.Load())
	}
	if _, err := os.Stat(state); !os.IsNotExist(err) {
		t.Fatalf("missing key wrote state: %v", err)
	}
}

func TestFlagValidation(t *testing.T) {
	for _, args := range [][]string{
		{"-dry-run", "-dimensions", "0"},
		{"-dry-run", "-poll", "10ms"},
		{"-dry-run", "-timeout", "25h"},
		{"-dry-run", "-name", strings.Repeat("名", 101)},
		{"-dry-run", "-dimensions", "768"},
		{"-dry-run", "unexpected"},
	} {
		var stdout, stderr bytes.Buffer
		if code := run(args, func(string) string { return "never-read" }, &stdout, &stderr); code == 0 {
			t.Fatalf("args %v unexpectedly succeeded: %s", args, stdout.String())
		}
	}
}

func TestStateRoundTripAndValidation(t *testing.T) {
	path := filepath.Join(t.TempDir(), "nested", "probe.json")
	want := probeState{
		Version: stateVersion, BaseURL: "https://example.test/v1", Model: "model", Dimensions: 1024,
		InputSHA256: strings.Repeat("a", 64), BatchID: "batch_1", InputFileID: "file_1",
	}
	if err := saveState(path, want); err != nil {
		t.Fatalf("saveState: %v", err)
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(raw), "sk-") || strings.Contains(string(raw), "番茄") {
		t.Fatalf("state contains credential or text: %s", raw)
	}
	got, err := loadState(path)
	if err != nil || got.BatchID != want.BatchID || got.InputSHA256 != want.InputSHA256 {
		t.Fatalf("loadState = %+v, %v", got, err)
	}
	if err := os.WriteFile(path, append(raw, raw...), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := loadState(path); err == nil {
		t.Fatal("trailing JSON accepted")
	}
	if err := os.WriteFile(path, []byte(`{"version":1,"unexpected":true}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := loadState(path); err == nil {
		t.Fatal("unknown state field accepted")
	}
}

func TestProbeAgainstFakeCompatibleProvider(t *testing.T) {
	const apiKey = "sk-probe-secret-value"
	var uploads, creates, retrieves, downloads, syncs atomic.Int32
	var uploaded []byte
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer "+apiKey {
			w.WriteHeader(http.StatusUnauthorized)
			_, _ = io.WriteString(w, `{"error":{"code":"InvalidApiKey","message":"bad credential"}}`)
			return
		}
		switch {
		case r.Method == http.MethodPost && r.URL.Path == "/compatible-mode/v1/files":
			uploads.Add(1)
			if err := r.ParseMultipartForm(4 << 20); err != nil {
				t.Errorf("parse upload: %v", err)
				w.WriteHeader(http.StatusBadRequest)
				return
			}
			if r.FormValue("purpose") != "batch" {
				t.Errorf("upload purpose = %q", r.FormValue("purpose"))
			}
			file, _, err := r.FormFile("file")
			if err != nil {
				t.Errorf("upload form file: %v", err)
				w.WriteHeader(http.StatusBadRequest)
				return
			}
			uploaded, _ = io.ReadAll(file)
			_ = file.Close()
			if lines := bytes.Count(uploaded, []byte("\n")); lines != len(syntheticInputs) {
				t.Errorf("uploaded lines = %d", lines)
			}
			lines := bytes.Split(bytes.TrimSpace(uploaded), []byte("\n"))
			for i, line := range lines {
				var request struct {
					CustomID string `json:"custom_id"`
					Method   string `json:"method"`
					URL      string `json:"url"`
					Body     struct {
						Model          string `json:"model"`
						Input          string `json:"input"`
						Dimensions     int    `json:"dimensions"`
						EncodingFormat string `json:"encoding_format"`
					} `json:"body"`
				}
				if err := json.Unmarshal(line, &request); err != nil {
					t.Errorf("decode uploaded line: %v", err)
					continue
				}
				if request.CustomID != fmt.Sprintf("zhixin-%06d", i+1) || request.Method != "POST" ||
					request.URL != "/v1/embeddings" || request.Body.Model != "qwen3.7-text-embedding-flash" ||
					request.Body.Input != syntheticInputs[i] || request.Body.Dimensions != 1024 ||
					request.Body.EncodingFormat != "float" {
					t.Errorf("uploaded request = %+v", request)
				}
			}
			w.Header().Set("Content-Type", "application/json")
			_, _ = io.WriteString(w, `{"id":"file-batch-in","object":"file","purpose":"batch"}`)
		case r.Method == http.MethodPost && r.URL.Path == "/compatible-mode/v1/batches":
			creates.Add(1)
			var body struct {
				InputFileID      string `json:"input_file_id"`
				Endpoint         string `json:"endpoint"`
				CompletionWindow string `json:"completion_window"`
			}
			if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
				t.Errorf("decode create: %v", err)
			}
			if body.InputFileID != "file-batch-in" || body.Endpoint != "/v1/embeddings" || body.CompletionWindow != "24h" {
				t.Errorf("create body = %+v", body)
			}
			w.Header().Set("Content-Type", "application/json")
			_, _ = io.WriteString(w, `{"id":"batch_probe","object":"batch","status":"validating"}`)
		case r.Method == http.MethodGet && r.URL.Path == "/compatible-mode/v1/batches/batch_probe":
			retrieves.Add(1)
			w.Header().Set("Content-Type", "application/json")
			_, _ = io.WriteString(w, `{"id":"batch_probe","object":"batch","input_file_id":"file-batch-in","status":"completed","output_file_id":"file-batch_output-probe","request_counts":{"total":3,"completed":3,"failed":0}}`)
		case r.Method == http.MethodGet && r.URL.Path == "/compatible-mode/v1/files/file-batch_output-probe/content":
			downloads.Add(1)
			w.Header().Set("Content-Type", "application/jsonl")
			// 故意倒序，CLI 必须按 custom_id 还原到输入顺序。
			for i := len(syntheticInputs) - 1; i >= 0; i-- {
				fmt.Fprintf(w, `{"id":"r%d","custom_id":"zhixin-%06d","response":{"status_code":200,"body":{"object":"list","data":[{"object":"embedding","index":0,"embedding":%s}],"usage":{"prompt_tokens":10,"total_tokens":10}}},"error":null}`+"\n",
					i+1, i+1, probeVectorJSON(i))
			}
		case r.Method == http.MethodPost && r.URL.Path == "/compatible-mode/v1/embeddings":
			syncs.Add(1)
			var body struct {
				Model          string   `json:"model"`
				Input          []string `json:"input"`
				Dimensions     int      `json:"dimensions"`
				EncodingFormat string   `json:"encoding_format"`
			}
			if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
				t.Errorf("decode sync: %v", err)
			}
			if body.Model != "qwen3.7-text-embedding-flash" || len(body.Input) != 3 ||
				body.Input[0] != syntheticInputs[0] || body.Dimensions != 1024 || body.EncodingFormat != "float" {
				t.Errorf("sync body = %+v", body)
			}
			w.Header().Set("Content-Type", "application/json")
			var sb strings.Builder
			sb.WriteString(`{"object":"list","data":[`)
			for i := len(syntheticInputs) - 1; i >= 0; i-- {
				if i != len(syntheticInputs)-1 {
					sb.WriteByte(',')
				}
				fmt.Fprintf(&sb, `{"object":"embedding","index":%d,"embedding":%s}`, i, probeVectorJSON(i))
			}
			sb.WriteString(`],"usage":{"prompt_tokens":30,"total_tokens":30}}`)
			_, _ = io.WriteString(w, sb.String())
		default:
			t.Errorf("unexpected fake provider request %s %s", r.Method, r.URL.Path)
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer server.Close()

	state := filepath.Join(t.TempDir(), "probe-state.json")
	args := []string{
		"-base-url", server.URL + "/compatible-mode/v1",
		"-state", state, "-poll", "1s", "-timeout", "5s",
	}
	var stdout, stderr bytes.Buffer
	code := run(args, func(name string) string {
		if name != "DASHSCOPE_API_KEY" {
			t.Fatalf("unexpected environment lookup %q", name)
		}
		return apiKey
	}, &stdout, &stderr)
	if code != 0 {
		t.Fatalf("exit = %d\nstdout=%s\nstderr=%s", code, stdout.String(), stderr.String())
	}
	out := stdout.String()
	for _, want := range []string{
		"upload: file_id=file-batch-in",
		"batch: id=batch_probe",
		"status: completed completed=3 failed=0 total=3",
		"vectors: ok=3 failed=0 missing=0 expected=3 prompt_tokens=30 total_tokens=30",
		"semantic_probe: same_topic_cosine=0.800000 unrelated_cosine=0.000000",
		"sync_compare: min_cosine=1.00000000 max_abs_diff=0 looks_compatible=true sync_total_tokens=30",
		"probe: ok",
	} {
		if !strings.Contains(out, want) {
			t.Fatalf("stdout missing %q:\n%s", want, out)
		}
	}
	if strings.Contains(out, apiKey) || strings.Contains(stderr.String(), apiKey) {
		t.Fatal("probe output leaked the API key")
	}
	if strings.Contains(out, syntheticInputs[0]) || strings.Contains(stderr.String(), syntheticInputs[0]) {
		t.Fatal("probe output printed input text")
	}
	if uploads.Load() != 1 || creates.Load() != 1 || retrieves.Load() != 1 || downloads.Load() != 1 || syncs.Load() != 1 {
		t.Fatalf("request counts upload=%d create=%d retrieve=%d download=%d sync=%d",
			uploads.Load(), creates.Load(), retrieves.Load(), downloads.Load(), syncs.Load())
	}
	if _, err := os.Stat(state); !os.IsNotExist(err) {
		t.Fatalf("completed probe did not clear state: %v", err)
	}
}

func probeVectorJSON(i int) string {
	vec := make([]float64, 1024)
	switch i {
	case 0:
		vec[0] = 1
	case 1:
		vec[0], vec[1] = 0.8, 0.6
	default:
		vec[1] = 1
	}
	raw, err := json.Marshal(vec)
	if err != nil {
		panic(err)
	}
	return string(raw)
}
