package llmproxy

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/BUPT521/zhixin/server/internal/config"
	"io"
	"net/http"
	"os"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/blobs"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

const (
	// maxPDFPageImages 与两个字节上限防止解析后端一次返回过量页图。
	maxPDFPageImages      = 500
	maxPDFPageImageBytes  = 8 << 20
	maxPDFPageImagesBytes = 32 << 20
	// maxConcurrentPDFParses 约束同时把PDF 落盘与切页的解析并发数。
	maxConcurrentPDFParses = 2
	// pdfCacheWriteTimeout 在客户端提前断开时仍给予已识别页结果落盘缓存的时间。
	pdfCacheWriteTimeout = 10 * time.Second
)

// PdfBlobReader 提供只读附件查询与打开能力，由 blobs.Store 满足。
type PdfBlobReader interface {
	Stat(ctx context.Context, userID, sha string) (int64, error)
	Open(ctx context.Context, userID, sha string) (io.ReadCloser, int64, error)
}

// PdfImageSink 把页图字节写入账号附件存储，由 blobs.Service 满足；页图会计入
// 账号附件配额，客户端随后按 image_hash 经 GET /v1/blobs/{sha256} 下载。
type PdfImageSink interface {
	Put(ctx context.Context, userID, sha string, size int64, data io.Reader) error
}

// PdfParsedOutput 是按页精细解析后端返回的标准化分页结果与实际成本。
type PdfParsedOutput struct {
	Pages         []api.PdfParsePage
	CostMicroYuan int64
	// Images 是解析后端随结果返回的页图字节，键为页图 SHA-256；写入附件存储后
	// 对应页的 image_hash 才能被客户端下载。
	Images map[string][]byte
}

// PdfParser 定义可插拔的按页精细解析执行器（外部 HTTP 服务或测试替身）。
// pageFrom 与 pageTo 是 1-based 闭区间，实现方只应处理该范围内的页面。
type PdfParser interface {
	ParsePDF(ctx context.Context, userID, sha256 string, pdfBytes io.Reader, size int64, pageFrom, pageTo int) (PdfParsedOutput, error)
}

var errPDFBlobNotFound = errors.New("pdf blob not found")

// SetPDFParser 注入附件读写与可选的自定义 PDF 解析后端。
func (p *Proxy) SetPDFParser(blobs PdfBlobReader, images PdfImageSink, parser PdfParser) {
	p.pdfBlobs = blobs
	p.pdfImages = images
	p.pdfParser = parser
	p.pdfCache, _ = blobs.(PDFPageCache)
}

// ParsePDF 处理 POST /v1/materials/pdf/parse：核对邮箱验证状态、按未命中页数预留积分、
// 调用云端解析后端精细解析请求页范围并结算 KindPDF 用量。首次导入 PDF 的轻量解析在
// 客户端完成，这里只处理客户端按需请求的页面（ADR-0132）。未配置解析后端时返回 503，
// 不扣减积分。
func (p *Proxy) ParsePDF(w http.ResponseWriter, r *http.Request)    { p.pdfRequest(w, r, false, false) }
func (p *Proxy) EstimatePDF(w http.ResponseWriter, r *http.Request) { p.pdfRequest(w, r, true, false) }
func (p *Proxy) pdfRequest(w http.ResponseWriter, r *http.Request, estimateOnly, imageInput bool) {
	pr := auth.MustPrincipal(r.Context())
	if p.cfg.RequireVerifiedContact && p.verifyContact != nil {
		verified, err := p.verifyContact(r.Context(), pr.UserID)
		if err != nil {
			httpx.WriteInternal(w, r, p.log, err)
			return
		}
		if !verified {
			httpx.WriteProblem(w, r, http.StatusForbidden, httpx.CodeContactUnverified,
				"verify one of your sign-in identities on the account page to use cloud PDF parsing")
			return
		}
	}
	if !p.acquireConcurrency(pr.UserID, false) {
		httpx.TooMany(w, r, 1)
		return
	}
	defer p.releaseConcurrency(pr.UserID, false)

	var in api.PdfParseRequest
	if !imageInput {
		if !httpx.DecodeJSON(w, r, 1<<20, &in) {
			return
		}
		in.Sha256 = strings.TrimSpace(in.Sha256)
		if !httpx.ValidSHA256(in.Sha256) {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "sha256 must be 64 lowercase hex characters")
			return
		}
		if in.PageFrom < 1 || in.PageFrom > 5000 {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "page_from: 1 to 5000")
			return
		}
		if in.PageTo < 1 || in.PageTo > 5000 {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "page_to: 1 to 5000")
			return
		}
		if in.PageFrom > in.PageTo {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "page_from must not be greater than page_to")
			return
		}
	}
	p.pdfMu.RLock()
	parser := p.effectivePDFParser()
	hosted := p.pdfParser == nil && p.hostedPDFParser != nil
	profile := p.pdfProfile()
	allowReuse := p.cfg.PDFParserProfile != "off"
	perPage := max(int64(0), p.cfg.PDFParserPageMicroYuan)
	timeout := p.cfg.PDFParserTimeout
	p.pdfMu.RUnlock()
	if (!imageInput && p.pdfBlobs == nil) || parser == nil {
		httpx.WriteProblem(w, r, http.StatusServiceUnavailable, httpx.CodeUnavailable,
			"cloud pdf parser is not configured on this server")
		return
	}

	ctx := r.Context()
	if p.pdfSlots != nil {
		select {
		case p.pdfSlots <- struct{}{}:
			defer func() { <-p.pdfSlots }()
		default:
			httpx.TooMany(w, r, 5)
			return
		}
	}

	var raw []byte
	var statSize int64
	if imageInput {
		// 在解码图片前，先为请求体、光栅与单页编码预留空间。生成的 PDF 无需再切页。
		release, ok := p.mem.reserve(80 << 20)
		if !ok {
			httpx.TooMany(w, r, 5)
			return
		}
		defer release()
		var input api.PostV1MaterialsImageParseJSONBody
		if !httpx.DecodeJSON(w, r, 6<<20, &input) {
			return
		}
		page, err := imagePDF(input.Image)
		if err != nil {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "invalid image")
			return
		}
		raw = page
		statSize = int64(len(raw))
		in = api.PdfParseRequest{Sha256: fmt.Sprintf("%x", sha256.Sum256(raw)), PageFrom: 1, PageTo: 1}
		hosted = false
	} else {
		var err error
		statSize, err = p.pdfBlobs.Stat(ctx, pr.UserID, in.Sha256)
		if err != nil {
			if errors.Is(err, blobs.ErrNotFound) {
				httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "pdf attachment is not uploaded for this account")
				return
			}
			httpx.WriteInternal(w, r, p.log, err)
			return
		}
		if statSize <= 0 || statSize > maxPDFSourceBytes || (!hosted && statSize > 64<<20) {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "invalid PDF attachment")
			return
		}
	}
	sha := in.Sha256
	reuse := allowReuse && p.pdfCache != nil && (imageInput || r.Header.Get("X-Zhixin-PDF-Reuse") == "1")
	// 托管原件写入临时文件。复用时先为累计页结果预留内存，确认缺页后才需要上传与拉取缓冲。
	reserveBytes := statSize + paddleOCRMaxResultBytes
	var parseBytes int64
	if hosted {
		reserveBytes = pdfHostedReserveBytes(statSize)
		if reuse {
			parseBytes = reserveBytes - paddleOCRMaxResultBytes
			reserveBytes = paddleOCRMaxResultBytes
		}
	}
	releaseMem, reservedMem := p.mem.reserve(reserveBytes)
	if !reservedMem {
		httpx.TooMany(w, r, 5)
		return
	}
	defer releaseMem()

	if reuse {
		unlock, err := p.lockPDF(ctx, sha)
		if err != nil {
			return
		}
		defer unlock()
	}
	// 只接受当前账号已上传、字节与摘要一致的文件。仅知道摘要不能探测缓存。
	prepStarted := time.Now()
	var source string
	if !imageInput {
		rc, size, err := p.pdfBlobs.Open(ctx, pr.UserID, sha)
		if err != nil {
			httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "pdf attachment could not be opened")
			return
		}
		var readErr error
		hash := sha256.New()
		var n int64
		reader := io.LimitReader(rc, statSize+1)
		if hosted {
			file, err := os.CreateTemp("", "zhixin-pdf-*")
			if err != nil {
				rc.Close()
				httpx.WriteInternal(w, r, p.log, err)
				return
			}
			source = file.Name()
			defer os.Remove(source)
			n, readErr = io.Copy(io.MultiWriter(hash, file), reader)
			if err := file.Close(); err != nil && readErr == nil {
				readErr = err
			}
		} else {
			raw, readErr = io.ReadAll(io.TeeReader(reader, hash))
			n = int64(len(raw))
		}
		rc.Close()
		if readErr != nil || n != size || size != statSize || fmt.Sprintf("%x", hash.Sum(nil)) != sha {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "invalid PDF attachment")
			return
		}

	}
	pages := make(map[int]CachedPDFPage)
	var total int
	if reuse {
		cached, err := p.pdfCache.ReadPDFPages(ctx, sha, profile, in.PageFrom, in.PageTo)
		if errors.Is(err, ErrPDFRangeTooLarge) {
			httpx.WriteProblem(w, r, http.StatusRequestEntityTooLarge, httpx.CodePayloadTooLarge, "request a smaller PDF page range")
			return
		}
		if err != nil {
			// 查询故障时不能把原本免费的请求改成付费请求。
			httpx.WriteProblem(w, r, http.StatusServiceUnavailable, httpx.CodeUnavailable, "PDF cache unavailable")
			return
		}
		for _, page := range cached {
			if page.Number >= in.PageFrom && page.Number <= in.PageTo && strings.TrimSpace(page.Content) != "" {
				total += pdfPageBytes(page)
				if total > paddleOCRMaxResultBytes {
					httpx.WriteProblem(w, r, http.StatusRequestEntityTooLarge, httpx.CodePayloadTooLarge, "request a smaller PDF page range")
					return
				}
				pages[page.Number] = page
			}
		}
		if !estimateOnly {
			p.metrics.AddPDFCachePages(len(pages), (in.PageTo-in.PageFrom+1)-len(pages))
		}
	}
	newPages := int64(in.PageTo - in.PageFrom + 1 - len(pages))
	if estimateOnly {
		store, ok := p.quota.(TariffStore)
		if !ok {
			httpx.WriteProblem(w, r, 503, httpx.CodeUnavailable, "tariff unavailable")
			return
		}
		price, err := store.CurrentTariff(ctx)
		if err != nil {
			httpx.WriteInternal(w, r, p.log, err)
			return
		}
		httpx.WriteJSON(w, 200, map[string]any{"new_pages": newPages, "reused_pages": len(pages), "max_points": float64(newPages) * price.PdfPagePoints})
		return
	}
	missing := missingPDFRanges(in.PageFrom, in.PageTo, pages)
	if len(missing) > 32 {
		httpx.WriteProblem(w, r, http.StatusRequestEntityTooLarge, httpx.CodePayloadTooLarge, "request a smaller PDF page range")
		return
	}
	if len(missing) == 0 {
		httpx.WriteJSON(w, http.StatusOK, api.PdfParseResult{Pages: p.deliverPDF(ctx, pr.UserID, in.PageFrom, in.PageTo, pages)})
		return
	}

	if parseBytes > 0 {
		releaseParse, ok := p.mem.reserve(parseBytes)
		if !ok {
			httpx.TooMany(w, r, 5)
			return
		}
		defer releaseParse()
	}
	r, day, ok := p.priceRequest(w, r, "pdf", "pdf", in, false)
	if !ok {
		return
	}
	task := r.Context().Value(priceKey{}).(*pricedTask)
	want := newPages * pageUnits(task.prices)
	task.quoted = want
	a := task.Accounting
	a.AttemptNo = 1
	a.ProviderID = "pdf"
	a.Route = "pdf"
	a.ProcurementVersion = strconv.FormatInt(perPage, 10)
	a.ProviderReserved = newPages * perPage
	reservation := WithReservation(r.Context())
	a.AttemptID = ReservationID(reservation)
	reservation = WithAccounting(reservation, a)
	reserved, err := p.quota.Reserve(reservation, pr.UserID, day, KindPDF, pr.KeyID, want)
	if err != nil {
		if errors.Is(err, ErrTaskConflict) {
			writeTaskConflict(w, r)
			return
		}
		if errors.Is(err, ErrQuotaExceeded) {
			p.writeQuotaExceeded(w, r, pr.UserID, day, KindPDF, quotaReasonOf(err))
			return
		}
		httpx.WriteInternal(w, r, p.log, err)
		return
	}
	var fresh []CachedPDFPage
	parseCtx := ctx
	if timeout > 0 {
		var cancel context.CancelFunc
		parseCtx, cancel = context.WithTimeout(ctx, timeout)
		defer cancel()
	}
	tooLarge := errors.New("PDF results too large")
	parseStarted := time.Now()
	prepareDur := parseStarted.Sub(prepStarted)
	cachedPages := len(pages)
	a.CostStatus = "reported"
	parseErr := parsePDFRanges(parseCtx, parser, pr.UserID, sha, source, raw, missing, func(span pdfRange, out PdfParsedOutput) error {
		// A supplier may bill a page even when it has no usable text.
		if out.CostMicroYuan > 0 && out.CostMicroYuan <= int64(span.last-span.first+1)*100_000_000 {
			a.ProviderActual += out.CostMicroYuan
		} else {
			a.ProviderActual += int64(span.last-span.first+1) * perPage
			a.CostStatus = "estimated"
		}
		before := len(fresh)
		for _, page := range filterPDFPages(out.Pages, span.first, span.last) {
			item := parsedPDFPage(page, out.Images)
			if imageInput {
				// 图片由客户端保留，识别只需要正文。
				item.Image = nil
			}
			total += pdfPageBytes(item)
			if total > paddleOCRMaxResultBytes {
				return tooLarge
			}
			pages[item.Number] = item
			fresh = append(fresh, item)
		}
		if reuse && len(fresh) > before {
			p.savePDFCache(ctx, sha, profile, fresh[before:])
		}
		return nil
	}, p.log)
	parseDur := time.Since(parseStarted)
	a.LatencyMS = parseDur.Milliseconds()
	a.Outcome = "success"
	if len(fresh) == 0 {
		a.Outcome = "failed"
	}
	if parseErr != nil {
		a.Outcome = "failed"
		a.CostStatus = "unknown"
	}
	// 解析完成后仍可能取消。已缓存的页面与上游成本保留，未交付的结果不扣用户积分。
	var resultPages []api.PdfParsePage
	if parseErr == nil {
		if ctx.Err() == nil {
			resultPages = p.deliverPDF(ctx, pr.UserID, in.PageFrom, in.PageTo, pages)
		}
		if parseErr = ctx.Err(); parseErr != nil {
			a.Outcome = "canceled"
		}
	}
	reservation = WithAccounting(reservation, a)
	if parseErr != nil {
		p.settlePDF(reservation, pr.UserID, day, pr.KeyID, reserved, 0, true)
		if p.log != nil {
			stage := pdfErrorStage(parseErr)
			switch {
			case errors.Is(parseErr, tooLarge):
				stage = "result_too_large"
			case errors.Is(parseErr, errPDFBlobNotFound):
				stage = "blob_missing"
			}
			p.log.Warn("pdf parse failed",
				"request_id", httpx.RequestIDFrom(ctx),
				"page_from", in.PageFrom,
				"page_to", in.PageTo,
				"missing_ranges", len(missing),
				"hosted", hosted,
				"stage", stage,
				"prepare_ms", prepareDur.Milliseconds(),
				"parse_ms", parseDur.Milliseconds(),
				"total_ms", time.Since(prepStarted).Milliseconds(),
				"duration", parseDur,
				"client_canceled", ctx.Err() != nil,
				"error_class", fmt.Sprintf("%T", parseErr),
			)
		}
		if ctx.Err() != nil {
			return
		}
		switch {
		case errors.Is(parseErr, tooLarge):
			httpx.WriteProblem(w, r, http.StatusRequestEntityTooLarge, httpx.CodePayloadTooLarge, "request a smaller PDF page range")
		case errors.Is(parseErr, errPDFBlobNotFound):
			httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "pdf attachment missing")
		default:
			httpx.WriteProblem(w, r, http.StatusBadGateway, httpx.CodeUpstreamFailed, "cloud pdf parser request failed")
		}
		return
	}
	actualCost := int64(len(fresh)) * pageUnits(task.prices)

	if p.log != nil {
		p.log.Info("pdf parse completed",
			"request_id", httpx.RequestIDFrom(ctx),
			"page_from", in.PageFrom,
			"page_to", in.PageTo,
			"cached_pages", cachedPages,
			"fresh_pages", len(fresh),
			"missing_ranges", len(missing),
			"hosted", hosted,
			"prepare_ms", prepareDur.Milliseconds(),
			"parse_ms", parseDur.Milliseconds(),
			"total_ms", time.Since(prepStarted).Milliseconds(),
		)
	}
	w.Header().Set("Content-Type", "application/json")
	result := api.PdfParseResult{Pages: resultPages, CostPoints: float64(actualCost) / float64(config.PointUnits)}
	if err := json.NewEncoder(w).Encode(result); err != nil {
		a.Outcome = "canceled"
		actualCost = 0
		reservation = WithAccounting(reservation, a)
	}
	p.settlePDF(reservation, pr.UserID, day, pr.KeyID, reserved, actualCost, false)
}

// filterPDFPages 只保留 page_no 落在 [pageFrom, pageTo] 内的页，同一页码只保留
// 上游最先返回的非空正文，并按页码升序输出。没有可用页时返回空切片而非 nil，让响应
// 始终序列化为数组。
func filterPDFPages(pages []api.PdfParsePage, pageFrom, pageTo int) []api.PdfParsePage {
	out := make([]api.PdfParsePage, 0, len(pages))
	seen := make(map[int]struct{}, len(pages))
	for _, page := range pages {
		if page.PageNo < pageFrom || page.PageNo > pageTo || strings.TrimSpace(page.Content) == "" {
			continue
		}
		if _, ok := seen[page.PageNo]; ok {
			continue
		}
		seen[page.PageNo] = struct{}{}
		out = append(out, page)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].PageNo < out[j].PageNo })
	return out
}

// ingestPDFImages 把解析后端返回的页图字节写入账号附件存储，单个与合计都有
// 上限；写入失败只记日志并跳过这一张，页结果仍照常交付。
func (p *Proxy) ingestPDFImages(ctx context.Context, userID string, images map[string][]byte) {
	if p.pdfImages == nil || len(images) == 0 {
		return
	}
	var total int64
	stored := 0
	for hash, data := range images {
		if stored >= maxPDFPageImages || total+int64(len(data)) > maxPDFPageImagesBytes {
			break
		}
		if !httpx.ValidSHA256(hash) || len(data) == 0 || len(data) > maxPDFPageImageBytes {
			continue
		}
		if err := p.pdfImages.Put(ctx, userID, hash, int64(len(data)), bytes.NewReader(data)); err != nil {
			if p.log != nil {
				p.log.Warn("store pdf page image failed", "user_id", userID, "sha256", hash, "error", err)
			}
			continue
		}
		stored++
		total += int64(len(data))
	}
}

// filterDownloadablePDFImages 只保留该账号附件存储里确实存在、客户端可以按
// GET /v1/blobs/{sha256} 拿到并使用 SHA-256 校验的页图哈希。
func (p *Proxy) filterDownloadablePDFImages(ctx context.Context, userID string, pages []api.PdfParsePage) {
	for i := range pages {
		if pages[i].ImageHash == nil {
			continue
		}
		hash := strings.TrimSpace(*pages[i].ImageHash)
		if hash == "" || p.pdfBlobs == nil {
			pages[i].ImageHash = nil
			continue
		}
		if _, err := p.pdfBlobs.Stat(ctx, userID, hash); err != nil {
			pages[i].ImageHash = nil
			continue
		}
		pages[i].ImageHash = &hash
	}
}

func pdfPageBytes(item CachedPDFPage) int {
	return len(item.Content) + len(item.Label) + base64.StdEncoding.EncodedLen(len(item.Image))
}

func pdfHostedReserveBytes(statSize int64) int64 {
	part := min(max(int64(0), statSize), int64(paddleOCRMaxPDFBytes))
	return 2*part + 3*paddleOCRMaxResultBytes
}

func (p *Proxy) settlePDF(reservation context.Context, userID, day, keyID string, reserved, actual int64, failed bool) {
	outcome := "success"
	if failed {
		outcome = "failed"
	}
	p.metrics.IncLLMAttempt(string(KindPDF), outcome, true)
	a, _ := AccountingFrom(reservation)
	p.metrics.AddLLMCostMicroYuan(string(KindPDF), a.ProviderActual)
	ctx, cancel := context.WithTimeout(context.WithoutCancel(reservation), 5*time.Second)
	defer cancel()
	if err := p.quota.Settle(ctx, userID, day, KindPDF, keyID, reserved, actual, Usage{}, attemptOf(failed)); err != nil {
		p.logSettlementFailure(reservation, userID, day, KindPDF, keyID, reserved, actual, err)
	}
}

func (p *Proxy) effectivePDFParser() PdfParser {
	if p.pdfParser != nil {
		return p.pdfParser
	}
	if p.hostedPDFParser != nil {
		return p.hostedPDFParser
	}
	if p.cfg.PDFParserURL == "" {
		return nil
	}
	client := p.client
	if p.publicClient != nil {
		client = p.publicClient
	}
	return httpPDFParser{
		url:     p.cfg.PDFParserURL,
		key:     p.cfg.PDFParserKey,
		client:  client,
		timeout: p.cfg.PDFParserTimeout,
	}
}

type httpPDFParser struct {
	url     string
	key     string
	client  *http.Client
	timeout time.Duration
}

func (p *Proxy) savePDFCache(ctx context.Context, sha, profile string, pages []CachedPDFPage) {
	cacheCtx, cacheCancel := context.WithTimeout(context.WithoutCancel(ctx), pdfCacheWriteTimeout)
	defer cacheCancel()
	if err := p.pdfCache.SavePDFPages(cacheCtx, sha, profile, pages); err != nil {
		p.log.Warn("PDF shared result write failed", "error", err)
	}
}

// ParsePDF 把 PDF 原始字节与请求页范围发送给上游精细解析服务。上游只应处理
// [pageFrom, pageTo] 内的页面；响应中的 pages、images 与 cost_micro_yuan 之外的
// 字段一律忽略。
func (h httpPDFParser) ParsePDF(ctx context.Context, _ string, sha256 string, pdfBytes io.Reader, size int64, pageFrom, pageTo int) (PdfParsedOutput, error) {
	if h.timeout > 0 {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, h.timeout)
		defer cancel()
	}
	const maxUploadBytes = 64 << 20
	if size > maxUploadBytes {
		return PdfParsedOutput{}, fmt.Errorf("pdf exceeds %d bytes", maxUploadBytes)
	}
	bodyReader := pdfBytes
	if _, isBytesReader := pdfBytes.(*bytes.Reader); !isBytesReader {
		raw, err := io.ReadAll(io.LimitReader(pdfBytes, maxUploadBytes+1))
		if err != nil {
			return PdfParsedOutput{}, err
		}
		if len(raw) > maxUploadBytes {
			return PdfParsedOutput{}, fmt.Errorf("pdf exceeds %d bytes", maxUploadBytes)
		}
		bodyReader = bytes.NewReader(raw)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, h.url, bodyReader)
	if err != nil {
		return PdfParsedOutput{}, err
	}
	req.Header.Set("Content-Type", "application/pdf")
	req.Header.Set("X-Content-SHA256", sha256)
	req.Header.Set("X-Page-From", strconv.Itoa(pageFrom))
	req.Header.Set("X-Page-To", strconv.Itoa(pageTo))
	if h.key != "" {
		req.Header.Set("Authorization", "Bearer "+h.key)
	}
	resp, err := h.client.Do(req)
	if err != nil {
		return PdfParsedOutput{}, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return PdfParsedOutput{}, fmt.Errorf("upstream status %d", resp.StatusCode)
	}
	var payload struct {
		Pages         []api.PdfParsePage `json:"pages"`
		CostMicroYuan int64              `json:"cost_micro_yuan"`
		Images        map[string]string  `json:"images"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 64<<20)).Decode(&payload); err != nil {
		return PdfParsedOutput{}, err
	}
	images := decodePDFImages(payload.Images)
	return PdfParsedOutput{
		Pages:         payload.Pages,
		CostMicroYuan: payload.CostMicroYuan,
		Images:        images,
	}, nil
}

// decodePDFImages 解码解析后端返回的 base64 页图，并核对每条字节的 SHA-256 与
// 键一致；不一致或超过上限的条目直接丢弃，交给调用方把对应 image_hash 清空。
func decodePDFImages(raw map[string]string) map[string][]byte {
	if len(raw) == 0 {
		return nil
	}
	out := make(map[string][]byte, len(raw))
	var total int
	for hash, encoded := range raw {
		if len(out) >= maxPDFPageImages || total >= maxPDFPageImagesBytes {
			break
		}
		if !httpx.ValidSHA256(hash) {
			continue
		}
		size := base64.StdEncoding.DecodedLen(len(encoded))
		if size == 0 || size > maxPDFPageImageBytes || total+size > maxPDFPageImagesBytes {
			continue
		}
		data, err := base64.StdEncoding.DecodeString(encoded)
		if err != nil || len(data) == 0 || len(data) > maxPDFPageImageBytes {
			continue
		}
		sum := sha256.Sum256(data)
		if fmt.Sprintf("%x", sum[:]) != hash {
			continue
		}
		out[hash] = data
		total += len(data)
	}
	return out
}
