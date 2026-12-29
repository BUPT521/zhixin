package llmproxy

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
)

func TestParsePDFRangesStopsBeforeNextUnsplitRangeOnCancel(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	var parsed, saved []pdfRange
	parser := stubPDFParser{fn: func(_ context.Context, first, last int) (PdfParsedOutput, error) {
		parsed = append(parsed, pdfRange{first, last})
		cancel()
		return PdfParsedOutput{}, nil
	}}
	spans := []pdfRange{{1, 2}, {4, 5}}
	err := parsePDFRanges(ctx, parser, "u", "hash", "", nil, spans, func(span pdfRange, _ PdfParsedOutput) error {
		saved = append(saved, span)
		return nil
	}, nil)
	if !errors.Is(err, context.Canceled) || len(parsed) != 1 || len(saved) != 1 || saved[0] != spans[0] {
		t.Fatalf("parsed=%v saved=%v err=%v", parsed, saved, err)
	}
}

func TestPhysicalSubset(t *testing.T) {
	python := os.Getenv("ZHIXIN_PDF_PYTHON")
	if python == "" {
		t.Skip("set ZHIXIN_PDF_PYTHON to the PDF worker interpreter")
	}
	source := filepath.Join(t.TempDir(), "book.pdf")
	cmd := exec.Command(python, "-I", "-c", `import sys,pypdfium2 as pdf
with pdf.PdfDocument.new() as doc:
    for i in range(5):
        doc.new_page(300+i,400)
    doc.save(sys.argv[1])`, source)
	if data, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("%v %s", err, data)
	}
	up := newPaddleTestUpstream(t)
	up.pages = map[int]string{1: "three", 2: "four"}
	var out PdfParsedOutput
	var end int
	err := parsePDFRanges(t.Context(), up.parser(), "u", "hash", source, nil, []pdfRange{{3, 4}}, func(span pdfRange, result PdfParsedOutput) error { end = span.last; out = result; return nil }, nil)
	if err != nil || end != 4 || len(out.Pages) != 2 || out.Pages[0].PageNo != 3 || out.Pages[1].PageNo != 4 {
		t.Fatalf("%v %+v", err, out)
	}
	sub := up.submissionSnapshot()[0]
	if sub.pageRanges != "1-2" {
		t.Fatal(sub.pageRanges)
	}
	if err := os.WriteFile(source, sub.file, 0600); err != nil {
		t.Fatal(err)
	}
	cmd = exec.Command(python, "-I", "-c", `import sys,pypdfium2 as pdf
with pdf.PdfDocument(sys.argv[1]) as doc:
    assert [page.get_width() for page in doc]==[302,303]`, source)
	if data, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("%v %s", err, data)
	}
	if _, err := os.Stat(source + ".part-3"); !os.IsNotExist(err) {
		t.Fatal("temporary subset left behind")
	}
}

type concurrencyTrackingParser struct {
	active, peak atomic.Int32
	firstReady   chan struct{}
}

func (p *concurrencyTrackingParser) ParsePDF(ctx context.Context, _, _ string, input io.Reader, _ int64, _, _ int) (PdfParsedOutput, error) {
	cur := p.active.Add(1)
	defer p.active.Add(-1)
	for {
		prev := p.peak.Load()
		if cur <= prev || p.peak.CompareAndSwap(prev, cur) {
			break
		}
	}
	// 切分后的文件都从第 1 页计数。用测试切分器写入的原页码识别分片，
	// 不能用协程进入解析器的先后来推断页码。
	var first int
	if _, err := fmt.Fscanf(input, "%%PDF-1.4\n%%page=%d", &first); err != nil {
		return PdfParsedOutput{}, err
	}
	switch first {
	case 1:
		// 第一页已有结果，等同批失败触发取消后才交给收集器。
		out := PdfParsedOutput{Pages: []api.PdfParsePage{{PageNo: 1, Content: "parsed"}}}
		close(p.firstReady)
		<-ctx.Done()
		return out, nil
	case 2:
		select {
		case <-p.firstReady:
			return PdfParsedOutput{}, errors.New("simulated split failure")
		case <-ctx.Done():
			return PdfParsedOutput{}, ctx.Err()
		}
	default:
		return PdfParsedOutput{}, fmt.Errorf("unexpected page %d", first)
	}
}

func TestParsePDFRangesConcurrencyLimitTwoAndPartialCache(t *testing.T) {
	t.Setenv("TMPDIR", t.TempDir())
	scriptDir := t.TempDir()
	source := filepath.Join(scriptDir, "book.pdf")
	if err := os.WriteFile(source, []byte("%PDF-1.4\nfake"), 0o600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("ZHIXIN_PDF_PYTHON", fakePDFWorkerExecutable(t, false))

	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	parser := &concurrencyTrackingParser{firstReady: make(chan struct{})}
	spans := []pdfRange{{1, 1}, {2, 2}, {3, 3}, {4, 4}}
	var saved []int
	err := parsePDFRanges(ctx, parser, "u", "hash", source, nil, spans, func(span pdfRange, out PdfParsedOutput) error {
		saved = append(saved, span.first)
		return nil
	}, nil)
	if err == nil || !strings.Contains(err.Error(), "simulated split failure") {
		t.Fatalf("expected simulated failure, got %v", err)
	}
	if peak := parser.peak.Load(); peak != 2 {
		t.Fatalf("expected two concurrent parses, observed %d", peak)
	}
	if len(saved) != 1 || saved[0] != 1 {
		t.Fatalf("expected only successful span 1 to be cached, saved=%v", saved)
	}
}

func TestHostedPDFSplitFailureRefundsAndCleansUp(t *testing.T) {
	dir := t.TempDir()
	for _, key := range []string{"TMPDIR", "TMP", "TEMP"} {
		t.Setenv(key, dir)
	}
	// 拆页进程无法启动时不得上传原件，已预留的积分和临时空间都要释放。
	t.Setenv("ZHIXIN_PDF_PYTHON", filepath.Join(dir, "missing-worker"))
	raw := []byte("%PDF-1.4\nlocal-split")
	sum := sha256.Sum256(raw)
	sha := hex.EncodeToString(sum[:])
	quota := &pdfFakeQuota{limit: 50000}
	proxy := newPDFTestProxy(config.LLMConfig{
		PDFParserProvider:      "paddleocr",
		PDFParserPageMicroYuan: 2000,
	}, quota, &pdfFakeBlobs{files: map[string][]byte{sha: raw}}, nil, nil)
	up := newPaddleTestUpstream(t)
	proxy.hostedPDFParser = up.parser()
	rec := callParsePDF(proxy, api.PdfParseRequest{Sha256: sha, PageFrom: 2, PageTo: 2}, nil)
	if rec.Code != http.StatusBadGateway || decodePDFProblem(t, rec).Code != "upstream_failed" ||
		strings.Contains(rec.Body.String(), "missing-worker") || len(up.submissionSnapshot()) != 0 {
		t.Fatalf("拆页失败后响应或上传异常：%d %s", rec.Code, rec.Body.String())
	}
	if len(quota.settles) != 1 || quota.settles[0].reserved != 50000 || quota.used != 0 || quota.reserved != 0 {
		t.Fatalf("拆页失败后未按零结算：%+v", quota)
	}
	if files, err := os.ReadDir(dir); err != nil || len(files) != 0 || proxy.mem.inUse() != 0 {
		t.Fatalf("未释放临时资源：files=%v err=%v memory=%d", files, err, proxy.mem.inUse())
	}
}

func TestParsePDFHostedCacheHitOnlyReservesResults(t *testing.T) {
	raw := []byte("%PDF-1.4\nshared-page")
	sum := sha256.Sum256(raw)
	req := api.PdfParseRequest{Sha256: hex.EncodeToString(sum[:]), PageFrom: 1, PageTo: 1}
	blob := &stubPDFBlob{raw: raw, cachePages: []CachedPDFPage{{Number: 1, Content: "cached page"}}}
	quota := &pdfFakeQuota{limit: 200000}
	proxy := newPDFTestProxy(config.LLMConfig{
		PDFParserProvider:      "paddleocr",
		PaddleOCRToken:         "tok",
		PDFParserPageMicroYuan: 2000,
		MaxInstanceBytes:       paddleOCRMaxResultBytes,
	}, quota, blob, nil, nil)
	headers := map[string]string{"X-Zhixin-PDF-Reuse": "1"}
	rec := callParsePDF(proxy, req, headers)
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), "cached page") {
		t.Fatalf("整段命中时一份结果预算应足够，得到 %d %s", rec.Code, rec.Body.String())
	}
	if proxy.mem.inUse() != 0 || len(quota.reserves) != 0 {
		t.Fatal("缓存命中不应占用积分或遗留内存预留")
	}

	req.PageTo = 2
	proxy.mem = newByteBudget(pdfHostedReserveBytes(int64(len(raw))) - 1)
	rec = callParsePDF(proxy, req, headers)
	if rec.Code != http.StatusTooManyRequests || rec.Header().Get("Retry-After") == "" {
		t.Fatalf("缺页且解析预算不足时应返回 429，得到 %d %s", rec.Code, rec.Body.String())
	}
	if proxy.mem.inUse() != 0 || len(quota.reserves) != 0 {
		t.Fatal("补足预算失败时应释放缓存预算且不预扣积分")
	}
}

func TestParsePDFHostedMemoryBudgetScaling(t *testing.T) {
	// Small PDF reserves 2*size + 3*64 MiB for 2 upload buffers, 2 fetch buffers, and accumulated results.
	small := int64(2 << 20)
	if got, want := pdfHostedReserveBytes(small), int64(2*small+3*paddleOCRMaxResultBytes); got != want {
		t.Fatalf("small hosted reserve = %d, want %d", got, want)
	}
	// 512 MiB textbook caps upload buffers at 2*50 MiB + 3*64 MiB = 292 MiB.
	large := int64(maxPDFSourceBytes)
	if got, want := pdfHostedReserveBytes(large), int64(2*paddleOCRMaxPDFBytes+3*paddleOCRMaxResultBytes); got != want {
		t.Fatalf("512 MiB hosted reserve = %d, want %d", got, want)
	}
	// Two concurrent 50 MiB+ hosted parses cannot both fit in the default 512 MiB budget.
	budget := newByteBudget(512 << 20)
	release, ok := budget.reserve(pdfHostedReserveBytes(large))
	if !ok {
		t.Fatal("first large hosted PDF should fit in 512 MiB")
	}
	if _, ok := budget.reserve(pdfHostedReserveBytes(large)); ok {
		t.Fatal("second concurrent large hosted PDF must not bypass 512 MiB budget")
	}
	release()
	// Verify >512 MiB and 0-byte attachments are rejected before reserving memory.
	sha := strings.Repeat("a", 64)
	cfg := config.LLMConfig{
		DailyMicroYuan:         12000,
		MicroYuanPerPoint:      2000,
		PDFParserPageMicroYuan: 2000,
		PDFParserProvider:      "paddleocr",
		PaddleOCRToken:         "tok",
		MaxInstanceBytes:       512 << 20,
	}
	blobs := &statOnlyPDFBlobs{sizes: map[string]int64{sha: maxPDFSourceBytes + 1}}
	proxy := NewRoutedHandler(cfg, nil, &pdfFakeQuota{limit: 12000}, nil, time.UTC, slog.New(slog.NewTextHandler(io.Discard, nil)))
	proxy.SetPDFParser(blobs, nil, nil)
	rec := callPDFTestHandler(t, proxy, map[string]any{"sha256": sha, "page_from": 1, "page_to": 1})
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 for >512 MiB attachment, got %d %s", rec.Code, rec.Body.String())
	}
	blobs.sizes[sha] = 0
	rec = callPDFTestHandler(t, proxy, map[string]any{"sha256": sha, "page_from": 1, "page_to": 1})
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 for 0-byte attachment, got %d %s", rec.Code, rec.Body.String())
	}
	// Verify exact 512 MiB size passes the guard and rejects only when memory budget is too tight.
	blobs.sizes[sha] = maxPDFSourceBytes
	proxy.mem = newByteBudget(pdfHostedReserveBytes(maxPDFSourceBytes) - 1)
	rec = callPDFTestHandler(t, proxy, map[string]any{"sha256": sha, "page_from": 1, "page_to": 1})
	if rec.Code != http.StatusTooManyRequests {
		t.Fatalf("expected 429 when hosted budget is 1 byte short, got %d %s", rec.Code, rec.Body.String())
	}
	if proxy.mem.inUse() != 0 {
		t.Fatalf("expected 0 leaked bytes, got %d", proxy.mem.inUse())
	}
}

func TestExtractPDFSanitizesStderrAndParsePDFLogsDiagnostics(t *testing.T) {
	cleaned := sanitizePDFDiag("ERROR /tmp/zhixin-pdf-999999 Bearer secret-tok token=abc123 boom")
	for _, forbidden := range []string{"zhixin-pdf-999999", "secret-tok", "abc123"} {
		if strings.Contains(cleaned, forbidden) {
			t.Fatalf("sanitized diag leaked %q: %q", forbidden, cleaned)
		}
	}
	if !strings.Contains(cleaned, "<pdf-tmp>") || !strings.Contains(cleaned, "<redacted>") || !strings.Contains(cleaned, "boom") {
		t.Fatalf("unexpected sanitized diag: %q", cleaned)
	}

	var logBuf bytes.Buffer
	log := slog.New(slog.NewJSONHandler(&logBuf, nil))
	pdfBytes := []byte("%PDF-1.4\ndiag-test")
	sum := sha256.Sum256(pdfBytes)
	sha := hex.EncodeToString(sum[:])
	cfg := config.LLMConfig{
		DailyMicroYuan:         60000,
		MicroYuanPerPoint:      10000,
		PDFParserPageMicroYuan: 2000,
	}
	proxy := NewRoutedHandler(cfg, nil, &pdfFakeQuota{limit: 60000}, nil, time.UTC, log)
	proxy.SetPDFParser(&pdfFakeBlobs{files: map[string][]byte{sha: pdfBytes}}, nil, failingPDFParser{err: errors.New("pdfium crash Bearer my-secret")})
	body, _ := json.Marshal(map[string]any{"sha256": sha, "page_from": 1, "page_to": 1})
	req := httptest.NewRequest(http.MethodPost, "/v1/materials/pdf/parse", bytes.NewReader(body)).WithContext(
		auth.WithPrincipal(context.Background(), auth.Principal{UserID: "u1", ContactVerified: true}),
	)
	rec := httptest.NewRecorder()
	proxy.ParsePDF(rec, req)
	if rec.Code != http.StatusBadGateway {
		t.Fatalf("expected 502, got %d %s", rec.Code, rec.Body.String())
	}
	if strings.Contains(rec.Body.String(), "pdfium") || strings.Contains(rec.Body.String(), "my-secret") {
		t.Fatalf("client response leaked internal diagnostics: %s", rec.Body.String())
	}
	logged := logBuf.String()
	if !strings.Contains(logged, "pdf parse failed") || strings.Contains(logged, "pdfium crash") || strings.Contains(logged, "my-secret") {
		t.Fatalf("expected sanitized diagnostic log, got: %s", logged)
	}

	// Verify extractPDF captures and sanitizes worker stderr on failure.
	t.Setenv("ZHIXIN_PDF_PYTHON", fakePDFWorkerExecutable(t, true))
	target := filepath.Join(t.TempDir(), "part.pdf")
	_, err := extractPDF(t.Context(), "source.pdf", target, 1, 2)
	if err == nil || !strings.Contains(err.Error(), "pdfium oom") || !strings.Contains(err.Error(), "<pdf-tmp>") || strings.Contains(err.Error(), "tok-xyz") {
		t.Fatalf("expected sanitized stderr from extractPDF, got: %v", err)
	}
}

type failingPDFParser struct{ err error }

func (f failingPDFParser) ParsePDF(context.Context, string, string, io.Reader, int64, int, int) (PdfParsedOutput, error) {
	return PdfParsedOutput{}, f.err
}

type statOnlyPDFBlobs struct{ sizes map[string]int64 }

func (s *statOnlyPDFBlobs) Stat(_ context.Context, _, sha string) (int64, error) {
	n, ok := s.sizes[sha]
	if !ok {
		return 0, errors.New("not found")
	}
	return n, nil
}

func (s *statOnlyPDFBlobs) Open(context.Context, string, string) (io.ReadCloser, int64, error) {
	return nil, 0, errors.New("unexpected open")
}

// fakePDFWorkerExecutable compiles a tiny cross-platform helper executable so
// extractPDF's multiline -c argument is passed verbatim without shell escaping,
// and mode works even under extractPDF's stripped environment.
func fakePDFWorkerExecutable(t *testing.T, failStderr bool) string {
	t.Helper()
	dir := t.TempDir()
	src := filepath.Join(dir, "main.go")
	bin := filepath.Join(dir, "worker")
	if os.PathSeparator == '\\' {
		bin += ".exe"
	}
	code := `package main
import "os"
func main() {
	args := os.Args
	if len(args) < 6 || os.Getenv("TMPDIR")=="" {
		os.Exit(3)
	}
	target := args[len(args)-4]
	first := args[len(args)-3]
	if err := os.WriteFile(target, []byte("%PDF-1.4\n%page="+first+"\n"), 0o600); err != nil {
		os.Exit(4)
	}
	_, _ = os.Stdout.WriteString(first + "\n")
}
`
	if failStderr {
		code = `package main
import "os"
func main() {
	_, _ = os.Stderr.WriteString("pdfium oom at /tmp/zhixin-pdf-42 token=tok-xyz\n")
	os.Exit(2)
}
`
	}
	if err := os.WriteFile(src, []byte(code), 0o600); err != nil {
		t.Fatal(err)
	}
	cmd := exec.Command("go", "build", "-o", bin, src)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("build fake pdf worker: %v\n%s", err, out)
	}
	return bin
}

type cancelSiblingParser struct {
	started atomic.Int32
	stopped atomic.Bool
}

func (p *cancelSiblingParser) ParsePDF(ctx context.Context, _, _ string, _ io.Reader, _ int64, _, _ int) (PdfParsedOutput, error) {
	if p.started.Add(1) == 2 {
		return PdfParsedOutput{}, errors.New("first failure")
	}
	select {
	case <-ctx.Done():
		p.stopped.Store(true)
		return PdfParsedOutput{}, ctx.Err()
	case <-time.After(5 * time.Second):
		return PdfParsedOutput{}, errors.New("waited for sibling cancellation")
	}
}

func TestPDFRangeFailureCancelsInFlightSibling(t *testing.T) {
	t.Setenv("ZHIXIN_PDF_PYTHON", fakePDFWorkerExecutable(t, false))
	p := &cancelSiblingParser{}
	source := filepath.Join(t.TempDir(), "book.pdf")
	err := parsePDFRanges(t.Context(), p, "u", "sha", source, nil, []pdfRange{{1, 1}, {2, 2}}, func(pdfRange, PdfParsedOutput) error { return nil }, nil)
	if err == nil || err.Error() != "first failure" || !p.stopped.Load() {
		t.Fatalf("err=%v canceled=%v", err, p.stopped.Load())
	}
}
