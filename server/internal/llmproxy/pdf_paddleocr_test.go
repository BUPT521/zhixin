package llmproxy

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

type paddleTestSubmission struct {
	model           string
	optionalPayload string
	pageRanges      string
	file            []byte
}

// paddleTestUpstream 模拟 PaddleOCR 官方托管 API：上传、轮询、下载三段。
// pages 返回每页的 Markdown 正文，键为原始页码；为空时按页码生成固定文本。
type paddleTestUpstream struct {
	t              *testing.T
	server         *httptest.Server
	mu             sync.Mutex
	submissions    []paddleTestSubmission
	resultCalls    int
	authOnResult   string
	pages          map[int]string
	failState      bool
	shortResult    bool
	pollBeforeDone int
}

func newPaddleTestUpstream(t *testing.T) *paddleTestUpstream {
	up := &paddleTestUpstream{t: t, pages: map[int]string{}}
	up.server = httptest.NewServer(http.HandlerFunc(up.serve))
	t.Cleanup(up.server.Close)
	return up
}

func (u *paddleTestUpstream) serve(w http.ResponseWriter, r *http.Request) {
	switch {
	case r.Method == http.MethodPost && r.URL.Path == "/api/v2/ocr/jobs":
		if r.Header.Get("Authorization") != "Bearer ocr-secret" {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		if err := r.ParseMultipartForm(8 << 20); err != nil {
			http.Error(w, "bad multipart", http.StatusBadRequest)
			return
		}
		sub := paddleTestSubmission{
			model: r.FormValue("model"), optionalPayload: r.FormValue("optionalPayload"),
			pageRanges: r.FormValue("pageRanges"),
		}
		file, _, err := r.FormFile("file")
		if err != nil {
			http.Error(w, "missing file", http.StatusBadRequest)
			return
		}
		sub.file, _ = io.ReadAll(file)
		file.Close()
		u.mu.Lock()
		u.submissions = append(u.submissions, sub)
		jobID := len(u.submissions)
		u.mu.Unlock()
		_ = json.NewEncoder(w).Encode(map[string]any{
			"code": 0, "data": map[string]string{"jobId": "job-" + strconv.Itoa(jobID)},
		})
	case r.Method == http.MethodGet && strings.HasPrefix(r.URL.Path, "/api/v2/ocr/jobs/"):
		if r.Header.Get("Authorization") != "Bearer ocr-secret" {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		jobID := strings.TrimPrefix(r.URL.Path, "/api/v2/ocr/jobs/")
		index, _ := strconv.Atoi(strings.TrimPrefix(jobID, "job-"))
		u.mu.Lock()
		pollBeforeDone := u.pollBeforeDone
		failState := u.failState
		u.mu.Unlock()
		if pollBeforeDone > 0 {
			u.mu.Lock()
			u.pollBeforeDone--
			u.mu.Unlock()
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0, "data": map[string]string{"state": "running"},
			})
			return
		}
		if failState {
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0, "data": map[string]any{"state": "failed", "errorMsg": "synthetic failure"},
			})
			return
		}
		_ = json.NewEncoder(w).Encode(map[string]any{
			"code": 0,
			"data": map[string]any{
				"state":     "done",
				"resultUrl": map[string]string{"jsonUrl": u.server.URL + "/result/" + strconv.Itoa(index) + ".jsonl"},
			},
		})
	case r.Method == http.MethodGet && strings.HasPrefix(r.URL.Path, "/result/"):
		u.mu.Lock()
		u.resultCalls++
		u.authOnResult = r.Header.Get("Authorization")
		index, _ := strconv.Atoi(strings.TrimSuffix(strings.TrimPrefix(r.URL.Path, "/result/"), ".jsonl"))
		sub := u.submissions[index-1]
		pages := u.pages
		short := u.shortResult
		u.mu.Unlock()
		first, last := parsePaddleTestRange(u.t, sub.pageRanges)
		if short {
			last = first
		}
		items := make([]map[string]any, 0, last-first+1)
		for page := first; page <= last; page++ {
			text, ok := pages[page]
			if !ok {
				text = fmt.Sprintf("第 %d 页", page)
			}
			items = append(items, map[string]any{"markdown": map[string]string{"text": text}})
		}
		line, _ := json.Marshal(map[string]any{
			"result": map[string]any{"layoutParsingResults": items},
		})
		_, _ = w.Write(append(line, '\n'))
	default:
		http.NotFound(w, r)
	}
}

func parsePaddleTestRange(t *testing.T, raw string) (int, int) {
	t.Helper()
	parts := strings.SplitN(raw, "-", 2)
	first, err := strconv.Atoi(parts[0])
	if err != nil {
		t.Fatalf("bad page range %q", raw)
	}
	last := first
	if len(parts) == 2 {
		last, err = strconv.Atoi(parts[1])
		if err != nil {
			t.Fatalf("bad page range %q", raw)
		}
	}
	return first, last
}

func (u *paddleTestUpstream) parser() *paddleOCRHostedParser {
	p := newPaddleOCRHostedParser("ocr-secret", u.server.Client(), 3*time.Second)
	p.jobsURL = u.server.URL + "/api/v2/ocr/jobs"
	p.pollEvery = time.Millisecond
	return p
}

func (u *paddleTestUpstream) submissionSnapshot() []paddleTestSubmission {
	u.mu.Lock()
	defer u.mu.Unlock()
	return append([]paddleTestSubmission(nil), u.submissions...)
}

func (u *paddleTestUpstream) resultSnapshot() (int, string) {
	u.mu.Lock()
	defer u.mu.Unlock()
	return u.resultCalls, u.authOnResult
}

func TestPaddleOCRHostedParserSubmitsPageRangeAndMapsPages(t *testing.T) {
	up := newPaddleTestUpstream(t)
	up.pages = map[int]string{4: "第 4 页\n\n$$E=mc^2$$", 5: "", 6: "| 列 | 值 |\n|---|---|\n| 甲 | 乙 |"}
	up.pollBeforeDone = 1
	pdf := []byte("%PDF-1.7 synthetic")
	out, err := up.parser().ParsePDF(context.Background(), "u1", strings.Repeat("a", 64),
		bytes.NewReader(pdf), int64(len(pdf)), 4, 6)
	if err != nil {
		t.Fatalf("ParsePDF: %v", err)
	}
	submissions := up.submissionSnapshot()
	if len(submissions) != 1 {
		t.Fatalf("submissions = %d, want 1", len(submissions))
	}
	sub := submissions[0]
	if sub.model != "PaddleOCR-VL-1.8" || sub.pageRanges != "4-6" || !bytes.Equal(sub.file, pdf) {
		t.Fatalf("unexpected submission: %+v", sub)
	}
	for _, want := range []string{
		`"useDocOrientationClassify":false`,
		`"useDocUnwarping":false`,
		`"useChartRecognition":false`,
		`"visualize":false`,
		`"returnMarkdownImages":false`,
		`"prettifyMarkdown":true`,
	} {
		if !strings.Contains(sub.optionalPayload, want) {
			t.Fatalf("optionalPayload missing %s: %s", want, sub.optionalPayload)
		}
	}
	if len(out.Pages) != 2 || out.Pages[0].PageNo != 4 || out.Pages[1].PageNo != 6 {
		t.Fatalf("empty page should be dropped while numbering stays original: %+v", out.Pages)
	}
	if !strings.Contains(out.Pages[0].Content, "E=mc^2") || !strings.Contains(out.Pages[1].Content, "| 甲 | 乙 |") {
		t.Fatalf("markdown content was not preserved: %+v", out.Pages)
	}
	resultCalls, authOnResult := up.resultSnapshot()
	if authOnResult != "" || resultCalls != 1 {
		t.Fatalf("result download shouldn't carry API token: calls=%d auth=%q", resultCalls, authOnResult)
	}
}

func TestPaddleOCRHostedParserChunksPageRanges(t *testing.T) {
	up := newPaddleTestUpstream(t)
	p := up.parser()
	p.pagesPerJob = 2
	out, err := p.ParsePDF(context.Background(), "u1", strings.Repeat("a", 64),
		bytes.NewReader([]byte("%PDF-1.7")), 8, 3, 6)
	if err != nil {
		t.Fatalf("ParsePDF: %v", err)
	}
	submissions := up.submissionSnapshot()
	if len(submissions) != 2 || submissions[0].pageRanges != "3-4" || submissions[1].pageRanges != "5-6" {
		t.Fatalf("chunk ranges = %+v", submissions)
	}
	if len(out.Pages) != 4 {
		t.Fatalf("pages = %+v", out.Pages)
	}
	for i, page := range out.Pages {
		if page.PageNo != 3+i || !strings.Contains(page.Content, strconv.Itoa(3+i)) {
			t.Fatalf("page %d mapped wrongly: %+v", i, page)
		}
	}
}

func TestPaddleOCRHostedParserRejectsIncompleteOrFailedJobs(t *testing.T) {
	for _, tc := range []struct {
		name  string
		setup func(*paddleTestUpstream)
	}{
		{"short result", func(up *paddleTestUpstream) { up.shortResult = true }},
		{"failed job", func(up *paddleTestUpstream) { up.failState = true }},
	} {
		t.Run(tc.name, func(t *testing.T) {
			up := newPaddleTestUpstream(t)
			tc.setup(up)
			out, err := up.parser().ParsePDF(context.Background(), "u1", strings.Repeat("a", 64),
				bytes.NewReader([]byte("%PDF-1.7")), 8, 4, 1+4)
			if err == nil {
				t.Fatalf("expected failure, got %+v", out)
			}
		})
	}
}

func TestPaddleOCRPageRangeFormat(t *testing.T) {
	if got := paddleOCRPageRange(7, 7); got != "7" {
		t.Fatalf("single page range = %q", got)
	}
	if got := paddleOCRPageRange(2, 6); got != "2-6" {
		t.Fatalf("multi page range = %q", got)
	}
}

func TestProxySelectsHostedPDFParser(t *testing.T) {
	cfg := baseConfig()
	cfg.PDFParserProvider = "paddleocr"
	cfg.PaddleOCRToken = "test-token"
	proxy := NewRoutedHandler(cfg, nil, nil, nil, time.UTC, nil)
	if proxy.hostedPDFParser == nil {
		t.Fatal("paddleocr provider did not build the hosted parser")
	}
	if parser := proxy.effectivePDFParser(); parser != proxy.hostedPDFParser {
		t.Fatalf("effective parser = %T, want the hosted parser", parser)
	}
}

func TestPaddleOCRHostedParserLogsStageTimingsWithoutSecrets(t *testing.T) {
	up := newPaddleTestUpstream(t)
	up.pollBeforeDone = 1
	var logs bytes.Buffer
	p := up.parser()
	p.log = slog.New(slog.NewJSONHandler(&logs, nil))
	pdf := []byte("%PDF-1.7 synthetic")
	if _, err := p.ParsePDF(context.Background(), "u1", strings.Repeat("a", 64), bytes.NewReader(pdf), int64(len(pdf)), 1, 1); err != nil {
		t.Fatalf("ParsePDF: %v", err)
	}
	text := logs.String()
	if strings.Contains(text, "ocr-secret") || strings.Contains(text, "/result/") {
		t.Fatalf("logs leaked secret or result URL: %s", text)
	}
	var entry map[string]any
	if err := json.Unmarshal(bytes.TrimSpace(logs.Bytes()), &entry); err != nil {
		t.Fatalf("parse log JSON: %v (%s)", err, text)
	}
	if entry["msg"] != "paddleocr job completed" || entry["model"] != "PaddleOCR-VL-1.8" {
		t.Fatalf("unexpected log entry: %+v", entry)
	}
	for _, field := range []string{"submit_ms", "wait_ms", "fetch_ms", "polls", "result_bytes", "pdf_bytes"} {
		if _, ok := entry[field]; !ok {
			t.Fatalf("missing timing field %q in %+v", field, entry)
		}
	}
	if entry["polls"] != float64(2) {
		t.Fatalf("polls = %v, want 2", entry["polls"])
	}

	logs.Reset()
	failUp := newPaddleTestUpstream(t)
	failUp.failState = true
	fp := failUp.parser()
	fp.log = slog.New(slog.NewJSONHandler(&logs, nil))
	_, err := fp.ParsePDF(context.Background(), "u1", strings.Repeat("a", 64), bytes.NewReader(pdf), int64(len(pdf)), 1, 1)
	if err == nil || pdfErrorStage(err) != "wait" {
		t.Fatalf("expected wait stage error, got %v (stage=%s)", err, pdfErrorStage(err))
	}
	var failEntry map[string]any
	if err := json.Unmarshal(bytes.TrimSpace(logs.Bytes()), &failEntry); err != nil {
		t.Fatalf("parse failure log JSON: %v (%s)", err, logs.String())
	}
	if failEntry["msg"] != "paddleocr job failed" || failEntry["stage"] != "wait" {
		t.Fatalf("unexpected failure log entry: %+v", failEntry)
	}
}
