package llmproxy

import (
	"bytes"
	"context"
	_ "embed"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"strconv"
	"strings"
)

//go:embed split_pdf.py
var splitPDFScript string

const maxPDFSourceBytes = 512 << 20

// Only the temporary page subset crosses the hosted OCR boundary.
func extractPDF(ctx context.Context, source, target string, first, last int) (int, error) {
	python := os.Getenv("ZHIXIN_PDF_PYTHON")
	if python == "" {
		python = "python3"
	}
	cmd := exec.CommandContext(ctx, python, "-I", "-c", splitPDFScript, source, target, strconv.Itoa(first), strconv.Itoa(last), "48000000")
	// The worker needs no database, storage or model credentials.
	cmd.Env = []string{"SystemRoot=" + os.Getenv("SystemRoot"), "PATH=" + os.Getenv("PATH")}
	data, err := cmd.Output()
	if err != nil {
		return 0, err
	}
	end, err := strconv.Atoi(strings.TrimSpace(string(data)))
	if err != nil || end < first || end > last {
		return 0, errors.New("invalid PDF split range")
	}
	return end, nil
}

// Keep at most two OCR jobs in flight. Only this goroutine writes the page
// cache and accounts for results, including siblings of a failed job.
func parsePDFRanges(ctx context.Context, parser PdfParser, user, sha, source string, raw []byte, missing []pdfRange, save func(pdfRange, PdfParsedOutput) error) error {
	type result struct {
		span   pdfRange
		output PdfParsedOutput
		err    error
	}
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
		if failure == nil {
			failure = err
		}
	}
outer:
	for _, span := range missing {
		if source == "" {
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
			if failure != nil {
				break outer
			}
			target := source + ".part-" + strconv.Itoa(first)
			end, err := extractPDF(ctx, source, target, first, min(span.last, first+paddleOCRPagesPerJob-1))
			if err != nil {
				os.Remove(target)
				failure = fmt.Errorf("extract PDF subset: %w", err)
				break outer
			}
			part := pdfRange{first: first, last: end}
			active++
			go func() {
				out, err := parseSubset(ctx, parser, user, sha, target, part)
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
