// Package embedbatch 试验百炼兼容 OpenAI 的文件式异步嵌入批处理。
//
// 它只负责提供方协议：生成 JSONL、上传文件、创建与查询任务、下载结果以及
// 校验向量。它不连接知新的生产代理，不读写共享缓存，也不参与积分结算。
// 异步 Batch 的完成时间以任务窗口计，不能替换检索查询所需的同步嵌入。
package embedbatch

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime/multipart"
	"net"
	"net/http"
	"net/url"
	"strings"
	"time"
)

const (
	// DefaultBaseURL 是文档给出的百炼北京地域 OpenAI 兼容地址。
	DefaultBaseURL = "https://dashscope.aliyuncs.com/compatible-mode/v1"
	// DefaultModel 是知新当前使用的对外向量模型在上游的模型名。
	DefaultModel = "qwen3.7-text-embedding-flash"
	// DefaultDimensions 与生产模型 zhixin-embedding-v2 的维度一致。
	DefaultDimensions = 1024

	// EmbeddingsEndpoint 是批处理任务和 JSONL 每行共同声明的请求路径。
	EmbeddingsEndpoint = "/v1/embeddings"

	// 以下三项来自百炼 Batch 的输入文件限制。
	MaxRequests  = 50_000
	MaxFileBytes = 500 << 20
	MaxLineBytes = 6 << 20

	defaultReplyBytes  = 1 << 20
	defaultDownloadCap = 64 << 20
)

// APIError 是一次 Batch 接口调用返回的非 2xx 错误。Error 不包含请求头。
type APIError struct {
	Status  int
	Code    string
	Message string
}

func (e *APIError) Error() string {
	if e.Code != "" && e.Message != "" {
		return fmt.Sprintf("embed batch API returned %d (%s): %s", e.Status, e.Code, e.Message)
	}
	if e.Message != "" {
		return fmt.Sprintf("embed batch API returned %d: %s", e.Status, e.Message)
	}
	return fmt.Sprintf("embed batch API returned %d", e.Status)
}

// Client 是文件式异步嵌入批处理的提供方客户端。调用方负责保管 APIKey，
// 不要把 URL 查询参数、日志或错误文本用作凭据通道。
type Client struct {
	baseURL  string
	apiKey   string
	client   *http.Client
	download int64
}

// NewClient 校验兼容端点并构造客户端。带凭据的地址必须是 https；只有本机
// 回环地址允许 http，供本地替身服务测试。
func NewClient(baseURL, apiKey string, httpClient *http.Client) (*Client, error) {
	baseURL = strings.TrimSpace(baseURL)
	apiKey = strings.TrimSpace(apiKey)
	if apiKey == "" {
		return nil, errors.New("embed batch: api key is empty")
	}
	u, err := url.Parse(baseURL)
	if err != nil || u.Host == "" {
		return nil, errors.New("embed batch: base URL must be absolute")
	}
	if u.Scheme != "https" && !(u.Scheme == "http" && isLoopback(u.Hostname())) {
		return nil, errors.New("embed batch: base URL must use https outside loopback")
	}
	if u.User != nil || u.RawQuery != "" || u.Fragment != "" {
		return nil, errors.New("embed batch: base URL must not carry credentials, query or fragment")
	}
	u.Path = strings.TrimRight(u.Path, "/")
	if u.Path == "" {
		return nil, errors.New("embed batch: base URL must include the compatible-mode version path")
	}
	if httpClient == nil {
		httpClient = &http.Client{Timeout: 2 * time.Minute}
	}
	return &Client{
		baseURL:  u.String(),
		apiKey:   apiKey,
		client:   httpClient,
		download: defaultDownloadCap,
	}, nil
}

func isLoopback(host string) bool {
	if strings.EqualFold(host, "localhost") {
		return true
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

type embeddingBody struct {
	Model          string `json:"model"`
	Input          string `json:"input"`
	Dimensions     int    `json:"dimensions,omitempty"`
	EncodingFormat string `json:"encoding_format"`
}

type jsonlRequest struct {
	CustomID string        `json:"custom_id"`
	Method   string        `json:"method"`
	URL      string        `json:"url"`
	Body     embeddingBody `json:"body"`
}

// BuildJSONL 把每条文本编码成独立的一行，一行的模型与参数保持一致。
// custom_id 只含序号，不携带正文或文本哈希；调用方另外保存序号到文本的对应。
func BuildJSONL(inputs []string, model string, dimensions int) ([]byte, []string, error) {
	model = strings.TrimSpace(model)
	if model == "" {
		return nil, nil, errors.New("embed batch: model is required")
	}
	if dimensions < 0 {
		return nil, nil, errors.New("embed batch: dimensions must not be negative")
	}
	if len(inputs) == 0 {
		return nil, nil, errors.New("embed batch: at least one input is required")
	}
	if len(inputs) > MaxRequests {
		return nil, nil, fmt.Errorf("embed batch: %d inputs exceed the batch limit of %d", len(inputs), MaxRequests)
	}
	var out bytes.Buffer
	ids := make([]string, len(inputs))
	for i, text := range inputs {
		if text == "" {
			return nil, nil, fmt.Errorf("embed batch: input %d is empty", i+1)
		}
		id := fmt.Sprintf("zhixin-%06d", i+1)
		line, err := json.Marshal(jsonlRequest{
			CustomID: id,
			Method:   http.MethodPost,
			URL:      EmbeddingsEndpoint,
			Body: embeddingBody{
				Model:          model,
				Input:          text,
				Dimensions:     dimensions,
				EncodingFormat: "float",
			},
		})
		if err != nil {
			return nil, nil, fmt.Errorf("embed batch: encode input %d: %w", i+1, err)
		}
		if len(line)+1 > MaxLineBytes {
			return nil, nil, fmt.Errorf("embed batch: input %d encodes to %d bytes, above the %d byte line limit", i+1, len(line)+1, MaxLineBytes)
		}
		if out.Len()+len(line)+1 > MaxFileBytes {
			return nil, nil, fmt.Errorf("embed batch: encoded file exceeds %d bytes", MaxFileBytes)
		}
		out.Write(line)
		out.WriteByte('\n')
		ids[i] = id
	}
	return out.Bytes(), ids, nil
}

// File 是上传接口返回的文件对象，只保留排版与试验需要的字段。
type File struct {
	ID        string `json:"id"`
	Object    string `json:"object"`
	Bytes     int64  `json:"bytes"`
	Purpose   string `json:"purpose"`
	Filename  string `json:"filename"`
	CreatedAt int64  `json:"created_at"`
}

// UploadFile 以 multipart 表单上传一个 purpose=batch 的 JSONL 文件。
func (c *Client) UploadFile(ctx context.Context, filename string, content []byte) (File, error) {
	if len(content) == 0 {
		return File{}, errors.New("embed batch: upload content is empty")
	}
	if filename == "" {
		filename = "embedding-batch.jsonl"
	}
	var body bytes.Buffer
	form := multipart.NewWriter(&body)
	if err := form.WriteField("purpose", "batch"); err != nil {
		return File{}, fmt.Errorf("embed batch: build upload form: %w", err)
	}
	part, err := form.CreateFormFile("file", filename)
	if err != nil {
		return File{}, fmt.Errorf("embed batch: build upload form: %w", err)
	}
	if _, err := part.Write(content); err != nil {
		return File{}, fmt.Errorf("embed batch: build upload form: %w", err)
	}
	if err := form.Close(); err != nil {
		return File{}, fmt.Errorf("embed batch: build upload form: %w", err)
	}
	var file File
	if err := c.doJSON(ctx, http.MethodPost, "/files", &body, form.FormDataContentType(), &file); err != nil {
		return File{}, err
	}
	if file.ID == "" {
		return File{}, errors.New("embed batch: upload response has no file id")
	}
	return file, nil
}

// Batch 是异步任务对象。
type Batch struct {
	ID               string          `json:"id"`
	Object           string          `json:"object"`
	Endpoint         string          `json:"endpoint"`
	InputFileID      string          `json:"input_file_id"`
	CompletionWindow string          `json:"completion_window"`
	Status           string          `json:"status"`
	OutputFileID     string          `json:"output_file_id"`
	ErrorFileID      string          `json:"error_file_id"`
	CreatedAt        int64           `json:"created_at"`
	CompletedAt      int64           `json:"completed_at"`
	RequestCounts    RequestCounts   `json:"request_counts"`
	Metadata         json.RawMessage `json:"metadata"`
	Errors           json.RawMessage `json:"errors"`
}

// RequestCounts 是任务对象的请求计数。
type RequestCounts struct {
	Total     int64 `json:"total"`
	Completed int64 `json:"completed"`
	Failed    int64 `json:"failed"`
}

// Terminal 报告任务是否已经结束；completed 仍可能包含逐条失败的文件。
func (b Batch) Terminal() bool {
	switch b.Status {
	case "completed", "failed", "expired", "cancelled":
		return true
	default:
		return false
	}
}

// CreateBatch 用已上传的 JSONL 创建嵌入任务。完成窗口固定为 24 小时，
// 这是文档允许的下限；试验命令自己的等待上限由调用方设置，取消本地等待不会
// 取消提供方任务。
func (c *Client) CreateBatch(ctx context.Context, inputFileID, name string) (Batch, error) {
	inputFileID = strings.TrimSpace(inputFileID)
	if inputFileID == "" {
		return Batch{}, errors.New("embed batch: input file id is required")
	}
	payload := struct {
		InputFileID      string            `json:"input_file_id"`
		Endpoint         string            `json:"endpoint"`
		CompletionWindow string            `json:"completion_window"`
		Metadata         map[string]string `json:"metadata,omitempty"`
	}{
		InputFileID:      inputFileID,
		Endpoint:         EmbeddingsEndpoint,
		CompletionWindow: "24h",
	}
	name = strings.TrimSpace(name)
	if name != "" {
		if len([]rune(name)) > 100 {
			return Batch{}, errors.New("embed batch: task name is longer than 100 characters")
		}
		payload.Metadata = map[string]string{"ds_name": name}
	}
	raw, err := json.Marshal(payload)
	if err != nil {
		return Batch{}, fmt.Errorf("embed batch: encode create request: %w", err)
	}
	var batch Batch
	if err := c.doJSON(ctx, http.MethodPost, "/batches", bytes.NewReader(raw), "application/json", &batch); err != nil {
		return Batch{}, err
	}
	if batch.ID == "" {
		return Batch{}, errors.New("embed batch: create response has no batch id")
	}
	return batch, nil
}

// RetrieveBatch 查询一个任务的状态与结果文件编号。
func (c *Client) RetrieveBatch(ctx context.Context, batchID string) (Batch, error) {
	batchID = strings.TrimSpace(batchID)
	if batchID == "" {
		return Batch{}, errors.New("embed batch: batch id is required")
	}
	var batch Batch
	if err := c.doJSON(ctx, http.MethodGet, "/batches/"+url.PathEscape(batchID), nil, "", &batch); err != nil {
		return Batch{}, err
	}
	if batch.ID == "" {
		return Batch{}, errors.New("embed batch: retrieve response has no batch id")
	}
	return batch, nil
}

// CancelBatch 请求取消任务。取消前已经成功的请求仍可能计费。
func (c *Client) CancelBatch(ctx context.Context, batchID string) (Batch, error) {
	batchID = strings.TrimSpace(batchID)
	if batchID == "" {
		return Batch{}, errors.New("embed batch: batch id is required")
	}
	var batch Batch
	if err := c.doJSON(ctx, http.MethodPost, "/batches/"+url.PathEscape(batchID)+"/cancel", nil, "", &batch); err != nil {
		return Batch{}, err
	}
	if batch.ID == "" {
		return Batch{}, errors.New("embed batch: cancel response has no batch id")
	}
	return batch, nil
}

// DownloadFile 读取任务生成的结果文件，超过调用方给出的字节上限时失败。
func (c *Client) DownloadFile(ctx context.Context, fileID string, maxBytes int64) ([]byte, error) {
	fileID = strings.TrimSpace(fileID)
	if fileID == "" {
		return nil, errors.New("embed batch: file id is required")
	}
	if maxBytes <= 0 {
		maxBytes = c.download
	}
	resp, err := c.do(ctx, http.MethodGet, "/files/"+url.PathEscape(fileID)+"/content", nil, "")
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return nil, c.apiError(resp)
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, maxBytes+1))
	if err != nil {
		return nil, fmt.Errorf("embed batch: read file %s: %w", fileID, err)
	}
	if int64(len(data)) > maxBytes {
		return nil, fmt.Errorf("embed batch: file %s exceeds %d bytes", fileID, maxBytes)
	}
	return data, nil
}

func (c *Client) do(ctx context.Context, method, suffix string, body io.Reader, contentType string) (*http.Response, error) {
	req, err := http.NewRequestWithContext(ctx, method, c.baseURL+suffix, body)
	if err != nil {
		return nil, fmt.Errorf("embed batch: build %s %s: %w", method, suffix, err)
	}
	req.Header.Set("Authorization", "Bearer "+c.apiKey)
	req.Header.Set("Accept", "application/json")
	req.Header.Set("User-Agent", "zhixin-embedbatch-probe/1")
	if contentType != "" {
		req.Header.Set("Content-Type", contentType)
	}
	return c.client.Do(req)
}

func (c *Client) doJSON(ctx context.Context, method, suffix string, body io.Reader, contentType string, out any) error {
	resp, err := c.do(ctx, method, suffix, body, contentType)
	if err != nil {
		return fmt.Errorf("embed batch: %s %s: %w", method, suffix, err)
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return c.apiError(resp)
	}
	raw, err := io.ReadAll(io.LimitReader(resp.Body, defaultReplyBytes+1))
	if err != nil {
		return fmt.Errorf("embed batch: read %s %s response: %w", method, suffix, err)
	}
	if len(raw) > defaultReplyBytes {
		return fmt.Errorf("embed batch: %s %s response exceeds %d bytes", method, suffix, defaultReplyBytes)
	}
	if err := json.Unmarshal(raw, out); err != nil {
		return fmt.Errorf("embed batch: decode %s %s response: %w", method, suffix, err)
	}
	return nil
}

func (c *Client) apiError(resp *http.Response) error {
	raw, _ := io.ReadAll(io.LimitReader(resp.Body, 16<<10))
	var envelope struct {
		Error struct {
			Code    string `json:"code"`
			Type    string `json:"type"`
			Message string `json:"message"`
		} `json:"error"`
		Code    string `json:"code"`
		Message string `json:"message"`
	}
	_ = json.Unmarshal(raw, &envelope)
	apiErr := &APIError{Status: resp.StatusCode}
	if envelope.Error.Message != "" {
		apiErr.Code, apiErr.Message = envelope.Error.Code, envelope.Error.Message
	} else {
		apiErr.Code, apiErr.Message = envelope.Code, envelope.Message
	}
	if apiErr.Code == "" {
		apiErr.Code = envelope.Error.Type
	}
	if apiErr.Message == "" {
		apiErr.Message = "response body is not a recognized error JSON"
	}
	apiErr.Message = truncateRunes(strings.TrimSpace(apiErr.Message), 300)
	return apiErr
}

func truncateRunes(s string, n int) string {
	r := []rune(s)
	if len(r) <= n {
		return s
	}
	return string(r[:n]) + "..."
}
