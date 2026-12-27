package llmproxy

import (
	"bytes"
	"encoding/json"
	"errors"
	"unicode/utf8"
)

// usage 是来源的采购凭证，缺少或损坏时不能影响正文解析，也不能掩盖
// 终止事件。整段响应、流事件和向量批次共用同一份字段解释。
type usageEnvelope struct {
	Reported json.RawMessage `json:"usage"`
}

func (e usageEnvelope) usage(kind Kind) Usage {
	var u struct {
		InputTokens        int64 `json:"input_tokens"`
		OutputTokens       int64 `json:"output_tokens"`
		PromptTokens       int64 `json:"prompt_tokens"`
		TotalTokens        int64 `json:"total_tokens"`
		InputTokensDetails struct {
			CachedTokens *int64 `json:"cached_tokens"`
		} `json:"input_tokens_details"`
	}
	if len(e.Reported) == 0 || json.Unmarshal(e.Reported, &u) != nil {
		return Usage{}
	}
	if kind == KindEmbedding {
		if u.TotalTokens > 0 {
			return Usage{Input: u.TotalTokens}
		}
		return Usage{Input: max(0, u.PromptTokens)}
	}
	out := Usage{Input: max(0, u.InputTokens), Output: max(0, u.OutputTokens)}
	if u.TotalTokens > 0 {
		out.Output = max(0, u.TotalTokens-out.Input)
	}
	// 缓存命中为零与没有凭证是两种情况。没有有效输入时不计入缓存统计。
	if cached := u.InputTokensDetails.CachedTokens; out.Input > 0 && cached != nil {
		out.CachedReported = true
		out.Cached = min(out.Input, max(0, *cached))
	}
	return out
}

type incompleteDetails struct {
	Reason string `json:"reason"`
}

type responseObject struct {
	usageEnvelope
	ID                string                       `json:"id"`
	Object            string                       `json:"object"`
	Output            []map[string]json.RawMessage `json:"output"`
	Status            string                       `json:"status"`
	IncompleteDetails incompleteDetails            `json:"incomplete_details"`
}

func parseResponseObject(b []byte) (responseObject, error) {
	var env responseObject
	if err := json.Unmarshal(b, &env); err != nil {
		return env, err
	}
	if env.Output == nil && env.Object != "response" && env.ID == "" {
		return env, errors.New("invalid response object")
	}
	return env, nil
}

type responseCompletion uint8

const (
	responseInterrupted responseCompletion = iota
	responseCompleted
	responseOutputLimit
	responseIncomplete
	responseFailed
)

func responseEnd(status string, details incompleteDetails) responseCompletion {
	switch status {
	case "", "completed":
		return responseCompleted
	case "failed":
		return responseFailed
	case "incomplete":
		if details.Reason == "max_output_tokens" {
			return responseOutputLimit
		}
		return responseIncomplete
	default:
		return responseIncomplete
	}
}

func (end responseCompletion) outcome() healthOutcome {
	switch end {
	case responseCompleted:
		return healthOutcome{}
	case responseOutputLimit:
		return healthOutcome{reason: "回答达到输出上限"}
	case responseIncomplete:
		return healthOutcome{reason: "上游未完成回答", scope: routeFailure}
	case responseFailed:
		return healthOutcome{reason: "上游报告回答失败", scope: routeFailure}
	default:
		return healthOutcome{reason: "流式响应提前结束", scope: routeFailure}
	}
}

// parseUsage 用于只需读取采购用量的响应体。
func parseUsage(b []byte, kind Kind) Usage {
	var env usageEnvelope
	if json.Unmarshal(b, &env) != nil {
		return Usage{}
	}
	return env.usage(kind)
}

// streamData 解析一条流事件的完成状态与用量：用量先取 response 包装里的一份，
// 没有再取事件自身的一份；[DONE] 只表示结束，不带用量。
func streamData(data []byte) (responseCompletion, Usage) {
	info := parseStreamData(data, nil)
	return info.completion, info.usage
}

// 读取端共用一次事件解析，分别计算采购估算和未改写的正文长度。
// 交付仍按最终写出的行确认，适配器可能将一条原始事件改成多条。
type streamEventInfo struct {
	completion     responseCompletion
	usage          Usage
	textRunes      int
	outputEstimate int64
}

func parseStreamData(data []byte, progress *streamProgress) (info streamEventInfo) {
	if len(data) == 0 {
		return info
	}
	if bytes.Equal(data, []byte("[DONE]")) {
		info.completion = responseCompleted
		return info
	}
	var event struct {
		Delta    json.RawMessage `json:"delta"`
		Sequence int64           `json:"sequence_number"`
		usageEnvelope
		Error    json.RawMessage `json:"error"`
		Type     string          `json:"type"`
		Response struct {
			ID string `json:"id"`
			usageEnvelope
			IncompleteDetails incompleteDetails `json:"incomplete_details"`
		} `json:"response"`
	}
	if json.Unmarshal(data, &event) != nil {
		return info
	}
	if progress != nil {
		progress.next = max(progress.next+1, event.Sequence+1)
		if event.Response.ID != "" {
			progress.id = event.Response.ID
		}
	}

	info.usage = event.Response.usage(KindChat)
	if info.usage.Total() <= 0 {
		info.usage = event.usage(KindChat)
	}
	if len(event.Error) > 0 && !bytes.Equal(event.Error, []byte("null")) {
		info.completion = responseFailed
		return info
	}
	switch event.Type {
	case "response.completed":
		info.completion = responseCompleted
	case "response.incomplete":
		info.completion = responseEnd("incomplete", event.Response.IncompleteDetails)
	case "response.failed", "response.error", "error":
		info.completion = responseFailed
	case "response.output_text.delta", "response.refusal.delta", "response.function_call_arguments.delta":
		// 完整条目与结束事件可能重述已有正文，采购估算仅累加增量。
		delta := decodeString(event.Delta)
		info.outputEstimate = estimateLlmTextTokens(delta)
		if event.Type == "response.output_text.delta" {
			info.textRunes = utf8.RuneCountInString(delta)
		}
	}
	return info
}
