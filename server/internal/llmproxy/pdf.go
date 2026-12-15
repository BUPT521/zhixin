package llmproxy

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// PdfBlobReader 提供只读附件查询与打开能力，由 blobs.Store 满足。
type PdfBlobReader interface {
	Stat(ctx context.Context, userID, sha string) (int64, error)
	Open(ctx context.Context, userID, sha string) (io.ReadCloser, int64, error)
}

// PdfParsedOutput 是云端 PDF 解析后端返回的标准化分页结果与实际成本。
type PdfParsedOutput struct {
	Title         string
	OutlineJSON   string
	PageCount     int
	Pages         []api.PdfParsePage
	CostMicroYuan int64
}

// PdfParser 定义可插拔的云端 PDF 解析执行器（外部 HTTP 服务或测试替身）。
type PdfParser interface {
	ParsePDF(ctx context.Context, userID, sha256 string, title string, pdfBytes io.Reader, size int64) (PdfParsedOutput, error)
}

var errPDFBlobNotFound = errors.New("pdf blob not found")

// SetPDFParser 注入附件存储与可选的自定义 PDF 解析后端。
func (p *Proxy) SetPDFParser(blobs PdfBlobReader, parser PdfParser) {
	p.pdfBlobs = blobs
	p.pdfParser = parser
}

// ParsePDF 处理 POST /v1/materials/pdf/parse：核对邮箱验证状态、预留积分、调用云端
// 解析后端并结算 KindPDF 用量。未配置解析后端时返回 503，不扣减积分。
func (p *Proxy) ParsePDF(w http.ResponseWriter, r *http.Request) {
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
	if !httpx.DecodeJSON(w, r, 1<<20, &in) {
		return
	}
	sha := strings.TrimSpace(in.Sha256)
	if !httpx.ValidSHA256(sha) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "sha256 must be 64 lowercase hex characters")
		return
	}
	if in.EstimatedPages != nil && (*in.EstimatedPages < 1 || *in.EstimatedPages > 5000) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "estimated_pages: 1 to 5000")
		return
	}

	parser := p.effectivePDFParser()
	if p.pdfBlobs == nil || parser == nil {
		httpx.WriteProblem(w, r, http.StatusServiceUnavailable, httpx.CodeUnavailable,
			"cloud pdf parser is not configured on this server")
		return
	}

	size, err := p.pdfBlobs.Stat(r.Context(), pr.UserID, sha)
	if err != nil {
		if strings.Contains(strings.ToLower(err.Error()), "不存在") || strings.Contains(strings.ToLower(err.Error()), "not found") {
			httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "pdf attachment is not uploaded for this account")
			return
		}
		httpx.WriteInternal(w, r, p.log, err)
		return
	}

	estimatedPages := int64(1)
	if in.EstimatedPages != nil {
		estimatedPages = int64(*in.EstimatedPages)
	} else if size > 0 {
		estimatedPages = min(max(1, (size+65535)/65536), 500)
	}
	perPage := max(int64(0), p.cfg.PDFParserPageMicroYuan)
	want := estimatedPages * perPage

	day := p.day()
	reserved, err := p.quota.Reserve(r.Context(), pr.UserID, day, KindPDF, pr.KeyID, want)
	if err != nil {
		if errors.Is(err, ErrQuotaExceeded) {
			p.writeQuotaExceeded(w, r, pr.UserID, day, KindPDF, quotaReasonOf(err))
			return
		}
		httpx.WriteInternal(w, r, p.log, err)
		return
	}

	rc, objSize, err := p.pdfBlobs.Open(r.Context(), pr.UserID, sha)
	if err != nil {
		p.settlePDF(pr.UserID, day, pr.KeyID, reserved, 0, true)
		httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "pdf attachment could not be opened")
		return
	}
	defer rc.Close()

	fallbackTitle := strings.TrimSpace(httpx.Deref(in.Title, ""))
	out, parseErr := parser.ParsePDF(r.Context(), pr.UserID, sha, fallbackTitle, rc, objSize)
	if parseErr != nil {
		p.settlePDF(pr.UserID, day, pr.KeyID, reserved, 0, true)
		if r.Context().Err() != nil {
			return
		}
		if errors.Is(parseErr, errPDFBlobNotFound) {
			httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "pdf attachment missing")
			return
		}
		httpx.WriteProblem(w, r, http.StatusBadGateway, httpx.CodeUpstreamFailed, "cloud pdf parser request failed")
		return
	}

	pages := out.Pages
	if pages == nil {
		pages = []api.PdfParsePage{}
	}
	pageCount := out.PageCount
	if pageCount <= 0 {
		pageCount = len(pages)
	}
	actualCost := out.CostMicroYuan
	if actualCost <= 0 && pageCount > 0 {
		actualCost = int64(pageCount) * perPage
	}
	p.settlePDF(pr.UserID, day, pr.KeyID, reserved, actualCost, false)

	title := strings.TrimSpace(out.Title)
	if title == "" {
		title = fallbackTitle
	}
	if title == "" {
		title = "未命名 PDF 材料"
	}
	outlineJSON := strings.TrimSpace(out.OutlineJSON)
	if outlineJSON == "" {
		outlineJSON = "[]"
	}
	httpx.WriteJSON(w, http.StatusOK, api.PdfParseResult{
		Title:       title,
		OutlineJson: outlineJSON,
		PageCount:   pageCount,
		Pages:       pages,
		CostPoints:  MicroYuanToTenthPoints(actualCost, p.cfg.MicroYuanPerPoint),
	})
}

func (p *Proxy) settlePDF(userID, day, keyID string, reserved, actual int64, failed bool) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := p.quota.Settle(ctx, userID, day, KindPDF, keyID, reserved, actual, Usage{}, attemptOf(failed)); err != nil {
		p.log.Error("settle pdf quota failed", "user_id", userID, "error", err)
	}
}

func (p *Proxy) effectivePDFParser() PdfParser {
	if p.pdfParser != nil {
		return p.pdfParser
	}
	if p.cfg.PDFParserURL == "" {
		return nil
	}
	client := p.client
	if p.publicClient != nil {
		client = p.publicClient
	}
	return httpPDFParser{
		url:    p.cfg.PDFParserURL,
		key:    p.cfg.PDFParserKey,
		client: client,
	}
}

type httpPDFParser struct {
	url    string
	key    string
	client *http.Client
}

func (h httpPDFParser) ParsePDF(ctx context.Context, _ string, sha256 string, title string, pdfBytes io.Reader, _ int64) (PdfParsedOutput, error) {
	raw, err := io.ReadAll(io.LimitReader(pdfBytes, 64<<20))
	if err != nil {
		return PdfParsedOutput{}, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, h.url, bytes.NewReader(raw))
	if err != nil {
		return PdfParsedOutput{}, err
	}
	req.Header.Set("Content-Type", "application/pdf")
	req.Header.Set("X-Content-SHA256", sha256)
	if title != "" {
		req.Header.Set("X-Document-Title", title)
	}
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
		Title         string             `json:"title"`
		OutlineJSON   string             `json:"outline_json"`
		PageCount     int                `json:"page_count"`
		Pages         []api.PdfParsePage `json:"pages"`
		CostMicroYuan int64              `json:"cost_micro_yuan"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 32<<20)).Decode(&payload); err != nil {
		return PdfParsedOutput{}, err
	}
	return PdfParsedOutput{
		Title:         payload.Title,
		OutlineJSON:   payload.OutlineJSON,
		PageCount:     payload.PageCount,
		Pages:         payload.Pages,
		CostMicroYuan: payload.CostMicroYuan,
	}, nil
}
