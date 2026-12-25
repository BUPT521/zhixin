package llmproxy

import (
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"strings"

	"github.com/BUPT521/zhixin/server/internal/api"
)

// 共享解析结果只来自解析器输出；账号附件地址、用户更正和讨论信息不能进入共享表。
type CachedPDFPage struct {
	Number  int    `json:"-"`
	Content string `json:"content"`
	Label   string `json:"label,omitempty"`
	Image   []byte `json:"image,omitempty"`
}

type PDFPageCache interface {
	ReadPDFPages(ctx context.Context, sha, profile string, first, last int) ([]CachedPDFPage, error)
	SavePDFPages(ctx context.Context, sha, profile string, pages []CachedPDFPage) error
}

var ErrPDFRangeTooLarge = errors.New("PDF range too large")

// 每个请求都要独立核对持有权、写入页图和结算，等待者只重读共享解析结果。
func (p *Proxy) lockPDF(ctx context.Context, sha string) (func(), error) {
	for {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		ready := make(chan struct{})
		active, loaded := p.pdfFlights.LoadOrStore(sha, ready)
		if !loaded {
			return func() { p.pdfFlights.Delete(sha); close(ready) }, nil
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-active.(chan struct{}):
		}
	}
}

// paddleOCRFormatVersion 标识托管 PaddleOCR 结果的正文整理格式。
// 改变保留的 Markdown / HTML 表格结构时必须递增，避免旧扁平文本与新结果混用（ADR-0180）。
const paddleOCRFormatVersion = "markdown-v2"

type pdfProfileSpec struct {
	hash     string
	provider string
	url      string
	profile  string
	model    string
	format   string
}

func (p *Proxy) pdfProfileSpec() pdfProfileSpec {
	provider := p.cfg.PDFParserProvider
	if provider == "" && p.hostedPDFParser != nil {
		provider = "paddleocr"
	}
	// paddleocr 模式不读取 PDFParserURL，置空避免残留环境变量污染哈希（ADR-0167）。
	parserURL := p.cfg.PDFParserURL
	if provider == "paddleocr" {
		parserURL = ""
	}
	spec := pdfProfileSpec{
		provider: provider,
		url:      parserURL,
		profile:  p.cfg.PDFParserProfile,
	}
	key := "pdf-page-v1\x00" + provider + "\x00" + parserURL + "\x00" + p.cfg.PDFParserProfile
	if provider == "paddleocr" {
		model := paddleOCRModel
		if p.hostedPDFParser != nil && p.hostedPDFParser.model != "" {
			model = p.hostedPDFParser.model
		}
		spec.model = model
		spec.format = paddleOCRFormatVersion
		key += "\x00" + model + "\x00" + paddleOCRFormatVersion
	}
	spec.hash = fmt.Sprintf("%x", sha256.Sum256([]byte(key)))
	return spec
}

func (p *Proxy) pdfProfile() string {
	return p.pdfProfileSpec().hash
}

type pdfRange struct{ first, last int }

func missingPDFRanges(first, last int, pages map[int]CachedPDFPage) []pdfRange {
	var missing []pdfRange
	for n := first; n <= last; n++ {
		if _, ok := pages[n]; ok {
			continue
		}
		if len(missing) > 0 && missing[len(missing)-1].last == n-1 {
			missing[len(missing)-1].last = n
			continue
		}
		missing = append(missing, pdfRange{n, n})
	}
	return missing
}

func parsedPDFPage(page api.PdfParsePage, images map[string][]byte) CachedPDFPage {
	result := CachedPDFPage{Number: page.PageNo, Content: page.Content}
	if page.Label != nil {
		result.Label = *page.Label
	}
	if page.ImageHash != nil {
		hash := strings.TrimSpace(*page.ImageHash)
		if raw := images[hash]; len(raw) > 0 && len(raw) <= maxPDFPageImageBytes && fmt.Sprintf("%x", sha256.Sum256(raw)) == hash {
			result.Image = raw
		}
	}
	return result
}

// 命中页图也必须重新经过目标账号的附件配额与存在性检查。
func (p *Proxy) deliverPDF(ctx context.Context, user string, first, last int, pages map[int]CachedPDFPage) []api.PdfParsePage {
	result := make([]api.PdfParsePage, 0, len(pages))
	images := make(map[string][]byte)
	for n := first; n <= last; n++ {
		item, ok := pages[n]
		if !ok {
			continue
		}
		page := api.PdfParsePage{PageNo: n, Content: item.Content}
		if item.Label != "" {
			page.Label = &item.Label
		}
		if len(item.Image) > 0 {
			hash := fmt.Sprintf("%x", sha256.Sum256(item.Image))
			images[hash] = item.Image
			page.ImageHash = &hash
		}
		result = append(result, page)
	}
	p.ingestPDFImages(ctx, user, images)
	p.filterDownloadablePDFImages(ctx, user, result)
	return result
}
