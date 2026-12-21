package llmproxy

import (
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"strings"

	"github.com/BUPT521/zhixin/server/internal/api"
)

// 共享数据只来自解析器。账号附件地址、用户更正和讨论信息不能进入缓存。
type CachedPDFPage struct {
	Number  int    `json:"-"`
	Content string `json:"content"`
	Label   string `json:"label,omitempty"`
	Image   []byte `json:"image,omitempty"`
}

type PDFPageCache interface {
	ReadPDFPages(ctx context.Context, sha, profile string, first, last int) ([]CachedPDFPage, error)
	SavePDFPages(ctx context.Context, user, sha, profile string, pages []CachedPDFPage) error
	PrunePDFPages(ctx context.Context) error
}

var ErrPDFRangeTooLarge = errors.New("PDF range too large")

// 每个请求都要独立核对持有权、写入页图和结算，等待者只重读缓存。
func (p *Proxy) lockPDF(ctx context.Context, sha string) (func(), error) {
	for {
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

func (p *Proxy) pdfProfile() string {
	provider := p.cfg.PDFParserProvider
	if provider == "" && p.hostedPDFParser != nil {
		provider = "paddleocr"
	}
	key := "pdf-page-v1\x00" + provider + "\x00" + p.cfg.PDFParserURL + "\x00" + p.cfg.PDFParserProfile
	if provider == "paddleocr" {
		model := paddleOCRModel
		if p.hostedPDFParser != nil && p.hostedPDFParser.model != "" {
			model = p.hostedPDFParser.model
		}
		key += "\x00" + model
	}
	return fmt.Sprintf("%x", sha256.Sum256([]byte(key)))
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
