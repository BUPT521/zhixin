package llmproxy

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"strconv"
	"sync"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

const (
	// embedConcurrency 是一次请求拆成多批时同时发给来源的批数。
	embedConcurrency = 4
	// maxEmbedResponse 限制单批响应的大小：256 条 4096 维的浮点数组约 20 MB。
	maxEmbedResponse = 128 << 20
	// dashScopeEmbeddingPath 是百炼原生文本向量接口的路径，接在来源的 /api/v1
	// 基础地址之后（ADR-0133）。百炼的 OpenAI 兼容接口不提供 text_type，查询与
	// 文档角色只能经这条路径传递。
	dashScopeEmbeddingPath = "/services/embeddings/text-embedding/text-embedding"
)

// errBadUpstream 表示来源返回了 200，但内容不能用：条数、序号或维度不对。
var errBadUpstream = errors.New("upstream returned an unusable embedding response")

var embeddingFields = map[string]bool{
	"model": true, "input": true, "purpose": true, "dimensions": true, "encoding_format": true,
}

// EmbeddingPurpose 区分一次嵌入是检索查询还是进入索引的文档。用途由客户端在
// 请求体里明确给出，不从其他请求头推断（ADR-0133）。
type EmbeddingPurpose string

const (
	EmbeddingPurposeQuery    EmbeddingPurpose = "query"
	EmbeddingPurposeDocument EmbeddingPurpose = "document"
)

// parseEmbeddingPurpose 读取必填的 purpose；只接受 query 与 document。
func parseEmbeddingPurpose(raw json.RawMessage) (EmbeddingPurpose, error) {
	if len(raw) == 0 {
		return "", errors.New("purpose is required")
	}
	var value string
	if err := json.Unmarshal(raw, &value); err != nil {
		return "", errors.New("purpose must be query or document")
	}
	switch EmbeddingPurpose(value) {
	case EmbeddingPurposeQuery, EmbeddingPurposeDocument:
		return EmbeddingPurpose(value), nil
	default:
		return "", errors.New("purpose must be query or document")
	}
}

// parseEmbeddingDimensions 读取可选的 dimensions；它必须是正整数。是否与模型
// 配置一致由调用方另外核对。
func parseEmbeddingDimensions(raw json.RawMessage) (int, bool, error) {
	if len(raw) == 0 {
		return 0, false, nil
	}
	var dimensions int
	if err := json.Unmarshal(raw, &dimensions); err != nil || dimensions <= 0 {
		return 0, false, errors.New("dimensions must be a positive integer")
	}
	return dimensions, true, nil
}

// parseEmbeddingEncodingFormat 读取可选的 encoding_format；省略时返回空串。
func parseEmbeddingEncodingFormat(raw json.RawMessage) (string, error) {
	if len(raw) == 0 {
		return "", nil
	}
	var format string
	if err := json.Unmarshal(raw, &format); err != nil || (format != "float" && format != "base64") {
		return "", errors.New("encoding_format must be float or base64")
	}
	return format, nil
}

// parseEmbedding 把提供方返回的一条向量解成浮点数。OpenAI 兼容接口默认返回浮点
// 数组，请求带 encoding_format=base64 时返回小端序 FP32 的 base64；两种都要能读，
// 因为客户端可以自己指定编码格式。
func parseEmbedding(raw json.RawMessage) ([]float32, error) {
	t := bytes.TrimSpace(raw)
	if len(t) == 0 || bytes.Equal(t, []byte("null")) {
		return nil, errors.New("llmproxy: 向量为空")
	}
	if t[0] == '[' {
		var v []float32
		if err := json.Unmarshal(t, &v); err != nil {
			return nil, fmt.Errorf("llmproxy: 向量不是浮点数组: %w", err)
		}
		return v, nil
	}
	b, err := decodeEmbeddingBase64(t)
	if err != nil {
		return nil, err
	}
	out := make([]float32, len(b)/4)
	for i := range out {
		out[i] = math.Float32frombits(binary.LittleEndian.Uint32(b[i*4:]))
	}
	return out, nil
}

func decodeEmbeddingBase64(t []byte) ([]byte, error) {
	var s string
	if err := json.Unmarshal(t, &s); err != nil {
		return nil, errors.New("llmproxy: 向量既不是浮点数组也不是 base64 字符串")
	}
	b, err := base64.StdEncoding.DecodeString(s)
	if err != nil {
		b, err = base64.RawStdEncoding.DecodeString(s)
	}
	if err != nil {
		return nil, errors.New("llmproxy: 向量的 base64 不合法")
	}
	if len(b) == 0 || len(b)%4 != 0 {
		return nil, errors.New("llmproxy: base64 向量的长度不是 FP32 的整数倍")
	}
	for i := 0; i < len(b); i += 4 {
		v := float64(math.Float32frombits(binary.LittleEndian.Uint32(b[i:])))
		if math.IsNaN(v) || math.IsInf(v, 0) {
			return nil, errors.New("llmproxy: 向量含有非有限数值")
		}
	}
	return b, nil
}

// embeddingOptions 区分两扇门的嵌入请求（ADR-0156 决定 3）：应用门要求 purpose
// 并保留后台批次头，开放门按标准 OpenAI 形状处理。
type embeddingOptions struct {
	background bool
	// requirePurpose 为真表示应用门：purpose 必填；开放门省略时按 document 处理。
	requirePurpose bool
	// standard 为真表示开放门：429 只按购买积分口径回答。
	standard bool
}

// Embeddings 代理应用门的 OpenAI Embeddings。一次请求可以带多条输入；路由配置了
// max_batch 时拆成几批并发发给同一个来源，再按原顺序合并。一批失败时整次请求
// 换下一个来源重做，所以同一次请求的向量总是来自同一个来源。
func (p *Proxy) Embeddings(w http.ResponseWriter, r *http.Request, params api.PostV1LlmEmbeddingsParams) {
	if params.XZhixinWorkload != "batch" && params.XZhixinWorkload != "query" {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "X-Zhixin-Workload must be query or batch")
		return
	}
	p.embeddings(w, r, embeddingOptions{background: params.XZhixinWorkload == "batch", requirePurpose: true})
}

// OpenEmbeddings 是开放门的嵌入入口（ADR-0156 决定 3）：只接受模型代理密钥，
// 请求与响应是标准 OpenAI Embeddings 形状，purpose 可省略，额度只使用购买积分。
func (p *Proxy) OpenEmbeddings(w http.ResponseWriter, r *http.Request) {
	if !p.allowOpen(auth.MustPrincipal(r.Context()).KeyID, w, r) {
		return
	}
	p.embeddings(w, r, embeddingOptions{standard: true})
}

func (p *Proxy) embeddings(w http.ResponseWriter, r *http.Request, opts embeddingOptions) {
	userID := auth.MustPrincipal(r.Context()).UserID
	background := opts.background
	done, ok := p.beginRequest(w, r, userID, background)
	if !ok {
		return
	}
	defer done()
	fields, ok := p.readBody(w, r)
	// 开放门按标准 OpenAI 形状处理：第三方客户端多带的字段删掉，可选字段为 null 时
	// 按省略处理，不让整次请求因为一个用不上的参数失败（ADR-0082、ADR-0156 决定 3）。
	if !ok || !allowFields(w, r, fields, !opts.requirePurpose, embeddingFields) {
		return
	}
	if !opts.requirePurpose {
		for _, key := range []string{"purpose", "dimensions", "encoding_format"} {
			if raw, present := fields[key]; present && isJSONNull(raw) {
				delete(fields, key)
			}
		}
	}
	switch raw, present := fields["purpose"]; {
	case present && len(bytes.TrimSpace(raw)) > 0:
		if _, err := parseEmbeddingPurpose(raw); err != nil {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, err.Error())
			return
		}
	case opts.requirePurpose:
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "purpose is required")
		return
	default:
		// 标准 OpenAI Embeddings 没有查询与文档之分；来源侧的用途只影响百炼
		// 原生接口的 text_type，省略时按进入索引的文本处理。
		fields["purpose"] = json.RawMessage(`"document"`)
	}
	inputs, err := parseInputs(fields["input"])
	if err != nil {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, err.Error())
		return
	}
	if len(inputs) > p.cfg.EmbeddingMaxInputs {
		httpx.WriteProblemExtra(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest,
			fmt.Sprintf("at most %d inputs per request", p.cfg.EmbeddingMaxInputs),
			map[string]any{"max_inputs": p.cfg.EmbeddingMaxInputs})
		return
	}
	m := p.findModel(w, r, fields, KindEmbedding)
	if m == nil {
		return
	}
	requestedDimensions, hasDimensions, err := parseEmbeddingDimensions(fields["dimensions"])
	if err != nil {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, err.Error())
		return
	}
	// 客户端要求的维度与配置不一致时直接拒绝：否则来源按客户端的要求返回，
	// 服务端的维度核对会把它当成路由故障，一个账号就能让这条路由对所有人冷却。
	if hasDimensions && m.Dimensions > 0 && requestedDimensions != m.Dimensions {
		httpx.WriteProblemExtra(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest,
			"dimensions does not match the configured model", map[string]any{"dimensions": m.Dimensions})
		return
	}
	if _, err := parseEmbeddingEncodingFormat(fields["encoding_format"]); err != nil {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, err.Error())
		return
	}

	purpose, _ := parseEmbeddingPurpose(fields["purpose"])
	background = background || (!opts.standard && purpose == EmbeddingPurposeDocument)
	r, day, ok := p.priceRequest(w, r, m.Name, string(purpose), fields, background)
	if !ok {
		return
	}

	ctx := r.Context()
	if p.cfg.StreamTotalTimeout > 0 {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, p.cfg.StreamTotalTimeout)
		defer cancel()
	}
	plan := attemptPlan{
		model: m, candidates: p.router.candidates(m, "", capabilities{}), reserve: p.budget(r, userID, day, m),
		background: background, waitForWrite: true,
	}
	// 一次嵌入请求的响应整段留在内存里：各批正文合起来不超过一个响应上限，合并后
	// 的正文再有同样大小的一份。先从实例预算里预留，占不到时按实例繁忙结束；后台
	// 批次只能占用没有留给前台的那一份。
	release, reserved := p.mem.reserveWorkload(p.embedBytes(), background)
	if !reserved {
		httpx.TooMany(w, r, 1)
		return
	}
	defer release()
	defer plan.finishDelivery(false)
	res := p.embed(ctx, &plan, fields, inputs)
	var budgetError quotaReservationError
	switch {
	case errors.Is(res.err, ErrTaskConflict):
		writeTaskConflict(w, r)
	case errors.Is(res.err, ErrQuotaExceeded):
		p.writeQuotaExceeded(w, r, userID, day, KindEmbedding, p.quotaReason(res.err, opts.standard))
	case errors.Is(res.err, errInstanceBusy):
		httpx.TooMany(w, r, 1)
	case errors.Is(res.err, errRouteMissingPrice):
		httpx.WriteProblem(w, r, http.StatusServiceUnavailable, httpx.CodeUnavailable, errRouteMissingPrice.Error())
	case errors.As(res.err, &budgetError):
		httpx.WriteInternal(w, r, p.log, res.err)
	case res.passthrough != nil:
		writeUpstreamStatus(w, r, res.passthrough.status, res.passthrough.retryAfter)
	case res.err != nil:
		if r.Context().Err() != nil {
			return
		}
		detail := "could not get embeddings from any model source"
		if errors.Is(res.err, errResponseTooLarge) {
			detail = fmt.Sprintf("embedding response exceeds %d bytes", p.cfg.MaxResponseBytes)
		}
		httpx.WriteProblem(w, r, http.StatusBadGateway, httpx.CodeUpstreamFailed, detail)
	default:
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusOK)
		n, writeErr := w.Write(res.body)
		plan.finishDelivery(writeErr == nil && n == len(res.body))
		// 服务端不再保存向量：嵌入改为无状态代理（ADR-0156 决定 1）。
	}
}

// parseInputs 接受字符串或字符串数组；token 数组之类的形式不转发，因为服务端
// 要按条拆批，也要在没有拿到用量时按输入文本记录估算的 Token 数。
func parseInputs(raw json.RawMessage) ([]string, error) {
	if len(raw) == 0 {
		return nil, errors.New("input is required")
	}
	var one string
	if err := json.Unmarshal(raw, &one); err == nil {
		if one == "" {
			return nil, errors.New("input must not be empty")
		}
		return []string{one}, nil
	}
	var many []string
	if err := json.Unmarshal(raw, &many); err != nil {
		return nil, errors.New("input must be a string or an array of strings")
	}
	if len(many) == 0 {
		return nil, errors.New("input must not be empty")
	}
	for _, s := range many {
		if s == "" {
			return nil, errors.New("input must not contain empty strings")
		}
	}
	return many, nil
}

type rawResponse struct {
	status     int
	body       []byte
	retryAfter string
}

type embedResult struct {
	body        []byte
	usage       attemptResult
	dimensions  int
	route       liveRoute
	passthrough *rawResponse
	err         error
	status      int
	reached     bool
	// vectors 是按输入顺序合并好的向量，用来写入嵌入缓存；只有成功时才有值。
	vectors []json.RawMessage
}

// embed 依次尝试候选路由，返回合并好的响应、需要原样转交的提供方错误，或者
// 全部失败时的错误。
func (p *Proxy) embed(ctx context.Context, plan *attemptPlan, fields map[string]json.RawMessage, inputs []string) embedResult {
	last := embedResult{err: errors.New("no usable route")}
	estimate := embeddingEstimate(inputs)
	plan.inputCount = len(inputs)
	for _, input := range inputs {
		plan.contextTokens = max(plan.contextTokens, estimateEmbeddingTextTokens(input))
	}
	plan.prepareRoutes(p.router, Usage{Input: estimate}, 0, nil)
	for _, rt := range plan.candidates {
		if !p.attemptsRemain(plan) {
			break
		}
		attempt, started, err := p.beginAttempt(ctx, plan, rt, Usage{Input: estimate})
		if err != nil {
			return embedResult{err: err}
		}
		if !started {
			continue
		}
		concurrency := attempt.capacity.use.concurrent
		if attempt.lease.probing() {
			concurrency = 1
		}
		res, retry := p.embedOnce(ctx, plan.model, rt, fields, inputs, concurrency)
		outcome := healthOutcome{sourceReached: res.reached}
		switch {
		case ctx.Err() != nil:
			outcome = healthOutcome{reason: healthReasonCanceled}
		case res.passthrough != nil:
			outcome = httpFailure(res.status, res.passthrough.retryAfter)
		case res.err != nil:
			var connection sourceConnectionError
			var timeout *firstOutputTimeoutError
			switch {
			case errors.As(res.err, &connection) || errors.As(res.err, &timeout):
				outcome = requestFailure(ctx, res.err)
			case errors.Is(res.err, errResponseTooLarge):
				// 服务端设的上限，不是来源故障：不记失败、不进冷却。
				outcome = healthOutcome{reason: "嵌入响应超过上限", sourceReached: res.reached}
			default:
				outcome.scope, outcome.reason = routeFailure, res.failure()
			}
		}
		p.finishAttempt(plan, attempt, res.usage, res.status, outcome)
		if ctx.Err() != nil {
			res.err = ctx.Err()
			res.passthrough = nil
			return res
		}
		if !retry {
			return res
		}
		last = res
	}
	if plan.providerRefusal != nil {
		return embedResult{err: plan.providerRefusal}
	}
	if plan.started == 0 && plan.capacityBusy {
		return embedResult{err: errInstanceBusy}
	}
	return last
}

func (res embedResult) failure() string {
	switch {
	case res.passthrough != nil:
		return fmt.Sprintf("HTTP %d", res.passthrough.status)
	case errors.Is(res.err, errBadUpstream):
		return "嵌入响应不可用：" + res.err.Error()
	case errors.Is(res.err, errFirstOutputTimeout):
		return "首个有效输出超时"
	case res.err != nil:
		return "无法读取模型来源的响应"
	}
	return ""
}

type chunkOut struct {
	resp rawResponse
	err  error
	// tokens 是来源报告的用量；没有拿到用量的批次记 0，不拿输入估算顶替。
	tokens int64
	// estimated 是没有拿到用量的批次按输入文本估算的 Token 数，只进路由统计。
	estimated int64
}

// embeddingEstimate 返回一批输入按 estimateEmbeddingTextTokens 估算的总 Token
// 数，用于预留、失败尝试的统计估算及缺报用量时的兜底；上游报告了用量时结算取
// 估算值与上游报告值中的较小者。
func embeddingEstimate(inputs []string) int64 {
	var tokens int64
	for _, s := range inputs {
		tokens += estimateEmbeddingTextTokens(s)
	}
	return tokens
}

// embedBytes 是一次嵌入请求在实例预算里占用的字节数：各批正文合计不超过一个
// 响应上限，合并后的正文再有一份同样大小的。
func (p *Proxy) embedBytes() int64 {
	if p.cfg.MaxResponseBytes <= 0 {
		return 0
	}
	return 2 * p.cfg.MaxResponseBytes
}

// embedOnce 用一条路由完成整次请求。retry 为真表示应该换下一个来源。
func (p *Proxy) embedOnce(ctx context.Context, m *liveModel, rt liveRoute, fields map[string]json.RawMessage, inputs []string, concurrency int) (embedResult, bool) {
	batch := rt.MaxBatch
	if batch <= 0 || batch > len(inputs) {
		batch = len(inputs)
	}
	var chunks [][]string
	for start := 0; start < len(inputs); start += batch {
		chunks = append(chunks, inputs[start:min(start+batch, len(inputs))])
	}
	// 各批并发读取，响应字节由一次请求共享同一份额度：任何一批都不能把别的批
	// 挤到内存之外，四批同时读满时合计仍不超过一个响应上限（ADR-0036）。
	allowance := newChunkAllowance(p.cfg.MaxResponseBytes)

	// 一批失败时取消其余几批：整次请求反正要换来源重做，不必等它们跑完。
	bctx, cancel := context.WithCancel(ctx)
	defer cancel()
	outs := make([]chunkOut, len(chunks))
	sem := make(chan struct{}, concurrency)
	var wg sync.WaitGroup
	for i, chunk := range chunks {
		wg.Add(1)
		go func() {
			defer wg.Done()
			select {
			case sem <- struct{}{}:
			case <-bctx.Done():
				outs[i] = chunkOut{err: bctx.Err()}
				return
			}
			defer func() { <-sem }()
			out := p.embedChunk(bctx, rt, m.Dimensions, fields, chunk, allowance)
			outs[i] = out
			if out.err != nil || out.resp.status >= 300 {
				cancel()
			}
		}()
	}
	wg.Wait()
	res := embedResult{route: rt}
	for _, o := range outs {
		res.usage.usage.Input += o.tokens
		res.usage.estimated += o.estimated
		res.reached = res.reached || (o.resp.status != 0 && o.resp.status != http.StatusUnauthorized)
	}
	// 没有一批拿到带 usage 的 2xx 时，这次尝试按 0 结算：连接失败、来源拒绝与
	// 响应读不出来都不产生可核对的上游用量，估算的输入只进路由统计。只要有一批
	// 报告了用量，就按报告的用量结算，其余批次不补记（ADR-0070、ADR-0084）。
	res.usage.unbilled = res.usage.usage.Total() <= 0
	// Shared credential and connection failures take precedence over individual batch errors.
	for _, o := range outs {
		if o.resp.status == http.StatusUnauthorized {
			// 失败切换时按 0 结算，避免部分成功批次的 token 在重试下一条路由时重复计费。
			res.usage.unbilled = true
			res.passthrough, res.status = &o.resp, o.resp.status
			return res, true
		}
	}
	for _, o := range outs {
		var connection sourceConnectionError
		if errors.As(o.err, &connection) && !errors.Is(o.err, context.Canceled) {
			res.usage.unbilled = true
			res.err = o.err
			return res, true
		}
	}
	// 正文超过上限时不换来源：同一模型的向量正文大小与来源无关，换一家只会重新
	// 生成一遍再撞同一个上限，还会把这条路由记成故障、让别的请求跟着冷却。
	for _, o := range outs {
		if errors.Is(o.err, errResponseTooLarge) {
			res.usage.unbilled = true
			res.err, res.status = o.err, o.resp.status
			return res, false
		}
	}

	// 先找真正的失败：被取消的批次只是受了别的批次连累。
	for _, o := range outs {
		if o.err != nil && !errors.Is(o.err, context.Canceled) {
			res.usage.unbilled = true
			res.err, res.status = o.err, o.resp.status
			return res, true
		}
	}
	for _, o := range outs {
		if o.err == nil && retryable(o.resp.status) {
			res.usage.unbilled = true
			res.passthrough, res.status = &o.resp, o.resp.status
			return res, true
		}
	}
	for _, o := range outs {
		if o.err == nil && o.resp.status >= 300 {
			res.usage.unbilled = true
			res.passthrough, res.status = &o.resp, o.resp.status
			return res, false
		}
	}
	for _, o := range outs {
		if o.err != nil {
			res.usage.unbilled = true
			res.err, res.status = o.err, o.resp.status
			return res, true
		}
	}

	var merged []json.RawMessage
	// 未固定维度的模型仍需遵守本次请求的维度。两者都未指定时，
	// 第一条向量决定后续所有批次的维度。
	dims := m.Dimensions
	if dims == 0 {
		dims, _, _ = parseEmbeddingDimensions(fields["dimensions"])
	}
	protocol := rt.Provider.Protocol
	encodingFormat, _ := parseEmbeddingEncodingFormat(fields["encoding_format"])
	for i, o := range outs {
		vecs, err := parseEmbedChunkByProtocol(protocol, o.resp.body, len(chunks[i]), dims)
		if err != nil {
			res.usage.unbilled = true
			res.err, res.status = err, o.resp.status
			return res, true
		}
		if dims == 0 && len(vecs) > 0 {
			dims = embeddingWidth(vecs[0], protocol)
		}
		// 百炼原生接口只返回浮点数组。客户端显式要求 base64 时由服务端按 OpenAI
		// 兼容接口的编码方式转换，客户端看到的响应形状因此保持一致。
		if protocol == ProviderProtocolDashScope && encodingFormat == "base64" {
			for j := range vecs {
				vecs[j], err = encodeEmbeddingBase64(vecs[j])
				if err != nil {
					res.usage.unbilled = true
					res.err, res.status = err, o.resp.status
					return res, true
				}
			}
		}
		merged = append(merged, vecs...)
	}
	res.status = outs[0].resp.status
	body := renderEmbeddings(m.Name, merged, res.usage.usage.Total())
	if p.cfg.MaxResponseBytes > 0 && int64(len(body)) > p.cfg.MaxResponseBytes {
		// 合并没有改变向量本身，限制是服务端设的，换来源不会让正文变小。
		res.usage.unbilled = true
		res.err = errResponseTooLarge
		return res, false
	}
	res.usage.success = true
	res.body, res.dimensions, res.vectors = body, dims, merged
	return res, false
}

func (p *Proxy) embedChunk(ctx context.Context, rt liveRoute, modelDimensions int, fields map[string]json.RawMessage, chunk []string, allowance *chunkAllowance) chunkOut {
	estimate := embeddingEstimate(chunk)
	protocol := rt.Provider.Protocol
	path := "/embeddings"
	var body []byte
	var err error
	switch protocol {
	case ProviderProtocolDashScope:
		purpose, parseErr := parseEmbeddingPurpose(fields["purpose"])
		if parseErr != nil {
			return chunkOut{err: parseErr, estimated: estimate}
		}
		dimensions := modelDimensions
		if requested, set, parseErr := parseEmbeddingDimensions(fields["dimensions"]); parseErr != nil {
			return chunkOut{err: parseErr, estimated: estimate}
		} else if set && dimensions == 0 {
			dimensions = requested
		}
		body, err = buildDashScopeEmbeddingRequest(rt.UpstreamModel, purpose, dimensions, chunk)
		path = dashScopeEmbeddingPath
	case ProviderProtocolOpenAI:
		in, marshalErr := json.Marshal(chunk)
		if marshalErr != nil {
			return chunkOut{err: marshalErr, estimated: estimate}
		}
		f := make(map[string]json.RawMessage, len(fields))
		for k, v := range fields {
			// purpose 是知新服务对客户端新增的字段，OpenAI 兼容来源不认识它，不能
			// 原样转发；来源侧的文档与查询差异只由百炼原生接口承载。
			if k == "purpose" {
				continue
			}
			f[k] = v
		}
		f["input"] = in
		body, err = json.Marshal(requestFieldsWithModel(f, rt.UpstreamModel))
	default:
		return chunkOut{err: fmt.Errorf("unsupported provider protocol %q", protocol), estimated: estimate}
	}
	if err != nil {
		return chunkOut{err: err, estimated: estimate}
	}
	if err := ctx.Err(); err != nil {
		return chunkOut{err: err}
	}
	resp, err := p.attempt(ctx, rt.Provider, path, body, false, p.cfg.HeaderTimeout, "")
	if err != nil {
		return chunkOut{err: err, estimated: estimate}
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return chunkOut{
			resp:      rawResponse{status: resp.StatusCode, retryAfter: resp.Header.Get("Retry-After")},
			estimated: estimate,
		}
	}
	limit := int64(maxEmbedResponse)
	if p.cfg.MaxResponseBytes > 0 {
		limit = min(limit, p.cfg.MaxResponseBytes)
	}
	b, err := readResponse(allowanceReader{r: resp.Body, a: allowance}, limit)
	if err != nil {
		return chunkOut{resp: rawResponse{status: resp.StatusCode}, err: err, estimated: estimate}
	}
	used := parseUsage(b, KindEmbedding).Total()
	if used <= 0 {
		return chunkOut{resp: rawResponse{status: resp.StatusCode, body: b}, estimated: estimate}
	}
	return chunkOut{resp: rawResponse{status: resp.StatusCode, body: b}, tokens: used}
}

// buildDashScopeEmbeddingRequest 把一次嵌入批次转成百炼原生文本向量请求。
// purpose 映射为 text_type，维度按模型配置传入；output_type 固定 dense，第一版
// 不启用稀疏向量（ADR-0133）。
func buildDashScopeEmbeddingRequest(model string, purpose EmbeddingPurpose, dimensions int, inputs []string) ([]byte, error) {
	type input struct {
		Texts []string `json:"texts"`
	}
	type parameters struct {
		TextType   string `json:"text_type"`
		Dimension  *int   `json:"dimension,omitempty"`
		OutputType string `json:"output_type"`
	}
	body := struct {
		Model      string     `json:"model"`
		Input      input      `json:"input"`
		Parameters parameters `json:"parameters"`
	}{
		Model: model,
		Input: input{Texts: inputs},
		Parameters: parameters{
			TextType:   string(purpose),
			OutputType: "dense",
		},
	}
	if dimensions > 0 {
		body.Parameters.Dimension = &dimensions
	}
	return json.Marshal(body)
}

// parseEmbedChunkByProtocol 按来源协议解析一批嵌入响应。两种协议内部都归一成
// OpenAI 形状的浮点数组，后续的合并、响应渲染与缓存写入因此共用一套逻辑。
func parseEmbedChunkByProtocol(protocol ProviderProtocol, body []byte, want, dims int) ([]json.RawMessage, error) {
	switch protocol {
	case ProviderProtocolDashScope:
		return parseDashScopeEmbedChunk(body, want, dims)
	case ProviderProtocolOpenAI:
		return parseEmbedChunk(body, want, dims)
	default:
		return nil, fmt.Errorf("%w: unsupported provider protocol", errBadUpstream)
	}
}

// parseDashScopeEmbedChunk 读取百炼及网关返回的 embeddings 或 output.embeddings，按来源提供的 index 或 text_index 对齐。
func parseDashScopeEmbedChunk(body []byte, want, dims int) ([]json.RawMessage, error) {
	type item struct {
		Embedding json.RawMessage `json:"embedding"`
		Index     *int            `json:"index"`
		TextIndex *int            `json:"text_index"`
	}
	position := func(d item) *int {
		if d.Index != nil {
			return d.Index
		}
		return d.TextIndex
	}
	var env struct {
		Embeddings []item `json:"embeddings"`
		Output     *struct {
			Embeddings []item `json:"embeddings"`
		} `json:"output"`
	}
	if err := json.Unmarshal(body, &env); err != nil {
		return nil, fmt.Errorf("%w: not JSON", errBadUpstream)
	}
	items := env.Embeddings
	if len(items) == 0 && env.Output != nil && len(env.Output.Embeddings) > 0 {
		items = env.Output.Embeddings
	}
	if len(items) != want {
		return nil, fmt.Errorf("%w: got %d vectors for %d inputs", errBadUpstream, len(items), want)
	}
	out := make([]json.RawMessage, want)
	positional := true
	for _, d := range items {
		if index := position(d); index != nil && *index != 0 {
			positional = false
			break
		}
	}
	if positional {
		for i, d := range items {
			out[i] = d.Embedding
		}
	} else {
		for _, d := range items {
			index := position(d)
			if index == nil || *index < 0 || *index >= want || out[*index] != nil {
				return nil, fmt.Errorf("%w: index values are not 0..%d", errBadUpstream, want-1)
			}
			out[*index] = d.Embedding
		}
	}
	if err := validateEmbeddingBatch(out, dims, ProviderProtocolDashScope); err != nil {
		return nil, err
	}
	return out, nil
}

// encodeEmbeddingBase64 把浮点向量转成来源原生的 OpenAI 形状：小端序 FP32 的
// base64 字符串。它只用于百炼原生请求显式要求 base64 返回的场景。
func encodeEmbeddingBase64(raw json.RawMessage) (json.RawMessage, error) {
	vec, err := parseEmbedding(raw)
	if err != nil {
		return nil, fmt.Errorf("%w: %v", errBadUpstream, err)
	}
	buf := make([]byte, len(vec)*4)
	for i, value := range vec {
		binary.LittleEndian.PutUint32(buf[i*4:], math.Float32bits(value))
	}
	return json.Marshal(base64.StdEncoding.EncodeToString(buf))
}

// chunkAllowance 是一次嵌入请求里各批共享的响应字节额度。批次并发读取，合计不能
// 超过一个请求的响应上限，否则四批各自读满时内存会被放大到四倍（ADR-0036）。
type chunkAllowance struct {
	mu   sync.Mutex
	left int64
}

// newChunkAllowance 按请求的响应上限建一份额度；limit 小于等于 0 表示不限制。
func newChunkAllowance(limit int64) *chunkAllowance {
	if limit <= 0 {
		limit = maxEmbedResponse
	}
	return &chunkAllowance{left: limit}
}

// take 返回这一轮最多允许读取的字节数：额度用完时返回 0，读取方据此按响应过大
// 处理，不必先读进内存再判断合计。
func (a *chunkAllowance) take(n int64) int64 {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.left <= 0 {
		return 0
	}
	if n > a.left {
		n = a.left
	}
	a.left -= n
	return n
}

func (a *chunkAllowance) refund(n int64) {
	if n <= 0 {
		return
	}
	a.mu.Lock()
	a.left += n
	a.mu.Unlock()
}

// allowanceReader 把共享额度接到上游响应体上。读满额度之后再读一次返回
// errResponseTooLarge，读到的字节数因此不会超过整次请求的响应上限。
type allowanceReader struct {
	r io.Reader
	a *chunkAllowance
}

func (r allowanceReader) Read(p []byte) (int, error) {
	if len(p) == 0 {
		return 0, nil
	}
	n := r.a.take(int64(len(p)))
	if n <= 0 {
		// 额度用尽之后再读一次只为确认是否正好读完：来源正好写满上限时这里应当
		// 得到 EOF，多出一个字节才按响应过大处理。
		var probe [1]byte
		read, err := r.r.Read(probe[:])
		if read > 0 {
			return 0, errResponseTooLarge
		}
		return 0, err
	}
	read, err := r.r.Read(p[:n])
	if unused := n - int64(read); unused > 0 {
		r.a.refund(unused)
	}
	return read, err
}

// parseEmbedChunk 取出一批的向量并按 index 排好。来源省略全部 index 或者全部
// 写成 0 时按出现顺序；其余情况 index 必须正好是 0 到 n-1 各一次，否则当作
// 来源返回的内容不可用，不能猜顺序。dims 大于 0 时核对每个浮点数组的长度。
func parseEmbedChunk(body []byte, want, dims int) ([]json.RawMessage, error) {
	var env struct {
		Data []struct {
			Index     *int            `json:"index"`
			Embedding json.RawMessage `json:"embedding"`
		} `json:"data"`
	}
	if err := json.Unmarshal(body, &env); err != nil {
		return nil, fmt.Errorf("%w: not JSON", errBadUpstream)
	}
	if len(env.Data) != want {
		return nil, fmt.Errorf("%w: got %d vectors for %d inputs", errBadUpstream, len(env.Data), want)
	}
	out := make([]json.RawMessage, want)
	positional := true
	for _, d := range env.Data {
		if d.Index != nil && *d.Index != 0 {
			positional = false
			break
		}
	}
	if positional {
		for i, d := range env.Data {
			out[i] = d.Embedding
		}
	} else {
		for _, d := range env.Data {
			if d.Index == nil || *d.Index < 0 || *d.Index >= want || out[*d.Index] != nil {
				return nil, fmt.Errorf("%w: index values are not 0..%d", errBadUpstream, want-1)
			}
			out[*d.Index] = d.Embedding
		}
	}
	if err := validateEmbeddingBatch(out, dims, ProviderProtocolOpenAI); err != nil {
		return nil, err
	}
	return out, nil
}

func validateEmbeddingBatch(vecs []json.RawMessage, dims int, protocol ProviderProtocol) error {
	for _, v := range vecs {
		n := embeddingWidth(v, protocol)
		if n <= 0 {
			return fmt.Errorf("%w: expected a non-empty vector of finite numbers", errBadUpstream)
		}
		if dims == 0 {
			dims = n
		} else if n != dims {
			return fmt.Errorf("%w: got %d dimensions, expected %d", errBadUpstream, n, dims)
		}
	}
	return nil
}

func embeddingWidth(raw json.RawMessage, protocol ProviderProtocol) int {
	if protocol == ProviderProtocolOpenAI && len(raw) > 0 && raw[0] == '"' {
		decoded, err := decodeEmbeddingBase64(raw)
		if err != nil {
			return -1
		}
		return len(decoded) / 4
	}
	return arrayLen(raw)
}

// 外层 JSON 已由解码器校验。逐项核对有限 FP32 数值，不为整批向量再分配浮点数组。
func arrayLen(raw json.RawMessage) int {
	t := bytes.TrimSpace(raw)
	if len(t) < 2 || t[0] != '[' || t[len(t)-1] != ']' {
		return -1
	}
	t = bytes.TrimSpace(t[1 : len(t)-1])
	if len(t) == 0 {
		return 0
	}
	n := 0
	for field := range bytes.SplitSeq(t, []byte(",")) {
		v, err := strconv.ParseFloat(string(bytes.TrimSpace(field)), 32)
		if err != nil || math.IsNaN(v) || math.IsInf(v, 0) {
			return -1
		}
		n++
	}
	return n
}

func renderEmbeddings(model string, vecs []json.RawMessage, tokens int64) []byte {
	var b bytes.Buffer
	b.WriteString(`{"object":"list","data":[`)
	for i, v := range vecs {
		if i > 0 {
			b.WriteByte(',')
		}
		b.WriteString(`{"object":"embedding","index":`)
		b.WriteString(strconv.Itoa(i))
		b.WriteString(`,"embedding":`)
		b.Write(v)
		b.WriteByte('}')
	}
	name, _ := json.Marshal(model)
	b.WriteString(`],"model":`)
	b.Write(name)
	fmt.Fprintf(&b, `,"usage":{"prompt_tokens":%d,"total_tokens":%d}}`, tokens, tokens)
	return b.Bytes()
}
