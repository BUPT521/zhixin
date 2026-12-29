package llmproxy

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/blobs"
	"github.com/BUPT521/zhixin/server/internal/config"
)

// TestHTTPPDFParserSendsPageRangeAndReadsOnlyFineParseFields 守住上游 HTTP 契约：
// 请求带原始 PDF 字节、哈希、页范围与鉴权头，不再发送文档标题；响应只取页、页图
// 与成本，旧整份解析字段一律忽略。
func TestHTTPPDFParserSendsPageRangeAndReadsOnlyFineParseFields(t *testing.T) {
	pdfBytes := []byte("%PDF-1.4\nraw-bytes")
	pdfSHA := strings.Repeat("a", 64)
	imageBytes := []byte("page-image-bytes")
	imageSum := sha256.Sum256(imageBytes)
	imageSHA := hex.EncodeToString(imageSum[:])

	type seenRequest struct {
		method        string
		contentType   string
		sha           string
		pageFrom      string
		pageTo        string
		authorization string
		documentTitle string
		body          []byte
	}
	seen := make(chan seenRequest, 1)
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		seen <- seenRequest{
			method: r.Method, contentType: r.Header.Get("Content-Type"),
			sha:      r.Header.Get("X-Content-SHA256"),
			pageFrom: r.Header.Get("X-Page-From"), pageTo: r.Header.Get("X-Page-To"),
			authorization: r.Header.Get("Authorization"), documentTitle: r.Header.Get("X-Document-Title"),
			body: body,
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = fmt.Fprintf(w, `{"title":"上游标题不应进入结果","outline_json":"[{\"title\":\"旧目录\",\"page\":1}]","page_count":999,"pages":[{"page_no":2,"content":"第2页精细结果"}],"images":{%q:%q},"cost_micro_yuan":4000}`,
			imageSHA, base64.StdEncoding.EncodeToString(imageBytes))
	}))
	defer upstream.Close()

	parser := httpPDFParser{url: upstream.URL, key: "pdf-secret", client: upstream.Client(), timeout: 2 * time.Second}
	out, err := parser.ParsePDF(context.Background(), "u1", pdfSHA, bytes.NewReader(pdfBytes), int64(len(pdfBytes)), 2, 4)
	if err != nil {
		t.Fatalf("ParsePDF: %v", err)
	}
	got := <-seen
	if got.method != http.MethodPost || got.contentType != "application/pdf" || got.sha != pdfSHA ||
		got.pageFrom != "2" || got.pageTo != "4" || got.authorization != "Bearer pdf-secret" ||
		got.documentTitle != "" || !bytes.Equal(got.body, pdfBytes) {
		t.Fatalf("upstream request: %+v", got)
	}
	if out.CostMicroYuan != 4000 || len(out.Pages) != 1 || out.Pages[0].PageNo != 2 ||
		out.Pages[0].Content != "第2页精细结果" {
		t.Fatalf("parsed output: %+v", out)
	}
	if !bytes.Equal(out.Images[imageSHA], imageBytes) {
		t.Fatalf("images should be decoded by hash: %+v", out.Images)
	}
}

func TestHTTPPDFParserTimeout(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		select {
		case <-r.Context().Done():
		case <-time.After(300 * time.Millisecond):
		}
	}))
	defer upstream.Close()

	parser := httpPDFParser{url: upstream.URL, client: upstream.Client(), timeout: 30 * time.Millisecond}
	start := time.Now()
	_, err := parser.ParsePDF(context.Background(), "u1", strings.Repeat("a", 64),
		bytes.NewReader([]byte("%PDF-1.4")), 8, 1, 1)
	if err == nil {
		t.Fatal("timed out upstream request should fail")
	}
	if elapsed := time.Since(start); elapsed > time.Second {
		t.Fatalf("timeout did not apply, elapsed %v", elapsed)
	}
}

func TestFilterPDFPages(t *testing.T) {
	pages := []api.PdfParsePage{
		{PageNo: 1, Content: "范围外前页"},
		{PageNo: 4, Content: "第4页"},
		{PageNo: 2, Content: "第2页"},
		{PageNo: 3, Content: "第3页"},
		{PageNo: 2, Content: "重复的第2页"},
		{PageNo: 5, Content: "范围外后页"},
	}
	got := filterPDFPages(pages, 2, 4)
	if len(got) != 3 || got[0].PageNo != 2 || got[1].PageNo != 3 || got[2].PageNo != 4 {
		t.Fatalf("pages should be in range, de-duplicated and sorted: %+v", got)
	}
	if got[0].Content != "第2页" {
		t.Fatalf("duplicate page should keep the first item: %+v", got[0])
	}
	empty := filterPDFPages([]api.PdfParsePage{{PageNo: 9, Content: "范围外"}}, 1, 1)
	if empty == nil || len(empty) != 0 {
		t.Fatalf("empty filtered result should be an empty slice, got %#v", empty)
	}
}

type pdfFakeQuota struct {
	Quota
	limit    int64
	used     int64
	reserved int64
	reserves []int64
	settles  []pdfFakeSettle
}

type pdfFakeSettle struct {
	reserved int64
	actual   int64
	attempt  SettleAttempt
}

func (q *pdfFakeQuota) Used(context.Context, string, string, Kind) (int64, error) {
	return q.used, nil
}

func (q *pdfFakeQuota) DailyLimit(context.Context, string) (int64, bool, error) {
	return q.limit, true, nil
}

func (q *pdfFakeQuota) Reserve(_ context.Context, _, _ string, _ Kind, _ string, want int64) (int64, error) {
	q.reserves = append(q.reserves, want)
	if q.used+q.reserved+want > q.limit {
		return 0, &QuotaExceededError{Reason: QuotaReasonAccount}
	}
	q.reserved += want
	return want, nil
}

func (q *pdfFakeQuota) Settle(_ context.Context, _, _ string, _ Kind, _ string, reserved, actual int64, _ Usage, attempt SettleAttempt) error {
	q.settles = append(q.settles, pdfFakeSettle{reserved: reserved, actual: actual, attempt: attempt})
	q.reserved -= reserved
	q.used += actual
	return nil
}

type pdfFakeBlobs struct {
	files map[string][]byte
}

func (b *pdfFakeBlobs) Stat(_ context.Context, _, sha string) (int64, error) {
	data, ok := b.files[sha]
	if !ok {
		return 0, blobs.ErrNotFound
	}
	return int64(len(data)), nil
}

func (b *pdfFakeBlobs) Open(_ context.Context, _, sha string) (io.ReadCloser, int64, error) {
	data, ok := b.files[sha]
	if !ok {
		return nil, 0, blobs.ErrNotFound
	}
	return io.NopCloser(bytes.NewReader(data)), int64(len(data)), nil
}

type pdfFakeImages struct {
	blobs *pdfFakeBlobs
	puts  int
}

func (s *pdfFakeImages) Put(_ context.Context, _, sha string, _ int64, data io.Reader) error {
	raw, err := io.ReadAll(data)
	if err != nil {
		return err
	}
	s.blobs.files[sha] = raw
	s.puts++
	return nil
}

type pdfFakeParser struct {
	out      PdfParsedOutput
	err      error
	calls    int
	sha      string
	pageFrom int
	pageTo   int
	bytes    []byte
}

func (p *pdfFakeParser) ParsePDF(_ context.Context, _, sha string, pdfBytes io.Reader, _ int64, pageFrom, pageTo int) (PdfParsedOutput, error) {
	p.calls++
	p.sha = sha
	p.pageFrom = pageFrom
	p.pageTo = pageTo
	p.bytes, _ = io.ReadAll(pdfBytes)
	return p.out, p.err
}

func newPDFTestProxy(cfg config.LLMConfig, quota Quota, blobs PdfBlobReader, images PdfImageSink, parser PdfParser) *Proxy {
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	p := NewRoutedHandler(cfg, nil, quota, nil, time.UTC, log)
	p.SetPDFParser(blobs, images, parser)
	return p
}

func callPDFTestHandler(t *testing.T, proxy *Proxy, body map[string]any) *httptest.ResponseRecorder {
	t.Helper()
	raw, err := json.Marshal(body)
	if err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest(http.MethodPost, "/v1/materials/pdf/parse", bytes.NewReader(raw))
	req = req.WithContext(auth.WithPrincipal(req.Context(), auth.Principal{UserID: "pdf-user", ContactVerified: true}))
	rec := httptest.NewRecorder()
	proxy.ParsePDF(rec, req)
	return rec
}

func decodePDFProblem(t *testing.T, rec *httptest.ResponseRecorder) api.Problem {
	t.Helper()
	var problem api.Problem
	if err := json.Unmarshal(rec.Body.Bytes(), &problem); err != nil {
		t.Fatalf("decode problem: %v (%s)", err, rec.Body.String())
	}
	return problem
}

// TestParsePDFHandlerFineParseBilling 不依赖 PostgreSQL，直接用替身核对处理器：
// 未配置与缺附件的拦截、失败与超时的 0 结算、按请求页数预留、按过滤后
// 页数结算，以及响应只含请求页与两个字段。
func TestParsePDFHandlerFineParseBilling(t *testing.T) {
	pdfBytes := []byte("%PDF-1.4\nhandler")
	pdfSum := sha256.Sum256(pdfBytes)
	pdfSHA := hex.EncodeToString(pdfSum[:])
	imageBytes := []byte("page-image")
	imageSum := sha256.Sum256(imageBytes)
	imageSHA := hex.EncodeToString(imageSum[:])
	orphanSHA := strings.Repeat("d", 64)

	cfg := config.LLMConfig{DailyMicroYuan: 300000, MicroYuanPerPoint: 10000, PDFParserPageMicroYuan: 2000}

	t.Run("unconfigured parser returns 503 without reserving", func(t *testing.T) {
		quota := &pdfFakeQuota{limit: cfg.DailyMicroYuan}
		blobs := &pdfFakeBlobs{files: map[string][]byte{pdfSHA: pdfBytes}}
		proxy := newPDFTestProxy(cfg, quota, blobs, nil, nil)
		rec := callPDFTestHandler(t, proxy, map[string]any{"sha256": pdfSHA, "page_from": 1, "page_to": 2})
		if rec.Code != http.StatusServiceUnavailable || decodePDFProblem(t, rec).Code != "unavailable" {
			t.Fatalf("unconfigured parser: %d %s", rec.Code, rec.Body.String())
		}
		if len(quota.reserves) != 0 || quota.used != 0 {
			t.Fatalf("503 must not reserve or consume points: %+v", quota)
		}
	})

	t.Run("missing attachment returns 404 without reserving", func(t *testing.T) {
		quota := &pdfFakeQuota{limit: cfg.DailyMicroYuan}
		blobs := &pdfFakeBlobs{files: map[string][]byte{}}
		parser := &pdfFakeParser{out: PdfParsedOutput{CostMicroYuan: 2000}}
		proxy := newPDFTestProxy(cfg, quota, blobs, nil, parser)
		rec := callPDFTestHandler(t, proxy, map[string]any{"sha256": pdfSHA, "page_from": 2, "page_to": 3})
		if rec.Code != http.StatusNotFound || decodePDFProblem(t, rec).Code != "not_found" {
			t.Fatalf("missing attachment: %d %s", rec.Code, rec.Body.String())
		}
		if len(quota.reserves) != 0 || quota.used != 0 || parser.calls != 0 {
			t.Fatalf("404 must not reserve, consume or call upstream: %+v calls=%d", quota, parser.calls)
		}
	})

	t.Run("upstream failure releases reservation and settles zero", func(t *testing.T) {
		quota := &pdfFakeQuota{limit: cfg.DailyMicroYuan}
		blobs := &pdfFakeBlobs{files: map[string][]byte{pdfSHA: pdfBytes}}
		parser := &pdfFakeParser{err: errors.New("upstream failed")}
		proxy := newPDFTestProxy(cfg, quota, blobs, nil, parser)
		rec := callPDFTestHandler(t, proxy, map[string]any{"sha256": pdfSHA, "page_from": 2, "page_to": 4})
		if rec.Code != http.StatusBadGateway || decodePDFProblem(t, rec).Code != "upstream_failed" {
			t.Fatalf("upstream failure: %d %s", rec.Code, rec.Body.String())
		}
		if len(quota.reserves) != 1 || quota.reserves[0] != 150000 {
			t.Fatalf("requested 3 pages should reserve 150000 units: %v", quota.reserves)
		}
		if len(quota.settles) != 1 || quota.settles[0].reserved != 150000 || quota.settles[0].actual != 0 ||
			quota.settles[0].attempt.Failures != 1 {
			t.Fatalf("failure should settle actual 0: %+v", quota.settles)
		}
		if quota.used != 0 || quota.reserved != 0 {
			t.Fatalf("reservation should be released: used=%d reserved=%d", quota.used, quota.reserved)
		}
		if parser.pageFrom != 2 || parser.pageTo != 4 || !bytes.Equal(parser.bytes, pdfBytes) {
			t.Fatalf("parser args: from=%d to=%d body=%q", parser.pageFrom, parser.pageTo, parser.bytes)
		}
	})

	t.Run("only unique successful pages count even with inflated upstream cost", func(t *testing.T) {
		quota := &pdfFakeQuota{limit: cfg.DailyMicroYuan}
		blobs := &pdfFakeBlobs{files: map[string][]byte{pdfSHA: pdfBytes}}
		images := &pdfFakeImages{blobs: blobs}
		label := "第二节"
		parser := &pdfFakeParser{out: PdfParsedOutput{
			Pages: []api.PdfParsePage{
				{PageNo: 1, Content: "范围外前页"},
				{PageNo: 4, Content: "第4页", ImageHash: &orphanSHA},
				{PageNo: 2, Content: "第2页", Label: &label, ImageHash: &imageSHA},
				{PageNo: 3, Content: "第3页"},
				{PageNo: 2, Content: "重复的第2页"},
				{PageNo: 5, Content: "范围外后页"},
			},
			CostMicroYuan: 99000,
			Images:        map[string][]byte{imageSHA: imageBytes},
		}}
		proxy := newPDFTestProxy(cfg, quota, blobs, images, parser)
		rec := callPDFTestHandler(t, proxy, map[string]any{"sha256": pdfSHA, "page_from": 2, "page_to": 4})
		if rec.Code != http.StatusOK {
			t.Fatalf("parse: %d %s", rec.Code, rec.Body.String())
		}
		var keys map[string]json.RawMessage
		if err := json.Unmarshal(rec.Body.Bytes(), &keys); err != nil {
			t.Fatal(err)
		}
		if len(keys) != 2 {
			t.Fatalf("response should contain only pages and cost_points: %s", rec.Body.String())
		}
		var res api.PdfParseResult
		if err := json.Unmarshal(rec.Body.Bytes(), &res); err != nil {
			t.Fatal(err)
		}
		if res.CostPoints != 15 || len(res.Pages) != 3 || res.Pages[0].PageNo != 2 ||
			res.Pages[1].PageNo != 3 || res.Pages[2].PageNo != 4 {
			t.Fatalf("filtered result: %+v", res)
		}
		if res.Pages[0].Content != "第2页" || res.Pages[0].Label == nil || *res.Pages[0].Label != label ||
			res.Pages[0].ImageHash == nil || *res.Pages[0].ImageHash != imageSHA {
			t.Fatalf("page 2 fields: %+v", res.Pages[0])
		}
		if res.Pages[2].ImageHash != nil {
			t.Fatalf("undownloadable image hash should be cleared: %+v", res.Pages[2])
		}
		if images.puts != 1 || !bytes.Equal(blobs.files[imageSHA], imageBytes) {
			t.Fatalf("page image should be stored: puts=%d", images.puts)
		}
		if len(quota.reserves) != 1 || quota.reserves[0] != 150000 || len(quota.settles) != 1 ||
			quota.settles[0].actual != 150000 || quota.used != 150000 || quota.reserved != 0 {
			t.Fatalf("upstream cost settlement: reserves=%v settles=%+v used=%d reserved=%d",
				quota.reserves, quota.settles, quota.used, quota.reserved)
		}
	})

	t.Run("filtered page count without upstream cost", func(t *testing.T) {
		quota := &pdfFakeQuota{limit: cfg.DailyMicroYuan}
		blobs := &pdfFakeBlobs{files: map[string][]byte{pdfSHA: pdfBytes}}
		parser := &pdfFakeParser{out: PdfParsedOutput{Pages: []api.PdfParsePage{
			{PageNo: 1, Content: "范围外第1页"},
			{PageNo: 4, Content: "第4页精细结果"},
			{PageNo: 5, Content: "范围外第5页"},
			{PageNo: 3, Content: "第3页精细结果"},
		}}}
		proxy := newPDFTestProxy(cfg, quota, blobs, nil, parser)
		rec := callPDFTestHandler(t, proxy, map[string]any{"sha256": pdfSHA, "page_from": 3, "page_to": 4})
		if rec.Code != http.StatusOK {
			t.Fatalf("parse: %d %s", rec.Code, rec.Body.String())
		}
		var res api.PdfParseResult
		if err := json.Unmarshal(rec.Body.Bytes(), &res); err != nil {
			t.Fatal(err)
		}
		if res.CostPoints != 10 || len(res.Pages) != 2 || res.Pages[0].PageNo != 3 || res.Pages[1].PageNo != 4 {
			t.Fatalf("fallback cost or filtered pages: %+v", res)
		}
		if len(quota.reserves) != 1 || quota.reserves[0] != 100000 || len(quota.settles) != 1 ||
			quota.settles[0].actual != 100000 || quota.used != 100000 || quota.reserved != 0 {
			t.Fatalf("fallback settlement: reserves=%v settles=%+v used=%d reserved=%d",
				quota.reserves, quota.settles, quota.used, quota.reserved)
		}
	})

	t.Run("blank and out of range pages settle zero despite upstream cost", func(t *testing.T) {
		quota := &pdfFakeQuota{limit: cfg.DailyMicroYuan}
		blobs := &pdfFakeBlobs{files: map[string][]byte{pdfSHA: pdfBytes}}
		parser := &pdfFakeParser{out: PdfParsedOutput{CostMicroYuan: 5000, Pages: []api.PdfParsePage{{PageNo: 1, Content: "  "}, {PageNo: 2, Content: "范围外页"}}}}
		proxy := newPDFTestProxy(cfg, quota, blobs, nil, parser)
		rec := callPDFTestHandler(t, proxy, map[string]any{"sha256": pdfSHA, "page_from": 1, "page_to": 1})
		if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"pages":[]`) {
			t.Fatalf("empty parse: %d %s", rec.Code, rec.Body.String())
		}
		var res api.PdfParseResult
		if err := json.Unmarshal(rec.Body.Bytes(), &res); err != nil {
			t.Fatal(err)
		}
		if res.CostPoints != 0 || len(res.Pages) != 0 {
			t.Fatalf("empty result: %+v", res)
		}
		if len(quota.reserves) != 1 || quota.reserves[0] != 50000 || len(quota.settles) != 1 ||
			quota.settles[0].reserved != 50000 || quota.settles[0].actual != 0 ||
			quota.used != 0 || quota.reserved != 0 {
			t.Fatalf("empty settlement: reserves=%v settles=%+v used=%d reserved=%d",
				quota.reserves, quota.settles, quota.used, quota.reserved)
		}
	})

	t.Run("reservation by requested pages intercepts over-quota", func(t *testing.T) {
		quota := &pdfFakeQuota{limit: 100000}
		blobs := &pdfFakeBlobs{files: map[string][]byte{pdfSHA: pdfBytes}}
		parser := &pdfFakeParser{}
		proxy := newPDFTestProxy(cfg, quota, blobs, nil, parser)
		rec := callPDFTestHandler(t, proxy, map[string]any{"sha256": pdfSHA, "page_from": 2, "page_to": 4})
		if rec.Code != http.StatusTooManyRequests || decodePDFProblem(t, rec).Code != "quota_exceeded" {
			t.Fatalf("over quota: %d %s", rec.Code, rec.Body.String())
		}
		if len(quota.reserves) != 1 || quota.reserves[0] != 150000 || len(quota.settles) != 0 || quota.used != 0 {
			t.Fatalf("over-quota request must reserve by requested 3 pages and not call upstream: %+v calls=%d",
				quota, parser.calls)
		}
		if parser.calls != 0 {
			t.Fatalf("over-quota request must not call upstream: calls=%d", parser.calls)
		}
	})

	t.Run("non-ErrNotFound stat error returns 500 even if message says not found", func(t *testing.T) {
		quota := &pdfFakeQuota{limit: cfg.DailyMicroYuan}
		parser := &pdfFakeParser{}
		proxy := newPDFTestProxy(cfg, quota, pdfErrBlobs{err: errors.New("upstream route not found")}, nil, parser)
		rec := callPDFTestHandler(t, proxy, map[string]any{"sha256": pdfSHA, "page_from": 1, "page_to": 1})
		if rec.Code != http.StatusInternalServerError {
			t.Fatalf("expected 500, got %d %s", rec.Code, rec.Body.String())
		}
		if len(quota.reserves) != 0 || parser.calls != 0 {
			t.Fatalf("error must not reserve or call upstream: %+v calls=%d", quota, parser.calls)
		}
	})

	t.Run("pdf buffer slot exhaustion returns 429 before reading body", func(t *testing.T) {
		quota := &pdfFakeQuota{limit: cfg.DailyMicroYuan}
		blobsMap := &pdfFakeBlobs{files: map[string][]byte{pdfSHA: pdfBytes}}
		parser := &pdfFakeParser{}
		proxy := newPDFTestProxy(cfg, quota, blobsMap, nil, parser)
		// Fill all buffer slots.
		for range maxConcurrentPDFParses {
			proxy.pdfSlots <- struct{}{}
		}
		defer func() {
			for range maxConcurrentPDFParses {
				<-proxy.pdfSlots
			}
		}()
		rec := callPDFTestHandler(t, proxy, map[string]any{"sha256": pdfSHA, "page_from": 1, "page_to": 1})
		if rec.Code != http.StatusTooManyRequests || rec.Header().Get("Retry-After") == "" {
			t.Fatalf("expected 429 with Retry-After, got %d header=%q body=%s",
				rec.Code, rec.Header().Get("Retry-After"), rec.Body.String())
		}
		if len(quota.reserves) != 0 || parser.calls != 0 {
			t.Fatalf("throttled request must not reserve or call upstream")
		}
	})
}

type pdfErrBlobs struct{ err error }

func (b pdfErrBlobs) Stat(context.Context, string, string) (int64, error) { return 0, b.err }
func (b pdfErrBlobs) Open(context.Context, string, string) (io.ReadCloser, int64, error) {
	return nil, 0, b.err
}

type pdfCancelCacheBlobs struct {
	*pdfFakeBlobs
	saved    []CachedPDFPage
	savedErr error
}

func (b *pdfCancelCacheBlobs) ReadPDFPages(context.Context, string, string, int, int) ([]CachedPDFPage, error) {
	return b.saved, nil
}

func (b *pdfCancelCacheBlobs) SavePDFPages(ctx context.Context, _, _ string, pages []CachedPDFPage) error {
	if err := ctx.Err(); err != nil {
		b.savedErr = err
		return err
	}
	b.saved = append(b.saved, pages...)
	return nil
}

type pdfCancelingParser struct {
	cancel context.CancelFunc
	out    PdfParsedOutput
}

func (p pdfCancelingParser) ParsePDF(context.Context, string, string, io.Reader, int64, int, int) (PdfParsedOutput, error) {
	p.cancel()
	return p.out, nil
}

func TestParsePDFSavesCacheWhenClientDisconnectsAfterParse(t *testing.T) {
	pdfBytes := []byte("%PDF-1.4\ncancel-cache")
	pdfSum := sha256.Sum256(pdfBytes)
	pdfSHA := hex.EncodeToString(pdfSum[:])
	cfg := config.LLMConfig{DailyMicroYuan: 300000, MicroYuanPerPoint: 10000, PDFParserPageMicroYuan: 2000, PDFParserProfile: "v1"}
	quota := &pdfFakeQuota{limit: cfg.DailyMicroYuan}
	cacheBlobs := &pdfCancelCacheBlobs{pdfFakeBlobs: &pdfFakeBlobs{files: map[string][]byte{pdfSHA: pdfBytes}}}
	ctx, cancel := context.WithCancel(context.Background())
	parser := pdfCancelingParser{cancel: cancel, out: PdfParsedOutput{Pages: []api.PdfParsePage{{PageNo: 1, Content: "parsed"}}}}
	proxy := newPDFTestProxy(cfg, quota, cacheBlobs, nil, parser)

	body, _ := json.Marshal(map[string]any{"sha256": pdfSHA, "page_from": 1, "page_to": 1})
	req := httptest.NewRequest(http.MethodPost, "/v1/materials/pdf/parse", bytes.NewReader(body)).WithContext(
		auth.WithPrincipal(ctx, auth.Principal{UserID: "pdf-user", ContactVerified: true}),
	)
	req.Header.Set("X-Zhixin-PDF-Reuse", "1")
	rec := httptest.NewRecorder()
	proxy.ParsePDF(rec, req)

	if cacheBlobs.savedErr != nil {
		t.Fatalf("SavePDFPages received canceled context: %v", cacheBlobs.savedErr)
	}
	if len(cacheBlobs.saved) != 1 {
		t.Fatalf("expected 1 cached page to be saved after disconnect, got %d", len(cacheBlobs.saved))
	}
	if quota.used != 0 || quota.reserved != 0 || len(quota.settles) != 1 || quota.settles[0].attempt != attemptOf(true) || rec.Body.Len() != 0 {
		t.Fatalf("交付前取消应按 0 结算并释放预留，实际用量 %+v，写回 %d 字节", quota, rec.Body.Len())
	}

	retry := httptest.NewRequest(http.MethodPost, req.URL.Path, bytes.NewReader(body))
	retry = retry.WithContext(auth.WithPrincipal(retry.Context(), auth.Principal{UserID: "pdf-user", ContactVerified: true}))
	retry.Header.Set("X-Zhixin-PDF-Reuse", "1")
	rec = httptest.NewRecorder()
	proxy.ParsePDF(rec, retry)
	var got api.PdfParseResult
	if rec.Code != http.StatusOK || json.Unmarshal(rec.Body.Bytes(), &got) != nil ||
		len(got.Pages) != 1 || got.Pages[0].Content != "parsed" || got.CostPoints != 0 || len(quota.reserves) != 1 {
		t.Fatalf("重试应命中已解析页且不再预留，得到 HTTP %d，结果 %+v，预留 %v", rec.Code, got, quota.reserves)
	}
}

func TestParsePDFReservesInstanceMemoryBudget(t *testing.T) {
	pdfBytes := []byte("%PDF-1.4\nmemory-budget-payload")
	pdfSum := sha256.Sum256(pdfBytes)
	pdfSHA := hex.EncodeToString(pdfSum[:])
	cfg := config.LLMConfig{
		DailyMicroYuan:         300000,
		MicroYuanPerPoint:      10000,
		PDFParserPageMicroYuan: 2000,
		MaxInstanceBytes:       int64(len(pdfBytes) - 1),
	}
	quota := &pdfFakeQuota{limit: cfg.DailyMicroYuan}
	blobsMap := &pdfFakeBlobs{files: map[string][]byte{pdfSHA: pdfBytes}}
	parser := &pdfFakeParser{}
	proxy := newPDFTestProxy(cfg, quota, blobsMap, nil, parser)

	rec := callPDFTestHandler(t, proxy, map[string]any{"sha256": pdfSHA, "page_from": 1, "page_to": 1})
	if rec.Code != http.StatusTooManyRequests || rec.Header().Get("Retry-After") == "" {
		t.Fatalf("expected 429 when instance memory budget is insufficient, got %d %s", rec.Code, rec.Body.String())
	}
	if parser.calls != 0 || len(quota.reserves) != 0 {
		t.Fatalf("budget-rejected PDF parse must not reserve or call upstream: calls=%d reserves=%v", parser.calls, quota.reserves)
	}

	// Expand budget and confirm memory is reserved and released cleanly.
	proxy.mem = newByteBudget(int64(len(pdfBytes)) + paddleOCRMaxResultBytes)
	parser.out = PdfParsedOutput{Pages: []api.PdfParsePage{{PageNo: 1, Content: "ok"}}}
	rec = callPDFTestHandler(t, proxy, map[string]any{"sha256": pdfSHA, "page_from": 1, "page_to": 1})
	if rec.Code != http.StatusOK {
		t.Fatalf("expected 200 with sufficient budget, got %d %s", rec.Code, rec.Body.String())
	}
	if proxy.mem.inUse() != 0 {
		t.Fatalf("expected memory budget to be fully released after ParsePDF, still in use: %d", proxy.mem.inUse())
	}
}

func TestPDFProfileDistinguishesProviderAndModel(t *testing.T) {
	var logBuf bytes.Buffer
	log := slog.New(slog.NewJSONHandler(&logBuf, nil))
	baseHTTP := NewRoutedHandler(config.LLMConfig{
		PDFParserProvider: "http",
		PDFParserURL:      "https://pdf-a.example/parse",
		PDFParserProfile:  "v1",
	}, nil, nil, nil, time.UTC, log)
	otherHTTP := NewRoutedHandler(config.LLMConfig{
		PDFParserProvider: "http",
		PDFParserURL:      "https://pdf-b.example/parse",
		PDFParserProfile:  "v1",
	}, nil, nil, nil, time.UTC, log)
	paddleA := NewRoutedHandler(config.LLMConfig{
		PDFParserProvider: "paddleocr",
		PaddleOCRToken:    "tok",
		PDFParserProfile:  "v1",
	}, nil, nil, nil, time.UTC, log)
	paddleWithStaleURL := NewRoutedHandler(config.LLMConfig{
		PDFParserProvider: "paddleocr",
		PDFParserURL:      "https://stale-env.example/parse",
		PaddleOCRToken:    "tok",
		PDFParserProfile:  "v1",
	}, nil, nil, nil, time.UTC, log)
	paddleB := NewRoutedHandler(config.LLMConfig{
		PDFParserProvider: "paddleocr",
		PaddleOCRToken:    "tok",
		PDFParserProfile:  "v1",
	}, nil, nil, nil, time.UTC, log)
	paddleB.hostedPDFParser.model = "PP-StructureV4"

	if baseHTTP.pdfProfile() == paddleA.pdfProfile() {
		t.Fatal("different PDF providers with empty URL must not share cache profile")
	}
	if baseHTTP.pdfProfile() == otherHTTP.pdfProfile() {
		t.Fatal("http PDF provider must include PDFParserURL in cache profile")
	}
	if paddleA.pdfProfile() != paddleWithStaleURL.pdfProfile() {
		t.Fatal("paddleocr provider must ignore unused PDFParserURL in cache profile")
	}
	if paddleA.pdfProfile() == paddleB.pdfProfile() {
		t.Fatal("different PaddleOCR models must not share cache profile")
	}
	if paddleA.pdfProfile() == "26910f8c1594e94ec3e6b734dac0efdc6b7730bbb6a7a56f3567e319a8009ca9" {
		t.Fatal("markdown-v2 format must not reuse flattened PaddleOCR cache profile")
	}
	logged := logBuf.String()
	if strings.Contains(logged, "pdf-a.example") {
		t.Fatal("parser URL must not be logged")
	}
	for _, want := range []string{baseHTTP.pdfProfile(), paddleA.pdfProfile(), paddleOCRModel, paddleOCRFormatVersion, "pdf parser profile configured"} {
		if !strings.Contains(logged, want) {
			t.Fatalf("expected structured log to contain %q, got %s", want, logged)
		}
	}
}

type pdfPartialFailCache struct {
	*pdfFakeBlobs
	cached map[int]CachedPDFPage
	saved  []CachedPDFPage
}

func (c *pdfPartialFailCache) ReadPDFPages(_ context.Context, _, _ string, first, last int) ([]CachedPDFPage, error) {
	var out []CachedPDFPage
	for p := first; p <= last; p++ {
		if page, ok := c.cached[p]; ok {
			out = append(out, page)
		}
	}
	return out, nil
}

func (c *pdfPartialFailCache) SavePDFPages(_ context.Context, _, _ string, pages []CachedPDFPage) error {
	c.saved = append(c.saved, pages...)
	return nil
}

type pdfSpanParser struct {
	calls int
}

func (p *pdfSpanParser) ParsePDF(_ context.Context, _, _ string, _ io.Reader, _ int64, pageFrom, pageTo int) (PdfParsedOutput, error) {
	p.calls++
	if pageFrom == 1 && pageTo == 1 {
		return PdfParsedOutput{Pages: []api.PdfParsePage{{PageNo: 1, Content: "span-1"}}}, nil
	}
	return PdfParsedOutput{}, errors.New("span 2 failed")
}

func TestParsePDFSavesEarlierSpanOnLaterSpanFailure(t *testing.T) {
	pdfBytes := []byte("%PDF-1.4\npartial-span")
	pdfSum := sha256.Sum256(pdfBytes)
	pdfSHA := hex.EncodeToString(pdfSum[:])
	cfg := config.LLMConfig{
		DailyMicroYuan:         300000,
		MicroYuanPerPoint:      10000,
		PDFParserPageMicroYuan: 2000,
		PDFParserProfile:       "v1",
	}
	quota := &pdfFakeQuota{limit: cfg.DailyMicroYuan}
	cache := &pdfPartialFailCache{
		pdfFakeBlobs: &pdfFakeBlobs{files: map[string][]byte{pdfSHA: pdfBytes}},
		cached:       map[int]CachedPDFPage{2: {Number: 2, Content: "cached-page-2"}},
	}
	parser := &pdfSpanParser{}
	proxy := newPDFTestProxy(cfg, quota, cache, nil, parser)

	body, _ := json.Marshal(map[string]any{"sha256": pdfSHA, "page_from": 1, "page_to": 3})
	req := httptest.NewRequest(http.MethodPost, "/v1/materials/pdf/parse", bytes.NewReader(body)).WithContext(
		auth.WithPrincipal(context.Background(), auth.Principal{UserID: "pdf-user", ContactVerified: true}),
	)
	req.Header.Set("X-Zhixin-PDF-Reuse", "1")
	rec := httptest.NewRecorder()
	proxy.ParsePDF(rec, req)

	if rec.Code != http.StatusBadGateway {
		t.Fatalf("expected 502 when second span fails, got %d %s", rec.Code, rec.Body.String())
	}
	if parser.calls != 2 {
		t.Fatalf("expected 2 span calls, got %d", parser.calls)
	}
	if len(cache.saved) != 1 || cache.saved[0].Number != 1 || cache.saved[0].Content != "span-1" {
		t.Fatalf("expected first successful span to be cached on later failure, got %+v", cache.saved)
	}
	if quota.used != 0 || quota.reserved != 0 {
		t.Fatalf("failed parse should still settle 0 and release reservation: used=%d reserved=%d", quota.used, quota.reserved)
	}
}

func TestPDFUpdateAppliesToNextRequest(t *testing.T) {
	data := []byte("%PDF-1.4\nhello")
	hash := fmt.Sprintf("%x", sha256.Sum256(data))
	quota := &pdfFakeQuota{limit: 100000}
	proxy := newPDFTestProxy(config.LLMConfig{MicroYuanPerPoint: 10000}, quota, &pdfFakeBlobs{files: map[string][]byte{hash: data}}, nil, nil)
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer example" {
			t.Error("missing parser authorization")
		}
		proxy.UpdatePDF(config.LLMConfig{})
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"pages":[{"page_no":1,"content":"result"}]}`)
	}))
	defer upstream.Close()
	proxy.UpdatePDF(config.LLMConfig{PDFParserProvider: "http", PDFParserURL: upstream.URL, PDFParserKey: "example", PDFParserPageMicroYuan: 1200, PDFParserTimeout: 3 * time.Second})
	body := map[string]any{"sha256": hash, "page_from": 1, "page_to": 1}
	if rec := callPDFTestHandler(t, proxy, body); rec.Code != 200 || quota.used != 50000 {
		t.Fatalf("in-flight request: %d %s cost %d", rec.Code, rec.Body.String(), quota.used)
	}
	if rec := callPDFTestHandler(t, proxy, body); rec.Code != 503 {
		t.Fatalf("disabled parser: %d", rec.Code)
	}
}
