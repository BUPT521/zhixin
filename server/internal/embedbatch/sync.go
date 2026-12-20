package embedbatch

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"sort"
	"strings"
)

// SyncResult 是同一模型同步接口返回的一组向量，只用于对照验证，不进入生产路径。
type SyncResult struct {
	Vectors      [][]float32
	PromptTokens int64
	TotalTokens  int64
}

// SyncEmbeddings 调用兼容 OpenAI 的同步 /embeddings，用于比较同一模型在两条
// 通道上的向量空间。qwen3.7 文本向量模型的同步数组上限为 20 条。
func (c *Client) SyncEmbeddings(ctx context.Context, model string, dimensions int, inputs []string) (SyncResult, error) {
	var result SyncResult
	model = strings.TrimSpace(model)
	if model == "" {
		return result, errors.New("embed batch: model is required for sync comparison")
	}
	if len(inputs) == 0 || len(inputs) > 20 {
		return result, fmt.Errorf("embed batch: sync comparison takes 1 to 20 inputs, got %d", len(inputs))
	}
	for i, input := range inputs {
		if input == "" {
			return result, fmt.Errorf("embed batch: sync input %d is empty", i+1)
		}
	}
	payload := struct {
		Model          string   `json:"model"`
		Input          []string `json:"input"`
		Dimensions     int      `json:"dimensions,omitempty"`
		EncodingFormat string   `json:"encoding_format"`
	}{
		Model: model, Input: inputs, Dimensions: dimensions, EncodingFormat: "float",
	}
	raw, err := json.Marshal(payload)
	if err != nil {
		return result, fmt.Errorf("embed batch: encode sync request: %w", err)
	}
	var reply struct {
		Data  []embeddedItem `json:"data"`
		Usage struct {
			PromptTokens int64 `json:"prompt_tokens"`
			TotalTokens  int64 `json:"total_tokens"`
		} `json:"usage"`
	}
	if err := c.doJSON(ctx, "POST", "/embeddings", bytes.NewReader(raw), "application/json", &reply); err != nil {
		return result, err
	}
	if len(reply.Data) != len(inputs) {
		return result, fmt.Errorf("embed batch: sync response has %d items, want %d", len(reply.Data), len(inputs))
	}
	sort.Slice(reply.Data, func(i, j int) bool { return reply.Data[i].Index < reply.Data[j].Index })
	result.Vectors = make([][]float32, len(inputs))
	for i, item := range reply.Data {
		if item.Index != i {
			return result, fmt.Errorf("embed batch: sync response index %d is not contiguous", item.Index)
		}
		if len(item.Embedding) == 0 {
			return result, fmt.Errorf("embed batch: sync vector %d is empty", i+1)
		}
		if dimensions > 0 && len(item.Embedding) != dimensions {
			return result, fmt.Errorf("embed batch: sync vector %d has %d dimensions, want %d", i+1, len(item.Embedding), dimensions)
		}
		for j, value := range item.Embedding {
			if math.IsNaN(float64(value)) || math.IsInf(float64(value), 0) {
				return result, fmt.Errorf("embed batch: sync vector %d value %d is not finite", i+1, j)
			}
		}
		result.Vectors[i] = item.Embedding
	}
	result.PromptTokens = reply.Usage.PromptTokens
	result.TotalTokens = reply.Usage.TotalTokens
	return result, nil
}

// Cosine 返回两个同维向量的余弦相似度；零向量没有定义，按错误返回。
func Cosine(a, b []float32) (float64, error) {
	if len(a) == 0 || len(a) != len(b) {
		return 0, errors.New("embed batch: cosine vectors must be non-empty and have equal dimensions")
	}
	var dot, na, nb float64
	for i := range a {
		x, y := float64(a[i]), float64(b[i])
		dot += x * y
		na += x * x
		nb += y * y
	}
	if na == 0 || nb == 0 {
		return 0, errors.New("embed batch: cosine is undefined for a zero vector")
	}
	return dot / math.Sqrt(na*nb), nil
}
