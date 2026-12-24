package llmproxy

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"testing/iotest"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/blobs"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

type stubPDFBlob struct {
	raw        []byte
	statSize   int64
	statErr    error
	openErr    error
	readErr    error
	cachePages []CachedPDFPage
	readErrC   error
	saveErr    error
	saved      []CachedPDFPage
}

func (b *stubPDFBlob) Stat(context.Context, string, string) (int64, error) {
	if b.statErr != nil {
		return 0, b.statErr
	}
	if b.statSize != 0 {
		return b.statSize, nil
	}
	return int64(len(b.raw)), nil
}

func (b *stubPDFBlob) Open(context.Context, string, string) (io.ReadCloser, int64, error) {
	if b.openErr != nil {
		return nil, 0, b.openErr
	}
	if b.readErr != nil {
		return io.NopCloser(iotest.ErrReader(b.readErr)), int64(len(b.raw)), nil
	}
	return io.NopCloser(bytes.NewReader(b.raw)), int64(len(b.raw)), nil
}

func (b *stubPDFBlob) ReadPDFPages(context.Context, string, string, int, int) ([]CachedPDFPage, error) {
	return b.cachePages, b.readErrC
}

func (b *stubPDFBlob) SavePDFPages(_ context.Context, _ string, _ string, pages []CachedPDFPage) error {
	b.saved = append(b.saved, pages...)
	return b.saveErr
}

type stubImageSink struct{ err error }

func (s stubImageSink) Put(context.Context, string, string, int64, io.Reader) error { return s.err }

type stubPDFParser struct {
	fn func(ctx context.Context, first, last int) (PdfParsedOutput, error)
}

func (s stubPDFParser) ParsePDF(ctx context.Context, _, _ string, _ io.Reader, _ int64, first, last int) (PdfParsedOutput, error) {
	return s.fn(ctx, first, last)
}

type stubPDFQuota struct {
	Quota
	reserveErr error
	settleErr  error
	settled    int64
}

func (q *stubPDFQuota) Reserve(context.Context, string, string, Kind, string, int64) (int64, error) {
	if q.reserveErr != nil {
		return 0, q.reserveErr
	}
	return 100, nil
}

func (q *stubPDFQuota) Settle(_ context.Context, _, _ string, _ Kind, _ string, _, actual int64, _ Usage, _ SettleAttempt) error {
	q.settled = actual
	return q.settleErr
}

func (q *stubPDFQuota) Used(context.Context, string, string, Kind) (int64, error) { return 0, nil }
func (q *stubPDFQuota) DailyLimit(context.Context, string) (int64, bool, error) {
	return 1000, true, nil
}

func newUnitPDFProxy(cfg config.LLMConfig, quota Quota) *Proxy {
	log := slog.New(slog.NewJSONHandler(io.Discard, nil))
	if cfg.MicroYuanPerPoint == 0 {
		cfg.MicroYuanPerPoint = 100
	}
	return NewRoutedHandler(cfg, NewRouter(nil, nil, log), quota, nil, time.UTC, log)
}

func callParsePDF(p *Proxy, body any, headers map[string]string) *httptest.ResponseRecorder {
	raw, _ := json.Marshal(body)
	r := httptest.NewRequest(http.MethodPost, "/v1/materials/pdf/parse", bytes.NewReader(raw))
	r.Header.Set("Content-Type", "application/json")
	for k, v := range headers {
		r.Header.Set(k, v)
	}
	r = r.WithContext(auth.WithPrincipal(r.Context(), auth.Principal{UserID: "u1"}))
	rec := httptest.NewRecorder()
	p.ParsePDF(rec, r)
	return rec
}

func TestParsePDFValidationAndGateErrors(t *testing.T) {
	rawPDF := []byte("%PDF-1.4 sample")
	sha := fmt.Sprintf("%x", sha256.Sum256(rawPDF))
	validReq := api.PdfParseRequest{Sha256: sha, PageFrom: 1, PageTo: 1}
	parser := stubPDFParser{fn: func(context.Context, int, int) (PdfParsedOutput, error) { return PdfParsedOutput{}, nil }}

	t.Run("邮箱验证出错返回500与未验证返回403", func(t *testing.T) {
		cfg := config.LLMConfig{RequireVerifiedContact: true}
		p := newUnitPDFProxy(cfg, &stubPDFQuota{})
		p.SetContactVerifier(func(context.Context, string) (bool, error) { return false, errors.New("db err") })
		if rec := callParsePDF(p, validReq, nil); rec.Code != http.StatusInternalServerError {
			t.Fatalf("期望 500，得到 %d", rec.Code)
		}
		p.SetContactVerifier(func(context.Context, string) (bool, error) { return false, nil })
		if rec := callParsePDF(p, validReq, nil); rec.Code != http.StatusForbidden {
			t.Fatalf("期望 403，得到 %d", rec.Code)
		}
	})

	t.Run("参数与并发门控错误", func(t *testing.T) {
		p := newUnitPDFProxy(config.LLMConfig{}, &stubPDFQuota{})
		p.SetConcurrencyLimit(1)
		p.acquireConcurrency("u1", false)
		if rec := callParsePDF(p, validReq, nil); rec.Code != http.StatusTooManyRequests {
			t.Fatalf("并发已满期望 429，得到 %d", rec.Code)
		}
		p.releaseConcurrency("u1", false)

		for _, tc := range []struct {
			name string
			req  api.PdfParseRequest
		}{
			{"sha格式错误", api.PdfParseRequest{Sha256: "bad", PageFrom: 1, PageTo: 1}},
			{"page_from越界", api.PdfParseRequest{Sha256: sha, PageFrom: 0, PageTo: 1}},
			{"page_to越界", api.PdfParseRequest{Sha256: sha, PageFrom: 1, PageTo: 5001}},
			{"起止倒置", api.PdfParseRequest{Sha256: sha, PageFrom: 3, PageTo: 2}},
		} {
			if rec := callParsePDF(p, tc.req, nil); rec.Code != http.StatusBadRequest {
				t.Errorf("%s: 期望 400，得到 %d", tc.name, rec.Code)
			}
		}
		if rec := callParsePDF(p, validReq, nil); rec.Code != http.StatusServiceUnavailable {
			t.Fatalf("未配置解析器期望 503，得到 %d", rec.Code)
		}
	})

	t.Run("附件元数据与槽位与内存与摘要校验", func(t *testing.T) {
		p := newUnitPDFProxy(config.LLMConfig{MaxInstanceBytes: 5}, &stubPDFQuota{})
		blob := &stubPDFBlob{raw: rawPDF, statErr: blobs.ErrNotFound}
		p.SetPDFParser(blob, nil, parser)
		if rec := callParsePDF(p, validReq, nil); rec.Code != http.StatusNotFound {
			t.Fatalf("blob 不存在期望 404，得到 %d", rec.Code)
		}
		blob.statErr = errors.New("stat fail")
		if rec := callParsePDF(p, validReq, nil); rec.Code != http.StatusInternalServerError {
			t.Fatalf("stat 异常期望 500，得到 %d", rec.Code)
		}
		blob.statErr, blob.statSize = nil, (64<<20)+1
		if rec := callParsePDF(p, validReq, nil); rec.Code != http.StatusBadRequest {
			t.Fatalf("stat 超大期望 400，得到 %d", rec.Code)
		}
		blob.statSize = int64(len(rawPDF))
		// 占满 pdfSlots。
		for range maxConcurrentPDFParses {
			p.pdfSlots <- struct{}{}
		}
		if rec := callParsePDF(p, validReq, nil); rec.Code != http.StatusTooManyRequests {
			t.Fatalf("pdfSlots 已满期望 429，得到 %d", rec.Code)
		}
		for range maxConcurrentPDFParses {
			<-p.pdfSlots
		}
		// 内存预算不足（MaxInstanceBytes=5 < len(rawPDF)）。
		if rec := callParsePDF(p, validReq, nil); rec.Code != http.StatusTooManyRequests {
			t.Fatalf("内存预算不足期望 429，得到 %d", rec.Code)
		}
		p.mem = newByteBudget((1 << 20) + paddleOCRMaxResultBytes)
		blob.openErr = errors.New("open fail")
		if rec := callParsePDF(p, validReq, nil); rec.Code != http.StatusNotFound {
			t.Fatalf("Open 失败期望 404，得到 %d", rec.Code)
		}
		blob.openErr = nil
		blob.raw = []byte("%PDF-corrupt")
		if rec := callParsePDF(p, validReq, nil); rec.Code != http.StatusBadRequest {
			t.Fatalf("摘要不匹配期望 400，得到 %d", rec.Code)
		}
	})
}

func TestParsePDFCacheAndParserErrors(t *testing.T) {
	rawPDF := []byte("%PDF-1.4 cache-test")
	sha := fmt.Sprintf("%x", sha256.Sum256(rawPDF))
	reuseHeader := map[string]string{"X-Zhixin-PDF-Reuse": "1"}

	// lockPDF 在等待锁期间上下文取消。
	p := newUnitPDFProxy(config.LLMConfig{}, &stubPDFQuota{})
	unlock, err := p.lockPDF(t.Context(), sha)
	if err != nil {
		t.Fatal(err)
	}
	cctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := p.lockPDF(cctx, sha); !errors.Is(err, context.Canceled) {
		t.Fatalf("等待锁取消应返回 Canceled，得到 %v", err)
	}
	unlock()
	if _, err := p.lockPDF(cctx, sha); !errors.Is(err, context.Canceled) {
		t.Fatalf("锁空闲时已取消的请求仍取得解析权，得到 %v", err)
	}

	// pdfProfile 在 hostedPDFParser 存在时包含 paddleocr 与模型名。
	p.hostedPDFParser = newPaddleOCRHostedParser("tok", http.DefaultClient, 0)
	if prof := p.pdfProfile(); len(prof) != 64 {
		t.Fatalf("pdfProfile 应返回 64 位摘要，得到 %q", prof)
	}
	p.hostedPDFParser = nil

	// 缓存报错分支：ErrPDFRangeTooLarge (413)、普通错误 (503)、缺页段 > 32 (413)。
	blob := &stubPDFBlob{raw: rawPDF, readErrC: ErrPDFRangeTooLarge}
	q := &stubPDFQuota{}
	p = newUnitPDFProxy(config.LLMConfig{PDFParserPageMicroYuan: 10}, q)
	p.SetPDFParser(blob, nil, stubPDFParser{fn: func(context.Context, int, int) (PdfParsedOutput, error) { return PdfParsedOutput{}, nil }})
	if rec := callParsePDF(p, api.PdfParseRequest{Sha256: sha, PageFrom: 1, PageTo: 2}, reuseHeader); rec.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("RangeTooLarge 期望 413，得到 %d", rec.Code)
	}
	blob.readErrC = errors.New("cache down")
	if rec := callParsePDF(p, api.PdfParseRequest{Sha256: sha, PageFrom: 1, PageTo: 2}, reuseHeader); rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("缓存故障期望 503，得到 %d", rec.Code)
	}
	blob.readErrC = nil
	for n := 2; n <= 66; n += 2 {
		blob.cachePages = append(blob.cachePages, CachedPDFPage{Number: n, Content: "hit"})
	}
	if rec := callParsePDF(p, api.PdfParseRequest{Sha256: sha, PageFrom: 1, PageTo: 67}, reuseHeader); rec.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("缺页段超过 32 期望 413，得到 %d", rec.Code)
	}

	// 额度预留失败（429 / 500）。
	blob.cachePages = nil
	q.reserveErr = &QuotaExceededError{Reason: QuotaReasonPoints}
	if rec := callParsePDF(p, api.PdfParseRequest{Sha256: sha, PageFrom: 1, PageTo: 1}, reuseHeader); rec.Code != http.StatusTooManyRequests {
		t.Fatalf("额度不足期望 429，得到 %d", rec.Code)
	}
	q.reserveErr = errors.New("quota db down")
	if rec := callParsePDF(p, api.PdfParseRequest{Sha256: sha, PageFrom: 1, PageTo: 1}, reuseHeader); rec.Code != http.StatusInternalServerError {
		t.Fatalf("预留错误期望 500，得到 %d", rec.Code)
	}

	// 前序页段成功、后续页段失败：保存前序缓存，并按 404/502 返回。
	q.reserveErr, q.settleErr = nil, errors.New("settle err")
	blob.cachePages = []CachedPDFPage{{Number: 2, Content: "cached"}}
	blob.saveErr = errors.New("save warn")
	p.SetPDFParser(blob, nil, stubPDFParser{fn: func(_ context.Context, first, _ int) (PdfParsedOutput, error) {
		if first == 1 {
			return PdfParsedOutput{Pages: []api.PdfParsePage{{PageNo: 1, Content: "p1"}}}, nil
		}
		return PdfParsedOutput{}, errPDFBlobNotFound
	}})
	if rec := callParsePDF(p, api.PdfParseRequest{Sha256: sha, PageFrom: 1, PageTo: 3}, reuseHeader); rec.Code != http.StatusNotFound {
		t.Fatalf("errPDFBlobNotFound 期望 404，得到 %d", rec.Code)
	}
	if len(blob.saved) != 1 || blob.saved[0].Number != 1 || q.settled != 0 {
		t.Fatalf("前序页段应已缓存且按 0 结算: saved=%d settled=%d", len(blob.saved), q.settled)
	}
	p.SetPDFParser(blob, nil, stubPDFParser{fn: func(context.Context, int, int) (PdfParsedOutput, error) {
		return PdfParsedOutput{}, errors.New("boom")
	}})
	if rec := callParsePDF(p, api.PdfParseRequest{Sha256: sha, PageFrom: 1, PageTo: 1}, nil); rec.Code != http.StatusBadGateway {
		t.Fatalf("上游解析失败期望 502，得到 %d", rec.Code)
	}
}

func TestPDFHelpersAndHTTPParserErrors(t *testing.T) {
	// effectivePDFParser 覆盖 hosted 与 publicClient 分支。
	p := newUnitPDFProxy(config.LLMConfig{PDFParserURL: "https://pdf.example/parse"}, &stubPDFQuota{})
	p.publicClient = http.DefaultClient
	hp, ok := p.effectivePDFParser().(httpPDFParser)
	if !ok || hp.client != p.publicClient {
		t.Fatalf("有 publicClient 时应使用 publicClient，得到 %T", p.effectivePDFParser())
	}
	p.hostedPDFParser = newPaddleOCRHostedParser("tok", http.DefaultClient, 0)
	if p.effectivePDFParser() != p.hostedPDFParser {
		t.Fatal("配置了 hostedPDFParser 时应优先返回它")
	}

	// ingestPDFImages / filterDownloadablePDFImages / decodePDFImages。
	validImg := []byte("img-bytes")
	validHash := fmt.Sprintf("%x", sha256.Sum256(validImg))
	p.SetPDFParser(&stubPDFBlob{statErr: blobs.ErrNotFound}, stubImageSink{err: errors.New("disk full")}, nil)
	p.ingestPDFImages(t.Context(), "u1", map[string][]byte{
		"bad":     validImg,
		validHash: validImg,
	})
	empty := "   "
	pages := []api.PdfParsePage{{PageNo: 1, ImageHash: &empty}, {PageNo: 2, ImageHash: &validHash}}
	p.filterDownloadablePDFImages(t.Context(), "u1", pages)
	if pages[0].ImageHash != nil || pages[1].ImageHash != nil {
		t.Fatalf("空哈希与不存在的附件都应清空 image_hash: %+v", pages)
	}

	decoded := decodePDFImages(map[string]string{
		"bad":                   base64.StdEncoding.EncodeToString(validImg),
		strings.Repeat("a", 64): "!!!not-base64!!!",
		fmt.Sprintf("%x", sha256.Sum256([]byte("x"))): base64.StdEncoding.EncodeToString([]byte("y")),
		validHash: base64.StdEncoding.EncodeToString(validImg),
	})
	if len(decoded) != 1 || !bytes.Equal(decoded[validHash], validImg) {
		t.Fatalf("应仅保留摘要一致的合法页图，得到 %v", decoded)
	}
	if !httpx.ValidSHA256(validHash) {
		t.Fatal("validHash 应合法")
	}

	// httpPDFParser.ParsePDF 错误分支。
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer k1" {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		_, _ = w.Write([]byte("{not-json"))
	}))
	defer srv.Close()
	client := httpPDFParser{url: srv.URL, client: srv.Client()}
	if _, err := client.ParsePDF(t.Context(), "u1", validHash, bytes.NewReader(nil), (64<<20)+1, 1, 1); err == nil {
		t.Fatal("size > 64MiB 应失败")
	}
	if _, err := client.ParsePDF(t.Context(), "u1", validHash, iotest.ErrReader(errors.New("rd")), 1, 1, 1); err == nil {
		t.Fatal("读取失败应返回错误")
	}
	if _, err := (httpPDFParser{url: "://bad", client: srv.Client()}).ParsePDF(t.Context(), "u1", validHash, bytes.NewReader([]byte("a")), 1, 1, 1); err == nil {
		t.Fatal("非法 URL 应失败")
	}
	if _, err := client.ParsePDF(t.Context(), "u1", validHash, bytes.NewReader([]byte("a")), 1, 1, 1); err == nil || !strings.Contains(err.Error(), "401") {
		t.Fatalf("非 200 应失败，得到 %v", err)
	}
	client.key = "k1"
	if _, err := client.ParsePDF(t.Context(), "u1", validHash, bytes.NewReader([]byte("a")), 1, 1, 1); err == nil {
		t.Fatal("非法 JSON 应失败")
	}
}
