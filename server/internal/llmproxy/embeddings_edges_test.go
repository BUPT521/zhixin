package llmproxy

import (
	"bytes"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"math"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

func TestEmbeddingParsersAndHelpers(t *testing.T) {
	// parseEmbeddingPurpose 边界。
	for _, tc := range []struct {
		raw  string
		want EmbeddingPurpose
		ok   bool
	}{
		{"", "", false},
		{"123", "", false},
		{`"other"`, "", false},
		{`"query"`, EmbeddingPurposeQuery, true},
		{`"document"`, EmbeddingPurposeDocument, true},
	} {
		got, err := parseEmbeddingPurpose(json.RawMessage(tc.raw))
		if (err == nil) != tc.ok || got != tc.want {
			t.Errorf("parseEmbeddingPurpose(%s) = (%q, %v), want (%q, ok=%v)", tc.raw, got, err, tc.want, tc.ok)
		}
	}

	// parseEmbeddingDimensions 边界。
	for _, tc := range []struct {
		raw  string
		want int
		set  bool
		ok   bool
	}{
		{"", 0, false, true},
		{"0", 0, false, false},
		{"-1", 0, false, false},
		{`"8"`, 0, false, false},
		{"8", 8, true, true},
	} {
		got, set, err := parseEmbeddingDimensions(json.RawMessage(tc.raw))
		if (err == nil) != tc.ok || got != tc.want || set != tc.set {
			t.Errorf("parseEmbeddingDimensions(%s) = (%d,%v,%v)", tc.raw, got, set, err)
		}
	}

	// parseEmbeddingEncodingFormat 边界。
	for _, tc := range []struct {
		raw  string
		want string
		ok   bool
	}{
		{"", "", true},
		{`"float"`, "float", true},
		{`"base64"`, "base64", true},
		{`"int8"`, "", false},
		{"123", "", false},
	} {
		got, err := parseEmbeddingEncodingFormat(json.RawMessage(tc.raw))
		if (err == nil) != tc.ok || got != tc.want {
			t.Errorf("parseEmbeddingEncodingFormat(%s) = (%q, %v)", tc.raw, got, err)
		}
	}

	// parseEmbedChunkByProtocol 未知协议。
	if _, err := parseEmbedChunkByProtocol("grpc", nil, 1, 0); !errors.Is(err, errBadUpstream) {
		t.Fatalf("未知协议期望 errBadUpstream，得到 %v", err)
	}

	// parseDashScopeEmbedChunk 错误分支。
	for _, tc := range []struct {
		name string
		body string
		want int
		dims int
	}{
		{"非法JSON", "{", 1, 0},
		{"条数不符", `{"embeddings":[]}`, 1, 0},
		{"序号越界", `{"embeddings":[{"index":2,"embedding":[1,2]}]}`, 1, 0},
		{"序号重复", `{"embeddings":[{"index":1,"embedding":[1,2]},{"index":1,"embedding":[3,4]}]}`, 2, 0},
		{"缺失向量", `{"embeddings":[{"embedding":null}]}`, 1, 0},
		{"非浮点数组", `{"embeddings":[{"embedding":"abc"}]}`, 1, 0},
		{"维度不符", `{"embeddings":[{"embedding":[1,2]}]}`, 1, 3},
	} {
		if _, err := parseDashScopeEmbedChunk([]byte(tc.body), tc.want, tc.dims); !errors.Is(err, errBadUpstream) {
			t.Errorf("DashScope %s: 期望 errBadUpstream，得到 %v", tc.name, err)
		}
	}

	// parseEmbedChunk 错误分支。
	if _, err := parseEmbedChunk([]byte(`{"data":[{"index":0,"embedding":[1]}]}`), 1, 2); !errors.Is(err, errBadUpstream) {
		t.Fatal("OpenAI 维度不符应报错")
	}

	// encodeEmbeddingBase64 错误分支。
	if _, err := encodeEmbeddingBase64(json.RawMessage(`null`)); !errors.Is(err, errBadUpstream) {
		t.Fatalf("encodeEmbeddingBase64(null) 期望 errBadUpstream，得到 %v", err)
	}

	// chunkAllowance 与 allowanceReader 边界。
	a := newChunkAllowance(4)
	a.refund(0)
	ar := allowanceReader{r: bytes.NewReader([]byte("1234")), a: a}
	buf := make([]byte, 0)
	if n, err := ar.Read(buf); n != 0 || err != nil {
		t.Fatalf("零长缓冲期望 (0,nil)，得到 (%d,%v)", n, err)
	}
	got, err := io.ReadAll(ar)
	if err != nil || string(got) != "1234" {
		t.Fatalf("正好等于上限应正常 EOF: got=%q err=%v", got, err)
	}
	a2 := newChunkAllowance(3)
	if _, err := io.ReadAll(allowanceReader{r: bytes.NewReader([]byte("1234")), a: a2}); !errors.Is(err, errResponseTooLarge) {
		t.Fatalf("超出上限 1 字节应返回 errResponseTooLarge，得到 %v", err)
	}

	// embedResult.failure 各分支与 embedBytes<=0。
	if s := (embedResult{passthrough: &rawResponse{status: 429}}).failure(); s != "HTTP 429" {
		t.Fatalf("期望 HTTP 429，得到 %q", s)
	}
	if s := (embedResult{err: errBadUpstream}).failure(); !strings.Contains(s, "嵌入响应不可用") {
		t.Fatalf("unexpected failure: %q", s)
	}
	if s := (embedResult{err: errFirstOutputTimeout}).failure(); s != "首个有效输出超时" {
		t.Fatalf("unexpected failure: %q", s)
	}
	if s := (embedResult{err: errors.New("io")}).failure(); s != "无法读取模型来源的响应" {
		t.Fatalf("unexpected failure: %q", s)
	}
	if s := (embedResult{}).failure(); s != "" {
		t.Fatalf("空结果期望空串，得到 %q", s)
	}
	if n := (&Proxy{cfg: config.LLMConfig{MaxResponseBytes: 0}}).embedBytes(); n != 0 {
		t.Fatalf("MaxResponseBytes<=0 期望 0，得到 %d", n)
	}
}

func newEmbedUnitProxy(t *testing.T, handler http.HandlerFunc, proto ProviderProtocol, dims, maxBatch int, maxResp int64, quota Quota) *Proxy {
	t.Helper()
	srv := httptest.NewServer(handler)
	t.Cleanup(srv.Close)
	log := slog.New(slog.NewJSONHandler(io.Discard, nil))
	price := int64(100)
	cat := &failingReloadCatalog{
		providers: []ProviderRecord{{ID: "p1", BaseURL: srv.URL, Protocol: proto, Enabled: true}},
		models: []ModelRecord{{
			Name: "emb", Kind: KindEmbedding, Dimensions: dims, Enabled: true,
			Routes: []Route{{ProviderID: "p1", UpstreamModel: "m1", MaxBatch: maxBatch, Enabled: true, InputPrice: &price}},
		}},
	}
	r := NewRouter(cat, nil, log)
	if err := r.Reload(t.Context()); err != nil {
		t.Fatal(err)
	}
	cfg := baseConfig()
	cfg.MicroYuanPerPoint = 100
	cfg.MaxResponseBytes = maxResp
	return NewRoutedHandler(cfg, r, quota, nil, time.UTC, log)
}

func callEmbeddings(p *Proxy, body string, keyID string, open bool) *httptest.ResponseRecorder {
	r := httptest.NewRequest(http.MethodPost, "/v1/llm/embeddings", strings.NewReader(body))
	r.Header.Set("Content-Type", "application/json")
	r = r.WithContext(auth.WithPrincipal(r.Context(), auth.Principal{UserID: "u1", KeyID: keyID}))
	rec := httptest.NewRecorder()
	if open {
		p.OpenEmbeddings(rec, r)
	} else {
		p.Embeddings(rec, r, api.PostV1LlmEmbeddingsParams{XZhixinWorkload: "query"})
	}
	return rec
}

func TestEmbeddingsEndpointErrors(t *testing.T) {
	q := &stubPDFQuota{}
	p := newEmbedUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"data":[{"index":0,"embedding":[1,2]}],"usage":{"prompt_tokens":3,"total_tokens":3}}`))
	}, ProviderProtocolOpenAI, 2, 1, 1<<20, q)

	// OpenEmbeddings 限流：burst 自动取 1，第二次请求被拒并返回 429。
	p.SetOpenLimiter(httpx.New(0, 1, 0))
	if rec := callEmbeddings(p, `{"model":"emb","input":"hi"}`, "k1", true); rec.Code != http.StatusOK {
		t.Fatalf("开放门首笔请求期望 200，得到 %d: %s", rec.Code, rec.Body.String())
	}
	if rec := callEmbeddings(p, `{"model":"emb","input":"hi"}`, "k1", true); rec.Code != http.StatusTooManyRequests {
		t.Fatalf("开放门限流期望 429，得到 %d", rec.Code)
	}
	p.SetOpenLimiter(nil)
	// OpenEmbeddings 省略 purpose 与多带未知字段被放宽放行。
	if rec := callEmbeddings(p, `{"model":"emb","input":"hi","user":"extra"}`, "k1", true); rec.Code != http.StatusOK {
		t.Fatalf("开放门放宽请求期望 200，得到 %d: %s", rec.Code, rec.Body.String())
	}

	// 应用门参数校验。
	for _, tc := range []struct {
		name string
		body string
	}{
		{"缺purpose", `{"model":"emb","input":"hi"}`},
		{"非法purpose", `{"model":"emb","input":"hi","purpose":"bad"}`},
		{"缺input", `{"model":"emb","purpose":"query"}`},
		{"超过maxInputs", `{"model":"emb","purpose":"query","input":["a","b","c","d","e","f","g","h","i"]}`},
		{"非法dimensions", `{"model":"emb","purpose":"query","input":"a","dimensions":0}`},
		{"dimensions不匹配", `{"model":"emb","purpose":"query","input":"a","dimensions":4}`},
		{"非法encoding_format", `{"model":"emb","purpose":"query","input":"a","encoding_format":"int8"}`},
		{"未知字段", `{"model":"emb","purpose":"query","input":"a","user":"x"}`},
	} {
		if rec := callEmbeddings(p, tc.body, "", false); rec.Code != http.StatusBadRequest {
			t.Errorf("%s: 期望 400，得到 %d: %s", tc.name, rec.Code, rec.Body.String())
		}
	}

	// 额度不足 (429) 与预留错误 (500)。
	q.reserveErr = &QuotaExceededError{Reason: QuotaReasonAccount}
	if rec := callEmbeddings(p, `{"model":"emb","purpose":"query","input":"a"}`, "", false); rec.Code != http.StatusTooManyRequests {
		t.Fatalf("额度不足期望 429，得到 %d", rec.Code)
	}
	q.reserveErr = errors.New("db down")
	if rec := callEmbeddings(p, `{"model":"emb","purpose":"query","input":"a"}`, "", false); rec.Code != http.StatusInternalServerError {
		t.Fatalf("预留错误期望 500，得到 %d", rec.Code)
	}

	// 响应过大返回 502。
	q.reserveErr = nil
	pBig := newEmbedUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"data":[{"index":0,"embedding":[1,2,3,4,5,6,7,8,9,10]}],"usage":{"prompt_tokens":3,"total_tokens":3}}`))
	}, ProviderProtocolOpenAI, 0, 1, 32, q)
	if rec := callEmbeddings(pBig, `{"model":"emb","purpose":"query","input":"a"}`, "", false); rec.Code != http.StatusBadGateway {
		t.Fatalf("响应超限期望 502，得到 %d", rec.Code)
	}

	// 多批并发：一批 401 时优先按 401 透传并标记 unbilled。
	p401 := newEmbedUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusUnauthorized)
	}, ProviderProtocolOpenAI, 2, 1, 1<<20, q)
	if rec := callEmbeddings(p401, `{"model":"emb","purpose":"query","input":["a","b"]}`, "", false); rec.Code != http.StatusBadGateway {
		t.Fatalf("上游 401 应转成 502，得到 %d", rec.Code)
	}

	// 路由缺价返回 503。
	pNoPrice := newEmbedUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {}, ProviderProtocolOpenAI, 2, 1, 1<<20, q)
	pNoPrice.router.current().models[0].Live[0].InputPrice = nil
	if rec := callEmbeddings(pNoPrice, `{"model":"emb","purpose":"query","input":"a"}`, "", false); rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("缺价路由期望 503，得到 %d", rec.Code)
	}

	// 非重试 400 原样透传。
	p400 := newEmbedUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusBadRequest)
	}, ProviderProtocolOpenAI, 2, 1, 1<<20, q)
	if rec := callEmbeddings(p400, `{"model":"emb","purpose":"query","input":"a"}`, "", false); rec.Code != http.StatusBadRequest {
		t.Fatalf("上游 400 期望透传 400，得到 %d", rec.Code)
	}

	// 内存预算不足返回 429（errInstanceBusy）。
	pBusy := newEmbedUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {}, ProviderProtocolOpenAI, 2, 1, 1<<20, q)
	pBusy.mem = newByteBudget(1)
	if rec := callEmbeddings(pBusy, `{"model":"emb","purpose":"query","input":"a"}`, "", false); rec.Code != http.StatusTooManyRequests {
		t.Fatalf("内存不足期望 429，得到 %d", rec.Code)
	}

	// DashScope 协议要求 base64 返回时正确转换。
	pDS := newEmbedUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"embeddings":[{"index":0,"embedding":[1.0,2.0]}],"usage":{"total_tokens":2}}`))
	}, ProviderProtocolDashScope, 2, 1, 1<<20, q)
	if rec := callEmbeddings(pDS, `{"model":"emb","purpose":"query","input":"a","encoding_format":"base64"}`, "", false); rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"embedding":"`) {
		t.Fatalf("DashScope base64 转换不符: %d %s", rec.Code, rec.Body.String())
	}

	// 上游响应无 usage 时仍按 0 计费且返回向量。
	pNoUsage := newEmbedUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"data":[{"index":0,"embedding":[1,2]}]}`))
	}, ProviderProtocolOpenAI, 2, 1, 1<<20, q)
	if rec := callEmbeddings(pNoUsage, `{"model":"emb","purpose":"query","input":"a"}`, "", false); rec.Code != http.StatusOK {
		t.Fatalf("无 usage 响应期望 200，得到 %d: %s", rec.Code, rec.Body.String())
	}

	// 响应 JSON 结构损坏触发重试耗尽返回 502。
	pBad := newEmbedUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"data":[]}`))
	}, ProviderProtocolOpenAI, 2, 1, 1<<20, q)
	if rec := callEmbeddings(pBad, `{"model":"emb","purpose":"query","input":"a"}`, "", false); rec.Code != http.StatusBadGateway {
		t.Fatalf("不可用向量响应期望 502，得到 %d", rec.Code)
	}
}

func TestAppEmbeddingsRequiresWorkload(t *testing.T) {
	for _, value := range []string{"", "other"} {
		rec := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodPost, "/v1/llm/embeddings", nil)
		new(Proxy).Embeddings(rec, req, api.PostV1LlmEmbeddingsParams{XZhixinWorkload: value})
		if rec.Code != http.StatusBadRequest {
			t.Fatalf("workload %q: got %d", value, rec.Code)
		}
	}
}

func TestEmbedOnceMarksUnbilledOnTooLargeAndNonRetryable4xx(t *testing.T) {
	run := func(name string, maxResp, wantTokens int64, handler http.HandlerFunc) embedResult {
		t.Helper()
		p := newEmbedUnitProxy(t, handler, ProviderProtocolOpenAI, 2, 1, maxResp, &stubPDFQuota{})
		m, _ := p.router.current().model("emb")
		rt := m.Live[0]
		res, _ := p.embedOnce(t.Context(), m, rt, map[string]json.RawMessage{}, []string{"a", "b"}, 1)
		if res.usage.usage.Total() != wantTokens {
			t.Fatalf("%s: expected %d upstream tokens, got %+v", name, wantTokens, res.usage.usage)
		}
		if !res.usage.unbilled {
			t.Fatalf("%s: expected unbilled=true when request fails without delivering vectors, got usage=%+v err=%v status=%d",
				name, res.usage, res.err, res.status)
		}
		return res
	}

	var calls atomic.Int32
	run("chunk too large after billed chunk", 120, 10, func(w http.ResponseWriter, r *http.Request) {
		if calls.Add(1) == 1 {
			_, _ = w.Write([]byte(`{"data":[{"index":0,"embedding":[1,2]}],"usage":{"total_tokens":10}}`))
			return
		}
		_, _ = w.Write([]byte(`{"data":[{"index":0,"embedding":[` + strings.Repeat("1,", 100) + `1]}],"usage":{"total_tokens":10}}`))
	})

	calls.Store(0)
	run("non-retryable 400 after billed chunk", 1<<20, 10, func(w http.ResponseWriter, r *http.Request) {
		if calls.Add(1) == 1 {
			_, _ = w.Write([]byte(`{"data":[{"index":0,"embedding":[1,2]}],"usage":{"total_tokens":10}}`))
			return
		}
		w.WriteHeader(http.StatusBadRequest)
	})

	chunkBody := `{"data":[{"index":0,"embedding":[1,2]}],"usage":{"total_tokens":10}}`
	// 两批正文合计恰好读满额度，模型名和标准响应字段只在合并后才使正文超限。
	merged := run("merged response too large", int64(2*len(chunkBody)), 20, func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(chunkBody))
	})
	if !errors.Is(merged.err, errResponseTooLarge) || merged.status != http.StatusOK || len(merged.body) != 0 {
		t.Fatalf("合并超限应保留上游成功状态并拒绝返回向量，得到 %+v", merged)
	}
}

func TestEmbeddingResponseRequiresDenseFiniteVectors(t *testing.T) {
	for _, tc := range []struct {
		vector string
		dims   int
	}{
		{`[]`, 0}, {`[null,1]`, 2}, {`["1",2]`, 2}, {`[[1,2]]`, 2},
		{`[1e100,2]`, 2}, {`[false,1]`, 0}, {`{}`, 0}, {`"invalid!"`, 0},
	} {
		for _, protocol := range []ProviderProtocol{ProviderProtocolOpenAI, ProviderProtocolDashScope} {
			key := "data"
			if protocol == ProviderProtocolDashScope {
				key = "embeddings"
			}
			body := []byte(`{"` + key + `":[{"embedding":` + tc.vector + `}]}`)
			if _, err := parseEmbedChunkByProtocol(protocol, body, 1, tc.dims); !errors.Is(err, errBadUpstream) {
				t.Errorf("%s 应拒绝不可用向量 %s，得到 %v", protocol, tc.vector, err)
			}
		}
	}
}

func TestEmbeddingsRejectInconsistentDimensionsWithoutCharging(t *testing.T) {
	for _, tc := range []struct {
		name, request string
		batchSize     int
		replies       []string
	}{
		{"requested", `{"model":"emb","input":"a","dimensions":3}`, 1, []string{`{"embedding":[1,2]}`}},
		{"one batch", `{"model":"emb","input":["a","b"]}`, 2, []string{`{"embedding":[1,2]},{"embedding":[1]}`}},
		{"two batches", `{"model":"emb","input":["a","b"]}`, 1, []string{`{"embedding":[1,2]}`, `{"embedding":[1]}`}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var calls atomic.Int32
			q := &stubPDFQuota{settled: -1}
			p := newEmbedUnitProxy(t, func(w http.ResponseWriter, r *http.Request) {
				reply := tc.replies[calls.Add(1)-1]
				_, _ = io.WriteString(w, `{"data":[`+reply+`],"usage":{"total_tokens":10000}}`)
			}, ProviderProtocolOpenAI, 0, tc.batchSize, 1<<20, q)
			rec := callEmbeddings(p, tc.request, "key", true)
			if rec.Code != http.StatusBadGateway || q.settled != 0 {
				t.Fatalf("维度不一致时应返回 502 并按 0 结算，得到 %d，结算 %d", rec.Code, q.settled)
			}
		})
	}
}

func TestParseEmbedChunkValidatesBase64Dimensions(t *testing.T) {
	encode := func(vals ...float32) string {
		buf := make([]byte, len(vals)*4)
		for i, v := range vals {
			binary.LittleEndian.PutUint32(buf[i*4:], math.Float32bits(v))
		}
		return base64.StdEncoding.EncodeToString(buf)
	}
	okBody := `{"data":[{"index":0,"embedding":"` + encode(1, 2) + `"}]}`
	if _, err := parseEmbedChunk([]byte(okBody), 1, 2); err != nil {
		t.Fatalf("valid 2-dim base64 should pass: %v", err)
	}
	wrongDim := `{"data":[{"index":0,"embedding":"` + encode(1) + `"}]}`
	if _, err := parseEmbedChunk([]byte(wrongDim), 1, 2); !errors.Is(err, errBadUpstream) {
		t.Fatalf("1-dim base64 for 2-dim model should fail, got %v", err)
	}
	notVector := `{"data":[{"index":0,"embedding":"!!!invalid!!!"}]}`
	if _, err := parseEmbedChunk([]byte(notVector), 1, 2); !errors.Is(err, errBadUpstream) {
		t.Fatalf("invalid base64 for dimensioned model should fail, got %v", err)
	}
	for _, value := range []float32{float32(math.NaN()), float32(math.Inf(1)), float32(math.Inf(-1))} {
		body := `{"data":[{"embedding":"` + encode(value, 2) + `"}]}`
		if _, err := parseEmbedChunk([]byte(body), 1, 2); !errors.Is(err, errBadUpstream) {
			t.Errorf("base64 向量不应包含 %v，得到 %v", value, err)
		}
	}
}
