package llmproxy

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"mime/multipart"
	"net"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// PaddleOCR 官方托管 API 的地址与协议常量。接口会同步返回 jobId，再由调用方轮询
// 到完成之后从 resultUrl.jsonUrl 下载逐页 JSONL；请求里的 pageRanges 用 1-based
// 闭区间（如 4-6）表达，只处理用户请求的页范围（ADR-0151、ADR-0172）。
const (
	paddleOCRDefaultJobsURL = "https://paddleocr.aistudio-app.com/api/v2/ocr/jobs"
	paddleOCRModel          = "PaddleOCR-VL-1.8"
	paddleOCRMaxPDFBytes    = 50 << 20
	paddleOCRMaxResultBytes = 64 << 20
	paddleOCRMaxAPIBytes    = 1 << 20
	paddleOCRPagesPerJob    = 100
	paddleOCRSubmitTimeout  = 2 * time.Minute
	paddleOCRUploadSlots    = 2
)

// paddleOCROptionalPayload 关闭文档方向分类、畸变矫正、图表识别与可视化/图片回传，
// 只保留 Markdown 排版整理，避免把数十 MiB 的图片读回服务端或增加额外预处理耗时。
// 客户端需要页图时仍可按原始 PDF 在本地渲染，正文与计费不受可选页图影响。
const paddleOCROptionalPayload = `{"useDocOrientationClassify":false,"useDocUnwarping":false,` +
	`"useChartRecognition":false,"visualize":false,"returnMarkdownImages":false,"prettifyMarkdown":true}`

// pdfStageError 为解析失败附带安全的阶段标签，便于日志定位而无需展开原始响应正文。
type pdfStageError struct {
	stage string
	err   error
}

func (e *pdfStageError) Error() string { return e.err.Error() }
func (e *pdfStageError) Unwrap() error { return e.err }

func pdfErrorStage(err error) string {
	var se *pdfStageError
	if errors.As(err, &se) && se.stage != "" {
		return se.stage
	}
	return "upstream"
}

// paddleOCRHostedParser 是 PdfParser 的官方托管 API 实现。上传与轮询共用同一个
// 受限客户端，鉴权头只发给官方 API，不发给结果文件的签名地址。
type paddleOCRHostedParser struct {
	token          string
	jobsURL        string
	model          string
	client         *http.Client
	downloadClient *http.Client
	timeout        time.Duration
	pollEvery      time.Duration
	pagesPerJob    int
	slots          chan struct{}
	log            *slog.Logger
}

func newPaddleOCRHostedParser(token string, client *http.Client, timeout time.Duration) *paddleOCRHostedParser {
	if client == nil {
		client = &http.Client{}
	}
	downloadTimeout := timeout
	if downloadTimeout <= 0 {
		downloadTimeout = 5 * time.Minute
	}
	download := &http.Client{
		Transport:     client.Transport,
		CheckRedirect: client.CheckRedirect,
		Timeout:       downloadTimeout,
	}
	return &paddleOCRHostedParser{
		token:          strings.TrimSpace(token),
		jobsURL:        paddleOCRDefaultJobsURL,
		model:          paddleOCRModel,
		client:         client,
		downloadClient: download,
		timeout:        timeout,
		pollEvery:      time.Second,
		pagesPerJob:    paddleOCRPagesPerJob,
		slots:          make(chan struct{}, paddleOCRUploadSlots),
	}
}

// ParsePDF 把 PDF 上传到 PaddleOCR 官方托管服务，按最多 100 页一组轮询并下载
// 结果。task 完成时返回的页结果按请求范围的升序排列，这里按顺序映射回原始页码；
// 返回页数少于请求页数时整次失败而不猜测页码，服务端会按失败结算 0。
func (h *paddleOCRHostedParser) ParsePDF(
	ctx context.Context, _ string, _ string, pdfBytes io.Reader, size int64,
	pageFrom, pageTo int,
) (PdfParsedOutput, error) {
	if h.token == "" {
		return PdfParsedOutput{}, errors.New("paddleocr access token is empty")
	}
	if pageFrom < 1 || pageTo < pageFrom {
		return PdfParsedOutput{}, fmt.Errorf("invalid page range %d-%d", pageFrom, pageTo)
	}
	if h.timeout > 0 {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, h.timeout)
		defer cancel()
	}
	select {
	case h.slots <- struct{}{}:
		defer func() { <-h.slots }()
	case <-ctx.Done():
		return PdfParsedOutput{}, ctx.Err()
	}
	if size > paddleOCRMaxPDFBytes {
		return PdfParsedOutput{}, fmt.Errorf("pdf is %d bytes, exceeding paddleocr upload limit", size)
	}
	var src io.ReadSeeker
	if file, ok := pdfBytes.(*os.File); ok {
		info, err := file.Stat()
		if err != nil || info.Size() != size || size <= 0 {
			return PdfParsedOutput{}, errors.New("invalid PDF subset file")
		}
		src = file
	} else if rs, ok := pdfBytes.(*bytes.Reader); ok {
		if rs.Size() == 0 {
			return PdfParsedOutput{}, errors.New("pdf is empty")
		}
		if rs.Size() > paddleOCRMaxPDFBytes {
			return PdfParsedOutput{}, errors.New("pdf exceeds paddleocr upload limit")
		}
		src = rs
	} else {
		raw, err := io.ReadAll(io.LimitReader(pdfBytes, paddleOCRMaxPDFBytes+1))
		if err != nil {
			return PdfParsedOutput{}, err
		}
		if len(raw) == 0 {
			return PdfParsedOutput{}, errors.New("pdf is empty")
		}
		if len(raw) > paddleOCRMaxPDFBytes {
			return PdfParsedOutput{}, errors.New("pdf exceeds paddleocr upload limit")
		}
		src = bytes.NewReader(raw)
	}
	batch := h.pagesPerJob
	if batch <= 0 {
		batch = paddleOCRPagesPerJob
	}
	out := PdfParsedOutput{Pages: make([]api.PdfParsePage, 0)}
	for start := pageFrom; start <= pageTo; start += batch {
		end := min(start+batch-1, pageTo)
		if _, err := src.Seek(0, io.SeekStart); err != nil {
			return PdfParsedOutput{}, err
		}
		texts, err := h.parseRange(ctx, src, size, start, end)
		if err != nil {
			return PdfParsedOutput{}, err
		}
		for i, text := range texts {
			if strings.TrimSpace(text) == "" {
				continue
			}
			out.Pages = append(out.Pages, api.PdfParsePage{PageNo: start + i, Content: text})
		}
	}
	return out, nil
}

func (h *paddleOCRHostedParser) parseRange(ctx context.Context, pdf io.Reader, pdfBytes int64, first, last int) ([]string, error) {
	var submitDur, waitDur, fetchDur time.Duration
	var polls, resultBytes int
	logOutcome := func(stage string, err error) {
		if h.log == nil {
			return
		}
		attrs := []any{
			"request_id", httpx.RequestIDFrom(ctx),
			"model", h.model,
			"first", first,
			"last", last,
			"pages", last - first + 1,
			"pdf_bytes", pdfBytes,
			"submit_ms", submitDur.Milliseconds(),
			"wait_ms", waitDur.Milliseconds(),
			"fetch_ms", fetchDur.Milliseconds(),
			"polls", polls,
			"result_bytes", resultBytes,
		}
		if err != nil {
			attrs = append(attrs, "stage", stage, "client_canceled", ctx.Err() != nil)
			h.log.Warn("paddleocr job failed", attrs...)
			return
		}
		h.log.Info("paddleocr job completed", attrs...)
	}

	submitStarted := time.Now()
	jobID, err := h.submit(ctx, pdf, first, last)
	submitDur = time.Since(submitStarted)
	if err != nil {
		logOutcome("submit", err)
		return nil, &pdfStageError{stage: "submit", err: err}
	}

	waitStarted := time.Now()
	var resultURL string
	resultURL, polls, err = h.wait(ctx, jobID)
	waitDur = time.Since(waitStarted)
	if err != nil {
		logOutcome("wait", err)
		return nil, &pdfStageError{stage: "wait", err: err}
	}

	fetchStarted := time.Now()
	var texts []string
	texts, resultBytes, err = h.fetch(ctx, resultURL, last-first+1)
	fetchDur = time.Since(fetchStarted)
	if err != nil {
		logOutcome("fetch", err)
		return nil, &pdfStageError{stage: "fetch", err: err}
	}
	logOutcome("", nil)
	return texts, nil
}

func (h *paddleOCRHostedParser) submit(ctx context.Context, pdf io.Reader, first, last int) (string, error) {
	var body bytes.Buffer
	if file, ok := pdf.(*os.File); ok {
		info, err := file.Stat()
		if err != nil || info.Size() > paddleOCRMaxPDFBytes {
			return "", errors.New("invalid PDF upload size")
		}
		body.Grow(int(info.Size()) + 4096)
	}
	writer := multipart.NewWriter(&body)
	if err := writer.WriteField("model", h.model); err != nil {
		return "", err
	}
	if err := writer.WriteField("optionalPayload", paddleOCROptionalPayload); err != nil {
		return "", err
	}
	if err := writer.WriteField("pageRanges", paddleOCRPageRange(first, last)); err != nil {
		return "", err
	}
	part, err := writer.CreateFormFile("file", "document.pdf")
	if err != nil {
		return "", err
	}
	if _, err := io.Copy(part, io.LimitReader(pdf, paddleOCRMaxPDFBytes+1)); err != nil {
		return "", err
	}
	if err := writer.Close(); err != nil {
		return "", err
	}
	// 上传可能持续数十秒；单独的上传时限避免在轮询总额之外无限等待。
	uploadCtx := ctx
	var cancel context.CancelFunc
	if h.timeout <= 0 || h.timeout > paddleOCRSubmitTimeout {
		uploadCtx, cancel = context.WithTimeout(ctx, paddleOCRSubmitTimeout)
		defer cancel()
	}
	req, err := http.NewRequestWithContext(uploadCtx, http.MethodPost, h.jobsURL, &body)
	if err != nil {
		return "", err
	}
	req.Header.Set("Authorization", "Bearer "+h.token)
	req.Header.Set("Content-Type", writer.FormDataContentType())
	req.Header.Set("Client-Platform", "zhixin-server")
	resp, err := h.client.Do(req)
	if err != nil {
		return "", fmt.Errorf("paddleocr submit: %w", err)
	}
	defer resp.Body.Close()
	data, err := readLimited(resp.Body, paddleOCRMaxAPIBytes)
	if err != nil {
		return "", fmt.Errorf("paddleocr submit response: %w", err)
	}
	var envelope struct {
		Code int    `json:"code"`
		Msg  string `json:"msg"`
		Data struct {
			JobID string `json:"jobId"`
		} `json:"data"`
	}
	if err := json.Unmarshal(data, &envelope); err != nil {
		return "", fmt.Errorf("paddleocr submit: HTTP %d, invalid response", resp.StatusCode)
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 || envelope.Code != 0 {
		return "", fmt.Errorf("paddleocr submit: HTTP %d, code %d: %s",
			resp.StatusCode, envelope.Code, safePaddleMessage(envelope.Msg))
	}
	if envelope.Data.JobID == "" {
		return "", errors.New("paddleocr submit response is missing jobId")
	}
	return envelope.Data.JobID, nil
}

// Retry only idempotent polling and result downloads. Never repeat a paid POST.
func getPaddle(client *http.Client, req *http.Request) (*http.Response, error) {
	for attempt := 0; ; attempt++ {
		resp, err := client.Do(req)
		if attempt == 2 || (err == nil && resp.StatusCode != 502 && resp.StatusCode != 503 && resp.StatusCode != 504) {
			return resp, err
		}
		if resp != nil {
			resp.Body.Close()
		}
		select {
		case <-req.Context().Done():
			return nil, req.Context().Err()
		case <-time.After(time.Duration(attempt+1) * 250 * time.Millisecond):
		}
	}
}

func (h *paddleOCRHostedParser) wait(ctx context.Context, jobID string) (string, int, error) {
	statusURL := strings.TrimRight(h.jobsURL, "/") + "/" + url.PathEscape(jobID)
	wait := h.pollEvery
	if wait <= 0 {
		wait = time.Second
	}
	polls := 0
	for {
		polls++
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, statusURL, nil)
		if err != nil {
			return "", polls, err
		}
		req.Header.Set("Authorization", "Bearer "+h.token)
		req.Header.Set("Client-Platform", "zhixin-server")
		resp, err := getPaddle(h.client, req)
		if err != nil {
			return "", polls, fmt.Errorf("paddleocr status: %w", err)
		}
		data, readErr := readLimited(resp.Body, paddleOCRMaxAPIBytes)
		resp.Body.Close()
		if readErr != nil {
			return "", polls, fmt.Errorf("paddleocr status response: %w", readErr)
		}
		var envelope struct {
			Code int    `json:"code"`
			Msg  string `json:"msg"`
			Data struct {
				State     string            `json:"state"`
				ErrorMsg  string            `json:"errorMsg"`
				ResultURL map[string]string `json:"resultUrl"`
			} `json:"data"`
		}
		if err := json.Unmarshal(data, &envelope); err != nil {
			return "", polls, fmt.Errorf("paddleocr status: HTTP %d, invalid response", resp.StatusCode)
		}
		if resp.StatusCode < 200 || resp.StatusCode >= 300 || envelope.Code != 0 {
			return "", polls, fmt.Errorf("paddleocr status: HTTP %d, code %d: %s",
				resp.StatusCode, envelope.Code, safePaddleMessage(envelope.Msg))
		}
		switch envelope.Data.State {
		case "done":
			resultURL := envelope.Data.ResultURL["jsonUrl"]
			if resultURL == "" {
				return "", polls, errors.New("paddleocr done response is missing resultUrl.jsonUrl")
			}
			return resultURL, polls, nil
		case "failed":
			return "", polls, fmt.Errorf("paddleocr job failed: %s", safePaddleMessage(envelope.Data.ErrorMsg))
		case "pending", "running":
		default:
			return "", polls, fmt.Errorf("paddleocr status has unknown state %q", envelope.Data.State)
		}
		timer := time.NewTimer(wait)
		select {
		case <-ctx.Done():
			timer.Stop()
			return "", polls, ctx.Err()
		case <-timer.C:
		}
		if wait < 5*time.Second {
			wait *= 2
			if wait > 5*time.Second {
				wait = 5 * time.Second
			}
		}
	}
}

// Only local test adapters may return a plain HTTP result on their own origin.
func (h *paddleOCRHostedParser) allowResultURL(u *url.URL) bool {
	if u.User != nil || u.Fragment != "" || u.Hostname() == "" {
		return false
	}
	if h.jobsURL != paddleOCRDefaultJobsURL {
		jobs, err := url.Parse(h.jobsURL)
		return err == nil && u.Host == jobs.Host && u.Scheme == jobs.Scheme && (u.Scheme == "https" || (u.Scheme == "http" && net.ParseIP(u.Hostname()).IsLoopback()))
	}
	if u.Scheme != "https" || (u.Port() != "" && u.Port() != "443") {
		return false
	}
	name := strings.ToLower(u.Hostname())
	return strings.HasSuffix(name, ".bcebos.com") || strings.HasSuffix(name, ".aistudio-app.com") || strings.HasSuffix(name, ".baidubce.com")
}

func (h *paddleOCRHostedParser) fetch(ctx context.Context, resultURL string, want int) ([]string, int, error) {
	parsed, err := url.Parse(resultURL)
	if err != nil || !h.allowResultURL(parsed) {
		return nil, 0, errors.New("paddleocr result URL is not a valid http(s) URL")
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, resultURL, nil)
	if err != nil {
		return nil, 0, err
	}
	// 结果地址是对象存储的签名 URL，不能再带上官方 API 的 Bearer 令牌。
	resp, err := getPaddle(h.downloadClient, req)
	if err != nil {
		return nil, 0, errors.New("download paddleocr result failed")
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil, 0, fmt.Errorf("download paddleocr result: HTTP %d", resp.StatusCode)
	}
	body, err := readLimited(resp.Body, paddleOCRMaxResultBytes)
	if err != nil {
		return nil, 0, fmt.Errorf("read paddleocr result: %w", err)
	}
	resultBytes := len(body)
	var texts []string
	for _, line := range bytes.Split(bytes.TrimSpace(body), []byte("\n")) {
		if len(bytes.TrimSpace(line)) == 0 {
			continue
		}
		var record struct {
			Result struct {
				LayoutParsingResults json.RawMessage `json:"layoutParsingResults"`
			} `json:"result"`
		}
		if err := json.Unmarshal(line, &record); err != nil {
			return nil, resultBytes, errors.New("paddleocr result JSONL is malformed")
		}
		if len(record.Result.LayoutParsingResults) == 0 {
			return nil, resultBytes, errors.New("paddleocr result is missing layoutParsingResults")
		}
		var pages []struct {
			Markdown struct {
				Text string `json:"text"`
			} `json:"markdown"`
		}
		if err := json.Unmarshal(record.Result.LayoutParsingResults, &pages); err != nil {
			return nil, resultBytes, errors.New("paddleocr layoutParsingResults is malformed")
		}
		for _, page := range pages {
			texts = append(texts, paddleOCRReadableText(page.Markdown.Text))
		}
	}
	if len(texts) != want {
		return nil, resultBytes, fmt.Errorf("paddleocr returned %d pages for a %d-page range", len(texts), want)
	}
	return texts, resultBytes, nil
}

func paddleOCRPageRange(first, last int) string {
	if first == last {
		return strconv.Itoa(first)
	}
	return strconv.Itoa(first) + "-" + strconv.Itoa(last)
}

func readLimited(reader io.Reader, limit int64) ([]byte, error) {
	data, err := io.ReadAll(io.LimitReader(reader, limit+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) > limit {
		return nil, fmt.Errorf("response exceeds %d bytes", limit)
	}
	return data, nil
}

// safePaddleMessage 只保留上游错误说明的前一段并压成单行，日志里不展开整段
// 响应，也避免把结果正文或凭据带进错误行。
func safePaddleMessage(message string) string {
	message = strings.Join(strings.Fields(message), " ")
	if runes := []rune(message); len(runes) > 200 {
		message = string(runes[:200])
	}
	if message == "" {
		return "upstream error"
	}
	return message
}
