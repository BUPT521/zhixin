package llmproxy

import (
	"bytes"
	"context"
	_ "embed"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"time"

	"github.com/BUPT521/zhixin/server/internal/httpx"
)

//go:embed split_pdf.py
var splitPDFScript string

const (
	maxPDFSourceBytes = 512 << 20
	maxPDFStderrBytes = 4096
	maxPDFDiagRunes   = 240
)

type limitedDiagBuffer struct {
	buf       bytes.Buffer
	limit     int
	truncated bool
}

func (b *limitedDiagBuffer) Write(p []byte) (int, error) {
	total := len(p)
	if remaining := b.limit - b.buf.Len(); remaining > 0 {
		if len(p) > remaining {
			p = p[:remaining]
			b.truncated = true
		}
		_, _ = b.buf.Write(p)
	} else if len(p) > 0 {
		b.truncated = true
	}
	return total, nil
}

func (b *limitedDiagBuffer) String() string {
	text := sanitizePDFDiag(b.buf.String())
	if b.truncated && text != "" {
		return text + " ...(truncated)"
	}
	return text
}

// sanitizePDFDiag collapses whitespace, strips temp paths and token-like values,
// and bounds length so Python/PDFium errors can be logged safely.
func sanitizePDFDiag(raw string) string {
	fields := strings.Fields(raw)
	if len(fields) == 0 {
		return ""
	}
	cleaned := make([]string, 0, len(fields))
	redactNext := false
	for _, token := range fields {
		if redactNext {
			cleaned = append(cleaned, "<redacted>")
			redactNext = false
			continue
		}
		lower := strings.ToLower(token)
		if lower == "bearer" {
			cleaned = append(cleaned, token)
			redactNext = true
			continue
		}
		if strings.Contains(token, "zhixin-pdf-") {
			token = "<pdf-tmp>"
		}
		if strings.Contains(lower, "token=") || strings.Contains(lower, "authorization=") || strings.Contains(lower, "key=") {
			key, _, ok := strings.Cut(token, "=")
			if ok {
				token = key + "=<redacted>"
			}
		}
		cleaned = append(cleaned, token)
	}
	text := strings.Join(cleaned, " ")
	if runes := []rune(text); len(runes) > maxPDFDiagRunes {
		return string(runes[:maxPDFDiagRunes]) + "..."
	}
	return text
}

// Only the temporary page subset crosses the hosted OCR boundary.
func extractPDF(ctx context.Context, source, target string, first, last int) (int, error) {
	python := os.Getenv("ZHIXIN_PDF_PYTHON")
	if python == "" {
		python = "python3"
	}
	cmd := exec.CommandContext(ctx, python, "-I", "-c", splitPDFScript, source, target, strconv.Itoa(first), strconv.Itoa(last), "48000000")
	// The worker needs no database, storage or model credentials.
	cmd.Env = []string{"SystemRoot=" + os.Getenv("SystemRoot"), "PATH=" + os.Getenv("PATH"), "TMPDIR=" + os.TempDir(), "TMP=" + os.TempDir(), "TEMP=" + os.TempDir()}
	var stdout bytes.Buffer
	stderr := &limitedDiagBuffer{limit: maxPDFStderrBytes}
	cmd.Stdout = &stdout
	cmd.Stderr = stderr
	if err := cmd.Run(); err != nil {
		if diag := stderr.String(); diag != "" {
			return 0, fmt.Errorf("%w: %s", err, diag)
		}
		return 0, err
	}
	end, err := strconv.Atoi(strings.TrimSpace(stdout.String()))
	if err != nil || end < first || end > last {
		if diag := stderr.String(); diag != "" {
			return 0, fmt.Errorf("invalid PDF split range: %s", diag)
		}
		return 0, errors.New("invalid PDF split range")
	}
	return end, nil
}

// Keep at most two OCR jobs in flight. Only this goroutine writes the page
// cache and accounts for results, including siblings of a failed job.
func parsePDFRanges(ctx context.Context, parser PdfParser, user, sha, source string, raw []byte, missing []pdfRange, save func(pdfRange, PdfParsedOutput) error, log *slog.Logger) error {
	type result struct {
		span   pdfRange
		output PdfParsedOutput
		err    error
	}
	ctx, cancel := context.WithCancelCause(ctx)
	defer cancel(nil)
	jobs := make(chan result, 2)
	active := 0
	var failure error
	collect := func() {
		done := <-jobs
		active--
		err := done.err
		if err == nil {
			err = save(done.span, done.output)
		}
		if err != nil {
			cancel(err)
			failure = context.Cause(ctx)
		}
	}
outer:
	for _, span := range missing {
		if source == "" {
			// 已完成的页仍写入缓存，取消后不再提交下一段。
			if err := context.Cause(ctx); err != nil {
				return err
			}
			out, err := parser.ParsePDF(ctx, user, sha, bytes.NewReader(raw), int64(len(raw)), span.first, span.last)
			if err != nil {
				return err
			}
			if err = save(span, out); err != nil {
				return err
			}
			continue
		}
		for first := span.first; first <= span.last; {
			if active == cap(jobs) || len(jobs) > 0 {
				collect()
			}
			if failure != nil || ctx.Err() != nil {
				failure = context.Cause(ctx)
				break outer
			}
			target := source + ".part-" + strconv.Itoa(first)
			limitEnd := min(span.last, first+paddleOCRPagesPerJob-1)
			splitStarted := time.Now()
			end, err := extractPDF(ctx, source, target, first, limitEnd)
			splitDur := time.Since(splitStarted)
			if err != nil {
				os.Remove(target)
				if log != nil {
					log.Warn("pdf split failed",
						"request_id", httpx.RequestIDFrom(ctx),
						"first", first,
						"last", limitEnd,
						"split_ms", splitDur.Milliseconds(),
						"client_canceled", ctx.Err() != nil,
					)
				}
				cancel(&pdfStageError{stage: "split", err: fmt.Errorf("extract PDF subset: %w", err)})
				failure = context.Cause(ctx)
				break outer
			}
			if log != nil {
				var subsetBytes int64
				if stat, statErr := os.Stat(target); statErr == nil {
					subsetBytes = stat.Size()
				}
				log.Info("pdf split completed",
					"request_id", httpx.RequestIDFrom(ctx),
					"first", first,
					"last", end,
					"pages", end-first+1,
					"subset_bytes", subsetBytes,
					"split_ms", splitDur.Milliseconds(),
				)
			}
			part := pdfRange{first: first, last: end}
			active++
			go func() {
				out, err := parseSubset(ctx, parser, user, sha, target, part)
				if err != nil {
					cancel(err)
				}
				jobs <- result{part, out, err}
			}()
			first = end + 1
		}
	}
	for active > 0 {
		collect()
	}
	return failure
}

func parseSubset(ctx context.Context, parser PdfParser, user, sha, target string, part pdfRange) (PdfParsedOutput, error) {
	defer os.Remove(target)
	file, err := os.Open(target)
	if err != nil {
		return PdfParsedOutput{}, err
	}
	defer file.Close()
	stat, err := file.Stat()
	if err != nil || stat.Size() == 0 || stat.Size() > 48000000 {
		return PdfParsedOutput{}, errors.New("invalid PDF subset")
	}
	out, err := parser.ParsePDF(ctx, user, sha, file, stat.Size(), 1, part.last-part.first+1)
	for i := range out.Pages {
		out.Pages[i].PageNo += part.first - 1
	}
	return out, err
}
