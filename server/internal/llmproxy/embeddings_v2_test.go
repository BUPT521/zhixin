package llmproxy

import (
	"context"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"math"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/testutil"
)

// setProviderProtocol 把测试来源改成指定协议；密钥密文仍绑定原来的编号与地址。
func setProviderProtocol(t *testing.T, c Catalog, id string, protocol ProviderProtocol) {
	t.Helper()
	p, err := c.Provider(context.Background(), id)
	if err != nil {
		t.Fatal(err)
	}
	p.Protocol = protocol
	if err := c.PutProvider(context.Background(), p, &p.UpdatedAt); err != nil {
		t.Fatal(err)
	}
}

func TestEmbeddingsPurposeRequiredAndNotForwarded(t *testing.T) {
	var mu sync.Mutex
	var calls int
	var last map[string]json.RawMessage
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var body map[string]json.RawMessage
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			t.Errorf("decode upstream body: %v", err)
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		mu.Lock()
		calls++
		last = body
		mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"data":[{"index":0,"embedding":[1,2,3,4]}],"usage":{"prompt_tokens":2,"total_tokens":2}}`)
	}))
	defer upstream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "up", upstream.URL, "sk")
		putModel(t, c, ModelRecord{Name: "emb", Kind: KindEmbedding, Dimensions: 4,
			Routes: []Route{{ProviderID: "up", UpstreamModel: "upstream-embed"}}})
	})
	token := signIn(t, env.authSvc, "purpose@b.cn")

	for name, body := range map[string]map[string]any{
		"missing": {"model": "emb", "input": "hello"},
		"unknown": {"model": "emb", "input": "hello", "purpose": "index"},
		"number":  {"model": "emb", "input": "hello", "purpose": 1},
	} {
		var problem testutil.Problem
		if code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token, body, &problem); code != http.StatusBadRequest || problem.Code != string(httpx.CodeInvalidRequest) {
			t.Fatalf("%s purpose: got %d %+v", name, code, problem)
		}
	}
	mu.Lock()
	if calls != 0 {
		mu.Unlock()
		t.Fatalf("invalid purpose reached upstream %d times", calls)
	}
	mu.Unlock()

	if code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token,
		map[string]any{"model": "emb", "input": "hello", "purpose": "query"}, nil); code != http.StatusOK {
		t.Fatalf("query embedding: %d", code)
	}
	mu.Lock()
	defer mu.Unlock()
	if _, exists := last["purpose"]; exists {
		t.Fatal("purpose must not be forwarded to an OpenAI-compatible upstream")
	}
	if string(last["model"]) != `"upstream-embed"` {
		t.Fatalf("upstream model = %s", last["model"])
	}
}

func TestDashScopeEmbeddingsUseNativeProtocol(t *testing.T) {
	type nativeCall struct {
		path       string
		model      string
		texts      []string
		textType   string
		dimension  int
		outputType string
	}
	var mu sync.Mutex
	var calls []nativeCall
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer sk-dash" {
			t.Errorf("authorization = %q", r.Header.Get("Authorization"))
		}
		var body struct {
			Model string `json:"model"`
			Input struct {
				Texts []string `json:"texts"`
			} `json:"input"`
			Parameters struct {
				TextType   string `json:"text_type"`
				Dimension  int    `json:"dimension"`
				OutputType string `json:"output_type"`
			} `json:"parameters"`
		}
		if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
			t.Errorf("decode native body: %v", err)
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		mu.Lock()
		calls = append(calls, nativeCall{
			path: r.URL.Path, model: body.Model, texts: append([]string(nil), body.Input.Texts...),
			textType: body.Parameters.TextType, dimension: body.Parameters.Dimension,
			outputType: body.Parameters.OutputType,
		})
		mu.Unlock()

		items := make([]string, 0, len(body.Input.Texts))
		// 断开序返回，确认服务端按 index 而不是到达顺序排列。
		for i := len(body.Input.Texts) - 1; i >= 0; i-- {
			n, err := strconv.Atoi(strings.TrimPrefix(body.Input.Texts[i], "text-"))
			if err != nil {
				t.Errorf("unexpected input %q", body.Input.Texts[i])
				n = 0
			}
			items = append(items, fmt.Sprintf(`{"index":%d,"embedding":[7,%d,0,0]}`, i, n))
		}
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprintf(w, `{"embeddings":[%s],"usage":{"prompt_tokens":%d,"total_tokens":%d}}`,
			strings.Join(items, ","), 2*len(body.Input.Texts), 2*len(body.Input.Texts))
	}))
	defer upstream.Close()

	env := newTestServer(t, baseConfig(), func(c Catalog, box *config.Box) {
		putProvider(t, c, box, "dash", upstream.URL+"/api/v1", "sk-dash")
		setProviderProtocol(t, c, "dash", ProviderProtocolDashScope)
		putModel(t, c, ModelRecord{Name: "zhixin-embedding-v2", Kind: KindEmbedding, Dimensions: 4,
			Routes: []Route{{ProviderID: "dash", UpstreamModel: "qwen3.7-text-embedding-flash", MaxBatch: 2}}})
	})
	token := signIn(t, env.authSvc, "dash@b.cn")

	var out embedOut
	if code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token,
		map[string]any{"model": "zhixin-embedding-v2", "input": inputs(5), "purpose": "query"}, &out); code != http.StatusOK {
		t.Fatalf("native embeddings: %d", code)
	}
	if len(out.Data) != 5 {
		t.Fatalf("data count = %d", len(out.Data))
	}
	for i, item := range out.Data {
		if item.Index != i || len(item.Embedding) != 4 || item.Embedding[0] != 7 || item.Embedding[1] != float64(i) {
			t.Fatalf("merged item %d = %+v", i, item)
		}
	}
	if out.Usage.TotalTokens != 10 {
		t.Fatalf("merged usage = %+v", out.Usage)
	}

	mu.Lock()
	queryCalls := append([]nativeCall(nil), calls...)
	mu.Unlock()
	if len(queryCalls) != 3 {
		t.Fatalf("five inputs at max_batch 2 should produce 3 calls, got %d", len(queryCalls))
	}
	for _, call := range queryCalls {
		if call.path != "/api/v1"+dashScopeEmbeddingPath {
			t.Fatalf("native path = %q", call.path)
		}
		if call.model != "qwen3.7-text-embedding-flash" || call.textType != "query" || call.dimension != 4 || call.outputType != "dense" {
			t.Fatalf("native request = %+v", call)
		}
		if len(call.texts) == 0 || len(call.texts) > 2 {
			t.Fatalf("batch size = %d", len(call.texts))
		}
	}

	mu.Lock()
	before := len(calls)
	mu.Unlock()
	if code := env.c.JSON(http.MethodPost, "/v1/llm/embeddings", token,
		map[string]any{"model": "zhixin-embedding-v2", "input": "text-0", "purpose": "document"}, nil); code != http.StatusOK {
		t.Fatalf("document embedding: %d", code)
	}
	mu.Lock()
	defer mu.Unlock()
	if len(calls) != before+1 || calls[len(calls)-1].textType != "document" {
		t.Fatalf("document request should set text_type=document: %+v", calls)
	}
}

// TestParseEmbeddingFormats 守住提供方两种向量格式的解码：默认的浮点数组与
// encoding_format=base64 时的小端序 FP32 base64。
func TestParseEmbeddingFormats(t *testing.T) {
	arr, err := parseEmbedding(json.RawMessage(`[1, -2.5, 3]`))
	if err != nil || len(arr) != 3 || arr[1] != -2.5 {
		t.Fatalf("数组格式：%v %v", arr, err)
	}
	buf := make([]byte, 8)
	binary.LittleEndian.PutUint32(buf[0:], math.Float32bits(0.5))
	binary.LittleEndian.PutUint32(buf[4:], math.Float32bits(-4))
	encoded, _ := json.Marshal(base64.StdEncoding.EncodeToString(buf))
	b64, err := parseEmbedding(encoded)
	if err != nil || len(b64) != 2 || b64[0] != 0.5 || b64[1] != -4 {
		t.Fatalf("base64 格式：%v %v", b64, err)
	}
	for _, bad := range []string{`null`, `{}`, `"***"`, `[1, x]`} {
		if _, err := parseEmbedding(json.RawMessage(bad)); err == nil {
			t.Fatalf("%s 应解码失败", bad)
		}
	}
}

func TestParseDashScopeEmbedChunkShapes(t *testing.T) {
	cases := map[string]struct {
		body string
		ok   bool
	}{
		"root":           {`{"embeddings":[{"index":1,"embedding":[2]},{"index":0,"embedding":[1]}],"usage":{"total_tokens":2}}`, true},
		"output wrapper": {`{"output":{"embeddings":[{"text_index":1,"embedding":[2]},{"text_index":0,"embedding":[1]}]}}`, true},
		"positional":     {`{"embeddings":[{"embedding":[1]},{"embedding":[2]}]}`, true},
		"missing":        {`{"embeddings":[{"index":0,"embedding":[1]}]}`, false},
		"duplicate":      {`{"embeddings":[{"index":1,"embedding":[1]},{"index":1,"embedding":[2]}]}`, false},
		"not dense":      {`{"embeddings":[{"index":0,"embedding":"AAAA"},{"index":1,"embedding":[2]}]}`, false},
		"wrong dims":     {`{"embeddings":[{"index":0,"embedding":[1,2]},{"index":1,"embedding":[1,2]}]}`, false},
	}
	for name, tc := range cases {
		_, err := parseDashScopeEmbedChunk([]byte(tc.body), 2, 1)
		if (err == nil) != tc.ok {
			t.Fatalf("%s: ok=%v err=%v", name, tc.ok, err)
		}
	}
}

func TestEncodeEmbeddingBase64UsesLittleEndianFloat32(t *testing.T) {
	raw, err := encodeEmbeddingBase64(json.RawMessage(`[1,-2.5]`))
	if err != nil {
		t.Fatal(err)
	}
	var encoded string
	if err := json.Unmarshal(raw, &encoded); err != nil {
		t.Fatal(err)
	}
	decoded, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil || len(decoded) != 8 {
		t.Fatalf("decoded length %d, err %v", len(decoded), err)
	}
	if got := math.Float32frombits(binary.LittleEndian.Uint32(decoded[:4])); got != 1 {
		t.Fatalf("first float = %v", got)
	}
	if got := math.Float32frombits(binary.LittleEndian.Uint32(decoded[4:])); got != -2.5 {
		t.Fatalf("second float = %v", got)
	}
}
