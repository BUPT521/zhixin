// Package llmproxy forwards model requests to the sources configured by the
// administrator, with server-held keys (ADR-0008, ADR-0029). The only wire
// format is the Responses API (ADR-0052). Two gates share this engine
// (ADR-0156 决定 3): the application gate /v1/llm/* takes account session
// tokens only and keeps the Zhixin stream extensions and pacing, while the
// open gate /v1/open/* takes personal API keys only, speaks plain OpenAI
// compatible Responses embeddings, forwards at full speed and bills solely
// against purchased points. The proxy looks the model name up in the routing
// table, checks the account's budget for that kind of model, swaps in the
// source's model name and key, and copies the response through. Streams are
// flushed chunk by chunk; embedding batches are split per route and merged
// back in order. Usage records contain counters; request and response bodies
// are never logged or stored by the proxy.
package llmproxy

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"math"
	"mime"
	"net"
	"net/http"
	"net/http/httptrace"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	openapi_types "github.com/oapi-codegen/runtime/types"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/metrics"
)

type Proxy struct {
	cfg          config.LLMConfig
	router       *Router
	quota        Quota
	points       Points
	client       *http.Client
	publicClient *http.Client
	loc          *time.Location
	now          func() time.Time
	log          *slog.Logger

	// verifyContact 判断账号是否至少有一种登录方式已经确认；由 server.New 注入
	// 鉴权得到的 Principal。没有注入时按已认证处理。
	verifyContact func(ctx context.Context, userID string) (bool, error)

	// maxPerUser 是同一账号同时进行的托管请求上限，由 SetConcurrencyLimit 设置，
	// 小于等于 0 表示不限制。inflight 记在途请求数，background 记其中可以等的
	// 后台请求数，两者由 mu 保护；计数归零时删键，map 不随注册过的账号数增长。
	mu         sync.Mutex
	maxPerUser int
	inflight   map[string]int
	background map[string]int

	// mem 是整个实例同时在途的字节预算（ADR-0036）。账号并发上限只约束单个
	// 账号，账号数量增加时实例总内存仍会跟着涨；请求体、非流式响应与嵌入批次都
	// 从这一份预算里预留，占不到时在读写之前拒绝。
	mem *byteBudget

	// openLimits 是开放门按模型代理密钥的令牌桶（ADR-0156 决定 3）：外部脚本
	// 的突发流量与应用内的请求各自限流，互不挤占。nil 表示不限制。
	openLimits *httpx.Limiter

	// scanLimit 供测试覆盖首字前思考流的扫描上限；为 0 时使用默认上限。
	scanLimit int64

	// pdfBlobs 与 pdfParser 用于 /v1/materials/pdf/parse 云端 PDF 解析与计费。
	pdfMu           sync.RWMutex
	pdfBlobs        PdfBlobReader
	pdfImages       PdfImageSink
	pdfParser       PdfParser
	hostedPDFParser *paddleOCRHostedParser
	pdfCache        PDFPageCache
	pdfFlights      sync.Map
	// pdfSlots 限制同时将整份 PDF 读入内存的解析请求数，避免多个并发大文件撑爆内存。
	pdfSlots chan struct{}
	metrics  *metrics.Registry
}

// NewRoutedHandler 使用服务端从数据库读出的路由快照。quota 负责预留与结算，
// points 负责账号页的积分视图；两种能力由装配处按消费方分别注入。
func NewRoutedHandler(cfg config.LLMConfig, router *Router, quota Quota, points Points, loc *time.Location, log *slog.Logger) *Proxy {
	if setter, ok := quota.(quotaLimits); ok {
		setter.SetQuotaLimits(cfg.DailyMicroYuan, 0, cfg.MicroYuanPerPoint)
	}
	if setter, ok := quota.(interface{ SetProviderBudget(int64) }); ok {
		setter.SetProviderBudget(cfg.ProviderDailyMicroYuan)
	}

	// No overall client timeout: chat streams legitimately last minutes. The
	// client's own per-event deadlines (docs/00 §9) cancel the request, which
	// cancels r.Context() and with it the upstream call. Streams and
	// embeddings get a response-header deadline per attempt (see attempt).
	transport := &http.Transport{
		Proxy:                 http.ProxyFromEnvironment,
		DialContext:           (&net.Dialer{Timeout: 10 * time.Second, KeepAlive: 30 * time.Second}).DialContext,
		TLSHandshakeTimeout:   10 * time.Second,
		ForceAttemptHTTP2:     true,
		MaxIdleConnsPerHost:   16,
		IdleConnTimeout:       90 * time.Second,
		ExpectContinueTimeout: time.Second,
	}
	noRedirect := func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	var publicClient *http.Client
	if cfg.RestrictProviders {
		publicTransport := transport.Clone()
		publicTransport.Proxy = nil
		publicTransport.DialContext = dialPublicProvider
		publicClient = &http.Client{Transport: publicTransport, CheckRedirect: noRedirect}
	}
	p := &Proxy{
		cfg: cfg, router: router, quota: quota, points: points,
		// 不跟随重定向：同主机从 https 跳到 http 时标准库会带着 Authorization
		// 再发一次，key 会以明文出现在网络上。来源的地址应当直接写对。
		client: &http.Client{Transport: transport, CheckRedirect: noRedirect}, publicClient: publicClient,
		loc: loc, now: time.Now, log: log, inflight: map[string]int{}, background: map[string]int{},
		mem:      newByteBudget(cfg.MaxInstanceBytes).withBackgroundShare(cfg.BackgroundInstancePercent),
		pdfSlots: make(chan struct{}, maxConcurrentPDFParses),
	}
	p.UpdatePDF(cfg)
	return p
}

// UpdatePDF 只更新解析参数，每个请求沿用开始时的解析器、共享配置哈希和价格。
func (p *Proxy) UpdatePDF(cfg config.LLMConfig) {
	p.pdfMu.Lock()
	defer p.pdfMu.Unlock()
	p.cfg.PDFParserProvider = cfg.PDFParserProvider
	p.cfg.PDFParserURL = cfg.PDFParserURL
	p.cfg.PDFParserKey = cfg.PDFParserKey
	p.cfg.PDFParserProfile = cfg.PDFParserProfile
	p.cfg.PDFParserTimeout = cfg.PDFParserTimeout
	p.cfg.PDFParserPageMicroYuan = cfg.PDFParserPageMicroYuan
	p.hostedPDFParser = nil
	if cfg.PDFParserProvider == "paddleocr" {
		apiClient := p.client
		if p.publicClient != nil {
			apiClient = p.publicClient
		}
		p.hostedPDFParser = newPaddleOCRHostedParser(cfg.PaddleOCRToken, apiClient, cfg.PDFParserTimeout)
		p.hostedPDFParser.log = p.log
	}
	if p.log != nil {
		spec := p.pdfProfileSpec()
		attrs := []any{
			"profile_hash", spec.hash,
			"provider", spec.provider,
			"pdf_parser_profile", spec.profile,
		}
		if spec.model != "" {
			attrs = append(attrs, "model", spec.model)
		}
		if spec.format != "" {
			attrs = append(attrs, "format", spec.format)
		}
		p.log.Info("pdf parser profile configured", attrs...)
	}
}

// dayTime 返回配置时区下的当前时间；自然日只从它取，响应里的 date 与用量
// 记录的字符串因此不会落到不同的一天。
func (p *Proxy) dayTime() time.Time { return p.now().In(p.loc) }

func (p *Proxy) day() string { return p.dayTime().Format("2006-01-02") }

// SetContactVerifier 注入“至少一种登录方式已确认”的检查，由 server.New 从鉴权
// 结果里取值：ContactVerified 为真即已确认。没有注入时按已认证处理。
func (p *Proxy) SetContactVerifier(fn func(ctx context.Context, userID string) (bool, error)) {
	p.verifyContact = fn
}

// SetConcurrencyLimit 设置同一账号同时进行的托管请求上限，由 server.New 按
// ZHIXIN_LLM_CONCURRENT_PER_USER 注入；小于等于 0 表示不限制。
func (p *Proxy) SetConcurrencyLimit(n int) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.maxPerUser = n
}

// SetOpenLimiter 设置开放门按模型代理密钥的令牌桶，由 server.New 按
// ZHIXIN_LLM_OPEN_RATE 与 ZHIXIN_LLM_OPEN_BURST 注入；传 nil 表示不限制。
func (p *Proxy) SetOpenLimiter(l *httpx.Limiter) { p.openLimits = l }

// SetMetrics 注入业务指标注册表；传 nil 时不导出指标。
func (p *Proxy) SetMetrics(m *metrics.Registry) { p.metrics = m }

// acquireConcurrency 给账号占一个并发名额；达到上限时返回 false。名额在请求
// 结束时由 defer 归还，上游失败、超时与客户端断开都不例外。background 表示材料
// 导入与索引补算这类可以等的请求，它们只能占用没有留给前台的名额，前台请求因此
// 不会被后台批次挤掉。
func (p *Proxy) acquireConcurrency(userID string, background bool) bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.maxPerUser <= 0 {
		return true
	}
	if p.inflight[userID] >= p.maxPerUser {
		return false
	}
	if background && p.background[userID] >= p.backgroundLimit() {
		return false
	}
	p.inflight[userID]++
	if background {
		p.background[userID]++
	}
	return true
}

// backgroundLimit 是同一账号可以同时进行的后台请求数：并发上限减去给前台保留
// 的名额，至少留一个，避免保留名额把后台完全挡住。
func (p *Proxy) backgroundLimit() int {
	if p.maxPerUser <= 0 {
		return 0
	}
	return max(p.maxPerUser-p.cfg.ForegroundReserved, 1)
}

// releaseConcurrency 归还并发名额；计数归零时删除键，长时间运行也不会留下空项。
func (p *Proxy) releaseConcurrency(userID string, background bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.maxPerUser <= 0 {
		return
	}
	p.inflight[userID]--
	if p.inflight[userID] <= 0 {
		delete(p.inflight, userID)
	}
	if background {
		p.background[userID]--
		if p.background[userID] <= 0 {
			delete(p.background, userID)
		}
	}
}

// buildAPIModel 构造对外返回的单条模型元数据。开放门与列表共用同一形状，
// 补充 Unix 秒时间戳 created；对话模型汇总可用路由的工具、图片能力、输入模态、
// 最大上下文窗口、输出上限与官方思考强度档位。
func buildAPIModel(m *liveModel) api.Model {
	created := int64(0)
	if !m.UpdatedAt.IsZero() {
		created = m.UpdatedAt.Unix()
	}
	item := api.Model{Id: m.Name, Object: "model", OwnedBy: "zhixin", Kind: api.ModelKind(m.Kind), Created: &created}
	if m.Kind == KindEmbedding {
		if m.Dimensions > 0 {
			d := m.Dimensions
			item.Dimensions = &d
		}
		return item
	}
	var tools, images bool
	var maxContext int
	for _, rt := range m.Live {
		if !rt.usable() {
			continue
		}
		tools = tools || rt.SupportsTools
		images = images || rt.SupportsImages
		if rt.ContextWindow > maxContext {
			maxContext = rt.ContextWindow
		}
	}
	modalities := []string{"text"}
	if images {
		modalities = append(modalities, "image")
	}
	outputLimit := maxOutputTokens
	efforts := slices.Clone(officialReasoningEfforts)
	defaultEffort := defaultReasoningEffort
	item.SupportsTools = &tools
	item.SupportsImages = &images
	item.InputModalities = &modalities
	item.MaxOutputTokens = &outputLimit
	item.ReasoningEfforts = &efforts
	item.DefaultReasoningEffort = &defaultEffort
	if maxContext > 0 {
		item.ContextWindow = &maxContext
	}
	return item
}

// Models answers in the OpenAI list shape so the client's connection test
// works unchanged; kind and dimensions tell chat and embedding models apart.
func (p *Proxy) Models(w http.ResponseWriter, r *http.Request) {
	if id := auth.MustPrincipal(r.Context()).KeyID; id != "" && !p.allowOpen(id, w, r) {
		return
	}
	snap := p.router.current()
	data := make([]api.Model, 0, len(snap.models))
	for _, m := range snap.models {
		if !m.usable() {
			continue
		}
		data = append(data, buildAPIModel(m))
	}
	httpx.WriteJSON(w, http.StatusOK, api.ModelList{Object: "list", Data: data})
}

// OpenModel 返回单个可用模型的元数据（GET /v1/open/models/{id}）。
// 模型不存在、未启用或没有可用路由时返回 404 not_found，与列表共用按密钥限流。
func (p *Proxy) OpenModel(w http.ResponseWriter, r *http.Request, id string) {
	if keyID := auth.MustPrincipal(r.Context()).KeyID; keyID != "" && !p.allowOpen(keyID, w, r) {
		return
	}
	m, ok := p.router.current().model(id)
	if !ok || !m.usable() {
		httpx.WriteProblem(w, r, http.StatusNotFound, httpx.CodeNotFound, "model not found")
		return
	}
	httpx.WriteJSON(w, http.StatusOK, buildAPIModel(m))
}

func (p *Proxy) QuotaStatus(w http.ResponseWriter, r *http.Request) {
	pr := auth.MustPrincipal(r.Context())
	day := p.day()
	// 对外一律按积分：成本微元只在服务端内部与管理后台对账出现，客户端拿到的已经是
	// 折好的积分，不再自己换算（docs/积分规则.md 第 10 条、ADR-0104）。面值只有配置
	// 一处来源，由 config.Load 校验为正数。
	perPoint := p.cfg.MicroYuanPerPoint
	out := api.LLMQuota{Day: openapi_types.Date{Time: p.dayTime()}}
	var used int64
	for _, k := range []Kind{KindChat, KindEmbedding, KindPDF} {
		kindUsed, err := p.quota.Used(r.Context(), pr.UserID, day, k)
		if err != nil {
			httpx.WriteInternal(w, r, p.log, err)
			return
		}
		used += kindUsed
		pts := MicroYuanToTenthPoints(kindUsed, perPoint)
		switch k {
		case KindChat:
			out.ChatUsedPoints = pts
		case KindEmbedding:
			out.EmbeddingUsedPoints = pts
		case KindPDF:
			out.PdfUsedPoints = pts
		}
	}
	out.UsedPoints = MicroYuanToPoints(used, perPoint)
	limit, err := p.dailyLimit(r.Context(), pr.UserID)
	if err != nil {
		httpx.WriteInternal(w, r, p.log, err)
		return
	}
	// 免费额度由积分配置而来，是面值的整数倍，这里的除法不会丢掉零头。
	out.FreePoints = limit / max(1, perPoint)
	if store, ok := p.quota.(SpendingStore); ok {
		usage, err := store.AccountUsageForTask(r.Context(), pr.UserID, day, "")
		if err != nil {
			httpx.WriteInternal(w, r, p.log, err)
			return
		}
		out.FreeRemaining = &usage.FreeRemaining
		out.ReservedPoints = &usage.ReservedPoints
		out.PaidUsedPoints = &usage.PaidUsedPoints
	}
	// 付费积分包括本地赠送额度池与支付宝即刻收余额（若已开通）。
	// 两者分开判知：未开通即刻收但有赠送记录时，用户侧仍能看到赠送池的已扣与可用整积分；
	// 开通即刻收且副本缺失时，已有赠送余额也照常显示。
	points, err := p.points.Points(r.Context(), pr.UserID, day)
	if err != nil {
		httpx.WriteInternal(w, r, p.log, err)
		return
	}
	if points.ChargedKnown || points.GrantTotal > 0 {
		charged := addSaturated(points.Charged, points.GrantUsedToday)
		out.ChargedPoints = &charged
	}
	if points.GrantTotal > 0 {
		grantRemaining := points.GrantRemaining
		out.GrantRemainingPoints = &grantRemaining
	}
	if points.RemainingKnown || points.GrantTotal > 0 {
		remaining := points.GrantRemaining
		if points.RemainingKnown {
			remaining = addSaturated(remaining, points.Remaining)
		}
		out.RemainingPoints = &remaining
	}
	httpx.WriteJSON(w, http.StatusOK, out)
}

func addSaturated(a, b int64) int64 {
	if a <= 0 {
		return max(0, b)
	}
	if b <= 0 {
		return a
	}
	if a > math.MaxInt64-b {
		return math.MaxInt64
	}
	return a + b
}

// dailyLimit 返回账号当天共用的免费成本上限（微元）：先看有没有按账号调整过的
// 额度，没有时用配置的默认值。调整写 llm_quota 表，不重启服务，下一次请求生效。
func (p *Proxy) dailyLimit(ctx context.Context, userID string) (int64, error) {
	limit, ok, err := p.quota.DailyLimit(ctx, userID)
	if err != nil {
		return 0, err
	}
	if ok {
		return limit, nil
	}
	return p.cfg.DailyMicroYuan, nil
}

// readBody 读入请求体并解成顶层字段；失败时已经写好 problem。
func (p *Proxy) readBody(w http.ResponseWriter, r *http.Request) (map[string]json.RawMessage, bool) {
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, p.cfg.MaxRequestBytes))
	if err != nil {
		var tooLarge *http.MaxBytesError
		if errors.As(err, &tooLarge) {
			httpx.WriteProblem(w, r, http.StatusRequestEntityTooLarge, httpx.CodePayloadTooLarge, fmt.Sprintf("request exceeds %d bytes", p.cfg.MaxRequestBytes))
			return nil, false
		}
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "could not read body")
		return nil, false
	}
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(body, &fields); err != nil || fields == nil {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "body is not a JSON object")
		return nil, false
	}
	return fields, true
}

// beginRequest 在读请求体之前核对邮箱状态、占用账号的并发名额与实例的内存预算。
// background 表示材料导入与索引补算这类可以等的请求，它们只能使用没有留给前台
// 的并发名额与内存。返回的 done 在请求结束时调用一次，归还并发名额与预算；返回
// false 时已经写好 problem，调用方直接结束。
func (p *Proxy) beginRequest(w http.ResponseWriter, r *http.Request, userID string, background bool) (done func(), ok bool) {
	if len(p.router.current().models) == 0 {
		httpx.WriteProblem(w, r, http.StatusServiceUnavailable, httpx.CodeUnavailable, "model proxy is not configured on this server")
		return nil, false
	}
	// 登录方式确认在读取请求体之前检查：没有一种确认过的账号拿 403，不消耗请求体
	// 读取、额度预留与上游调用。检查失败按服务端错误处理，不能当成“未确认”放过去。
	if p.cfg.RequireVerifiedContact && p.verifyContact != nil {
		verified, err := p.verifyContact(r.Context(), userID)
		if err != nil {
			httpx.WriteInternal(w, r, p.log, err)
			return nil, false
		}
		if !verified {
			httpx.WriteProblem(w, r, http.StatusForbidden, httpx.CodeContactUnverified,
				"verify one of your sign-in identities on the account page to use the hosted model quota")
			return nil, false
		}
	}
	// 并发上限同样在读取请求体之前检查：超出时回 429 与 Retry-After，不占请求体
	// 读取、额度预留与上游连接。名额在请求结束（含流式转发）时由 defer 归还。
	if !p.acquireConcurrency(userID, background) {
		httpx.TooMany(w, r, 1)
		return nil, false
	}
	// 实例预算按请求体大小预留：读到内存里的正文与替换模型名时重新编码的那一份
	// 各占一份，长度未知（chunked）时按上限算。占不到时同样回 429，账号并发名额
	// 立即归还。
	release, reserved := p.mem.reserveWorkload(p.requestBytes(r), background)
	if !reserved {
		p.releaseConcurrency(userID, background)
		httpx.TooMany(w, r, 1)
		return nil, false
	}
	return func() {
		release()
		p.releaseConcurrency(userID, background)
	}, true
}

// requestBytes 是请求体在实例预算里占用的字节数。转发前要把模型名换成来源侧的
// 名字，转发前会按解析后的字段重新编码一份正文，所以预留两倍；声明长度缺失
// 或超过上限时按上限算，客户端不能靠少写 Content-Length 少占预算。
func (p *Proxy) requestBytes(r *http.Request) int64 {
	if p.cfg.MaxRequestBytes <= 0 {
		return 0
	}
	size := r.ContentLength
	if size < 0 || size > p.cfg.MaxRequestBytes {
		size = p.cfg.MaxRequestBytes
	}
	return 2 * size
}

// findModel 解析当前快照中的同用途模型；失败时写入 problem。
func (p *Proxy) findModel(w http.ResponseWriter, r *http.Request, fields map[string]json.RawMessage, kind Kind) *liveModel {
	snap := p.router.current()
	if len(snap.models) == 0 {
		httpx.WriteProblem(w, r, http.StatusServiceUnavailable, httpx.CodeUnavailable, "model proxy is not configured on this server")
		return nil
	}
	var name string
	_ = json.Unmarshal(fields["model"], &name)
	m, ok := snap.model(name)
	if !ok || m.Kind != kind || !m.usable() {
		httpx.WriteProblemExtra(w, r, http.StatusBadRequest, httpx.CodeModelNotAllowed, "", map[string]any{"models": snap.modelNames(kind)})
		return nil
	}
	return m
}

// RequestOptions 是请求头里与调度有关的选项，由路由层从契约参数转进来。
type RequestOptions struct {
	// RoundBudgetMs 是客户端带来的本轮剩余预算，单位毫秒，见 roundDeadline。
	RoundBudgetMs *int64
	// SessionID 是客户端为一条讨论生成的稳定标识，见 sessionKey。
	SessionID *string
	// Standard 为真表示这是开放门（/v1/open/*）：请求与响应是标准 OpenAI
	// Responses 形状，不读知新的本轮预算与讨论标识扩展，流式正文原速转发不
	// 经过 stream_pacer，429 只按购买积分口径回答（ADR-0156 决定 3、4）。
	Standard bool
}

// Responses 转发客户端唯一的对话请求（ADR-0052）。服务端做字段白名单校验、
// 按上限校验或补齐 max_output_tokens、替换模型名并结算额度，事件原样转发；
// 请求体、响应体与流里的用量都不记录。本轮预算与讨论标识随 opts 传入，前者
// 约束整段回答、空闲等待与首字等待，后者让同一讨论的追问落到同一条来源。
func (p *Proxy) Responses(w http.ResponseWriter, r *http.Request, opts RequestOptions) {
	principal := auth.MustPrincipal(r.Context())
	userID := principal.UserID
	standard := opts.Standard
	// 用接入密钥调用的是用户自己的脚本与第三方工具，请求形状不受我们控制，
	// 按放宽的口径处理：不认识的字段删掉、超出范围的上限截断，不让整次请求
	// 因为一个用不上的参数失败。知新客户端用访问令牌，仍按 ADR-0052 的字段与
	// 上限严格校验。两扇门分开之后，放宽口径只出现在开放门（ADR-0063、
	// ADR-0156 决定 3）。
	lenient := principal.KeyID != ""
	done, ok := p.beginRequest(w, r, userID, false)
	if !ok {
		return
	}
	defer done()
	deadline := p.roundDeadline(opts.RoundBudgetMs)
	fields, ok := p.readBody(w, r)
	if !ok {
		return
	}
	model := p.findModel(w, r, fields, KindChat)
	if model == nil {
		return
	}
	if lenient {
		normalizeClientResponses(fields)
	}
	if !allowFields(w, r, fields, lenient, chatFields, clientHintFields) {
		return
	}
	if ok, detail := normalizeChatInputWithMode(fields, lenient); !ok {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, detail)
		return
	}
	if raw, ok := fields["instructions"]; ok && !isJSONString(raw) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "instructions must be a string")
		return
	}
	if raw, ok := fields["tools"]; ok && !functionToolsOnly(raw) {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "tools must be a list of functions")
		return
	}
	var stream bool
	if raw, ok := fields["stream"]; ok {
		if err := json.Unmarshal(raw, &stream); err != nil {
			httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "stream must be a boolean")
			return
		}
	}
	output, err := responsesOutputLimit(fields, lenient)
	if err != nil {
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, err.Error())
		return
	}
	purpose := "chat"
	if !standard {
		switch name := r.Header.Get("X-Zhixin-Purpose"); name {
		case "hint", "explain":
			purpose = name
		case "grade":
			// A grading task requires the structured result tool. A plain chat cannot
			// opt out of billing by setting a purpose header.
			if !hasGradeTool(fields["tools"]) {
				httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "grading requires grade_attempt")
				return
			}
			purpose = name
		}
	}
	r, day, ok := p.priceRequest(w, r, model.Name, purpose, fields, false)
	if !ok {
		return
	}
	reserve := p.budget(r, userID, day, model)

	// 流式响应套一层守卫：总时限从发起上游请求时开始，空闲时限从收到响应体之后
	// 开始；超时取消上游请求，阻塞中的读取随即返回。非流式沿用请求自身的 context
	// 加一份整段时限。两种时限都不超过本轮剩余预算。
	if !deadline.IsZero() && !p.now().Before(deadline) {
		writeRoundExpired(w, r)
		return
	}
	reqCtx := r.Context()
	var guard *streamGuard
	// totalFromBudget 表示非流式的整段时限取自客户端本轮预算；为假时到点的是服务端
	// 自己的上限，不能对客户端说“你的预算用完了”。
	var totalFromBudget bool
	if stream {
		streamCtx, release := streamContext(reqCtx)
		defer release()
		reqCtx, guard = p.newStreamGuard(streamCtx, deadline)
		defer guard.stop()
	} else if total, fromBudget := p.responseTimeout(deadline); total > 0 {
		totalFromBudget = fromBudget
		var cancel context.CancelFunc
		reqCtx, cancel = context.WithTimeout(reqCtx, total)
		defer cancel()
	}
	// 请求要用的能力先核对：带图片或 tools 时只走管理员核对过对应能力的路由，
	// 一条都没有时直接说明缺哪一种，不让请求发到读不了它的来源上。
	need := requiredCapabilities(fields)
	if !modelSupports(model, need) {
		httpx.WriteProblem(w, r, http.StatusBadGateway, httpx.CodeUpstreamFailed, capabilityDetail(need))
		return
	}
	session := routingSessionKey(userID, opts.SessionID, r.Header, fields["prompt_cache_key"], fields["input"])
	stripClientHints(fields)
	plan := attemptPlan{
		model:        model,
		session:      session,
		candidates:   p.router.candidates(model, session, need),
		reserve:      reserve,
		waitForWrite: !stream,
	}
	defer plan.finishDelivery(false)
	reply, err := p.dispatch(reqCtx, &plan, fields, stream, output, deadline)
	if err != nil {
		if r.Context().Err() != nil {
			return // client went away
		}
		if errors.Is(context.Cause(reqCtx), errStreamShutdown) {
			httpx.WriteProblem(w, r, http.StatusServiceUnavailable, httpx.CodeUnavailable, "server shutting down")
			return
		}
		budgetExpired := guard != nil && guard.fromBudget && (guard.expired.Load() ||
			errors.Is(err, errRoundExpired) ||
			(errors.Is(err, context.DeadlineExceeded) && !deadline.IsZero() && !p.now().Before(deadline)))
		if guard == nil && totalFromBudget {
			budgetExpired = errors.Is(err, context.DeadlineExceeded)
		}
		switch {
		case budgetExpired:
			writeRoundExpired(w, r)
			return
		case errors.Is(err, context.DeadlineExceeded):
			writeUpstreamTimeout(w, r, p.cfg.StreamTotalTimeout)
			return
		}
		if errors.Is(err, errInstanceBusy) {
			httpx.TooMany(w, r, 1)
			return
		}
		if errors.Is(err, ErrTaskConflict) {
			writeTaskConflict(w, r)
			return
		}
		if errors.Is(err, ErrQuotaExceeded) {
			p.writeQuotaExceeded(w, r, userID, day, KindChat, p.quotaReason(err, standard))
			return
		}
		if errors.Is(err, errRouteMissingPrice) {
			httpx.WriteProblem(w, r, http.StatusServiceUnavailable, httpx.CodeUnavailable, errRouteMissingPrice.Error())
			return
		}
		var budgetError quotaReservationError
		if errors.As(err, &budgetError) {
			httpx.WriteInternal(w, r, p.log, err)
			return
		}
		detail := "could not get a valid response from any model source"
		if errors.Is(err, errResponseTooLarge) {
			detail = fmt.Sprintf("provider response exceeds %d bytes", p.cfg.MaxResponseBytes)
		}
		// 所有候选都在交付有效输出之前失败了：客户端据此进入降级或恢复提示，
		// 不需要自己从状态码推断。
		httpx.WriteProblemExtra(w, r, http.StatusBadGateway, httpx.CodeUpstreamFailed, detail,
			map[string]any{"reason": "candidates_exhausted"})
		return
	}
	if reply.status < 200 || reply.status >= 300 {
		writeUpstreamStatus(w, r, reply.status, reply.retryAfter)
		return
	}
	adapter := newDSMLAdapter(reply.route, fields)
	if !stream {
		// 非流式正文在写回客户端期间仍占用实例预算：占位从读取响应时开始，写回
		// 结束之后才归还，否则并发写回时实际持有的字节会超过 MaxInstanceBytes。
		// 若需 DSML 改写，dispatch 已在结算之前完成改写并替换正文与占位。
		defer reply.releaseBody()
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(reply.status)
		n, writeErr := w.Write(reply.body)
		plan.finishDelivery(writeErr == nil && n == len(reply.body))
		return
	}

	defer reply.stream.Close()
	guard.watch(reply.stream, p.cfg.StreamIdleTimeout)
	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("X-Accel-Buffering", "no")
	w.WriteHeader(reply.status)
	var body io.Reader = guard
	if p.cfg.MaxResponseBytes > 0 {
		body = &streamLimit{body: body, left: p.cfg.MaxResponseBytes}
	}
	result, end, streamErr, clientWriteFailed := p.forwardStream(reqCtx, w, body, reply.stream, deadline, &reply.stats, adapter, !standard)
	outcome := end.outcome()
	outcome.sourceReached = true
	switch {
	case result.terminalDelivered:
		// 客户端收到终止事件就可以关流。此后的断开不改变已交付的结果，
		// 也不影响备用来源接手同一条讨论的后续请求。
		streamErr, clientWriteFailed = nil, false
	case r.Context().Err() != nil || clientWriteFailed:
		outcome = healthOutcome{reason: "客户端已取消请求"}
		result.clientCanceled = true
		result.userStopped = r.Context().Err() == context.Canceled && !clientWriteFailed
	case errors.Is(context.Cause(reqCtx), errStreamShutdown) && end == responseInterrupted:
		outcome = healthOutcome{reason: "服务停机中断回答"}
		result.clientCanceled = true
	case guard.fromBudget && guard.expired.Load():
		// 本轮预算在服务端这一侧用完：不是来源的故障，按取消计，不增加失败数。
		outcome = healthOutcome{reason: healthReasonRoundBudget}
		result.clientCanceled = true
	case errors.Is(streamErr, errResponseTooLarge):
		// 实例的响应字节上限到了：来源已经把这段回答生成并转出，是代理自己停下
		// 来的。按没有来源故障结束，不把代理的上限算成来源的毛病、让它进冷却。
		outcome = healthOutcome{reason: "流式响应超过上限", sourceReached: true}
		p.log.Warn("流式响应超过上限",
			slog.String("request_id", httpx.RequestIDFrom(r.Context())),
			slog.String("provider", reply.route.Provider.ID),
			slog.String("upstream_model", reply.route.UpstreamModel),
			slog.Int64("limit_bytes", p.cfg.MaxResponseBytes))
	}
	p.logStream(plan.model.Name, reply.route, &reply.stats, streamResult(reqCtx, end, streamErr, clientWriteFailed))
	result.firstMS = reply.firstMS
	if result.firstMS == 0 && !reply.started.IsZero() && !reply.stats.first.IsZero() && (result.delivered.text || result.delivered.tool) {
		result.firstMS = max(1, reply.stats.first.Sub(reply.started).Milliseconds())
	}
	result.outputLimited = end == responseOutputLimit
	p.finishAttempt(&plan, reply.attempt, result, reply.status, outcome)
}

// OpenResponses 是开放门的对话入口（ADR-0156 决定 3）：只接受个人 API Key，
// 按标准 OpenAI Responses 协议转发，与应用门共用同一台引擎。它不走知新的本轮
// 预算与讨论标识扩展，流式正文原速转发，额度只使用购买积分。
func (p *Proxy) OpenResponses(w http.ResponseWriter, r *http.Request) {
	if !p.allowOpen(auth.MustPrincipal(r.Context()).KeyID, w, r) {
		return
	}
	p.Responses(w, r, RequestOptions{Standard: true})
}

// allowOpen 扣一次开放门按密钥的限流令牌；超出时写好 429 rate_limited 并返回
// false。开放门的桶与应用门分开，外部脚本的突发流量不会挤占应用内的请求。
func (p *Proxy) allowOpen(keyID string, w http.ResponseWriter, r *http.Request) bool {
	if p.openLimits == nil {
		return true
	}
	if wait := p.openLimits.Take(keyID); wait > 0 {
		httpx.TooMany(w, r, wait)
		return false
	}
	return true
}

// 开放门只使用购买积分，提供方总预算不足时仍应说明充值无效。
func (p *Proxy) quotaReason(err error, standard bool) QuotaReason {
	reason := quotaReasonOf(err)
	if standard && reason != QuotaReasonProvider {
		return QuotaReasonPoints
	}
	return reason
}

// writeRoundExpired 表示这一轮回答的预算已经用完，服务端没有交付任何有效输出。
// 客户端据此进入降级或恢复提示，不再等待这一轮。
func writeRoundExpired(w http.ResponseWriter, r *http.Request) {
	httpx.WriteProblem(w, r, http.StatusGatewayTimeout, httpx.CodeUpstreamFailed,
		"this round's time budget is used up before a model source answered")
}

// writeUpstreamTimeout 表示到点的是服务端的整段时限，客户端本轮预算并没有用完：
// 说明文案不能写成“你的预算用完了”，否则客户端会把服务端的上限当成自己的状态。
func writeUpstreamTimeout(w http.ResponseWriter, r *http.Request, limit time.Duration) {
	detail := "model source did not answer within the server time limit"
	if limit > 0 {
		detail = fmt.Sprintf("model source did not answer within the server time limit of %s", limit)
	}
	httpx.WriteProblem(w, r, http.StatusGatewayTimeout, httpx.CodeUpstreamFailed, detail)
}

// maxSessionIDBytes 是客户端讨论标识的长度上限。超长或为空的标识按没有处理，
// 不让它影响路由选择，也不写进日志。
const maxSessionIDBytes = 64

// 第三方会话标识可以带前缀，例如 OpenCode 的 ses_ 加 64 位十六进制字符。
const maxClientSessionIDBytes = 128

// sessionKey 按账号散列讨论标识，供知新调度与来源的缓存亲和使用。
func sessionKey(userID string, raw *string, maxBytes int) string {
	if raw == nil {
		return ""
	}
	id := strings.TrimSpace(*raw)
	if id == "" || len(id) > maxBytes {
		return ""
	}
	sum := sha256.Sum256([]byte(userID + "\x00" + id))
	return hex.EncodeToString(sum[:16])
}

// routingSessionKey 依次取知新标识、第三方会话头、缓存键和首条用户消息。
func routingSessionKey(userID string, explicit *string, headers http.Header, cacheKey, input json.RawMessage) string {
	if key := sessionKey(userID, explicit, maxSessionIDBytes); key != "" {
		return key
	}
	for _, name := range []string{
		"X-OpenCode-Session", "X-Session-Affinity", "X-Session-Id",
		"X-DeepSeek-Harness-Session-Id", "X-OpenCode-Session-Id",
	} {
		id := headers.Get(name)
		if key := sessionKey(userID, &id, maxClientSessionIDBytes); key != "" {
			return key
		}
	}
	var id string
	if len(cacheKey) > 0 && json.Unmarshal(cacheKey, &id) == nil {
		if key := sessionKey(userID, &id, maxClientSessionIDBytes); key != "" {
			return key
		}
	}
	// 缺少标识时，只要保留首条用户消息，追加消息和变动的 instructions 都不影响调度。
	decoder := json.NewDecoder(bytes.NewReader(input))
	if start, err := decoder.Token(); err != nil || start != json.Delim('[') {
		return ""
	}
	for decoder.More() {
		var item struct {
			Type    string          `json:"type"`
			Role    string          `json:"role"`
			Content json.RawMessage `json:"content"`
		}
		if err := decoder.Decode(&item); err != nil {
			return ""
		}
		if item.Role != "user" || (item.Type != "" && item.Type != "message") {
			continue
		}
		content := item.Content
		if isJSONString(content) {
			var text string
			if json.Unmarshal(content, &text) != nil || strings.TrimSpace(text) == "" {
				return ""
			}
		} else if !isJSONArray(content) {
			return ""
		}
		var compact bytes.Buffer
		if json.Compact(&compact, content) != nil || compact.Len() <= 2 {
			return ""
		}
		// 独立的命名空间避免显式标识与消息派生的键重合。
		hash := sha256.New()
		hash.Write([]byte("first-user-message\x00" + userID + "\x00"))
		hash.Write(compact.Bytes())
		return "input:" + hex.EncodeToString(hash.Sum(nil)[:16])
	}
	return ""
}

// roundDeadline 把客户端带来的本轮剩余预算换成截止时间：客户端不给值时返回零
// 时间，只按本机时限执行；超过 RoundBudgetMax 的值按上限截断；值为 0 时截止
// 时间就是现在。传递的是一段时长而不是绝对时间，两端时钟不一致也不受影响。
func (p *Proxy) roundDeadline(raw *int64) time.Time {
	if raw == nil {
		return time.Time{}
	}
	left := time.Duration(*raw) * time.Millisecond
	if limit := p.cfg.RoundBudgetMax; limit > 0 && left > limit {
		left = limit
	}
	if left < 0 {
		left = 0
	}
	return p.now().Add(left)
}

// responseTimeout 是整段回答在服务端这一侧的时限：取 StreamTotalTimeout 与本轮
// 剩余预算中较小的一个，没有客户端预算时只按 StreamTotalTimeout。第二个返回值表示
// 这个时限是不是取自客户端预算，超时后的说明据此区分“这一轮预算用完”与“服务端
// 上限到点”。调用前已经核对过预算没有用完，所以有截止时间时返回值总是正的。
func (p *Proxy) responseTimeout(deadline time.Time) (time.Duration, bool) {
	limit := p.cfg.StreamTotalTimeout
	if deadline.IsZero() {
		return limit, false
	}
	if left := deadline.Sub(p.now()); limit <= 0 || left < limit {
		return left, true
	}
	return limit, false
}

// responsesOutputLimit 确定用于预留和转发的输出上限。访问令牌省略时使用 4096，
// 接入密钥省略或提供无效值时使用上限 32768，整数越界时取最近的边界。
func responsesOutputLimit(fields map[string]json.RawMessage, lenient bool) (int64, error) {
	raw, ok := fields["max_output_tokens"]
	var output int64
	switch {
	case lenient && (!ok || bytes.Equal(bytes.TrimSpace(raw), []byte("null"))):
		output = maxOutputTokens
	case !ok:
		output = defaultOutputTokens
	case json.Unmarshal(raw, &output) != nil:
		if !lenient {
			return 0, fmt.Errorf("max_output_tokens must be between %d and %d", minOutputTokens, maxOutputTokens)
		}
		if parsed, ok := parseLenientOutputFloat(raw); ok {
			output = parsed
		} else {
			output = maxOutputTokens
		}
	}
	if output < minOutputTokens || output > maxOutputTokens {
		if !lenient {
			return 0, fmt.Errorf("max_output_tokens must be between %d and %d", minOutputTokens, maxOutputTokens)
		}
		if output < minOutputTokens {
			output = minOutputTokens
		} else {
			output = maxOutputTokens
		}
	}
	fields["max_output_tokens"] = json.RawMessage(strconv.FormatInt(output, 10))
	return output, nil
}

// parseLenientOutputFloat 接受开放门常见的整型浮点数（例如 1024.0 或 1e3），
// 在转换前截断到允许区间，避免超大浮点数溢出 int64。
func parseLenientOutputFloat(raw json.RawMessage) (int64, bool) {
	var f float64
	if json.Unmarshal(raw, &f) != nil || math.IsNaN(f) || math.IsInf(f, 0) || f != math.Trunc(f) {
		return 0, false
	}
	switch {
	case f < float64(minOutputTokens):
		return minOutputTokens, true
	case f > float64(maxOutputTokens):
		return maxOutputTokens, true
	default:
		return int64(f), true
	}
}

// 对话输出上限的三个数字，单位是 token。客户端按上下文上限的四分之一计算，
// 最高取到 maxOutputTokens，服务端对访问令牌按同一组数字校验（ADR-0055）。
const (
	minOutputTokens     = 16
	maxOutputTokens     = 32768
	defaultOutputTokens = 4096
)

func isJSONArray(raw json.RawMessage) bool {
	trimmed := bytes.TrimSpace(raw)
	return len(trimmed) > 0 && trimmed[0] == '['
}

func isJSONString(raw json.RawMessage) bool {
	var s string
	return json.Unmarshal(raw, &s) == nil
}

// writeUpstreamStatus 把最后一次上游拒绝转给客户端。上游限流单独用
// `rate_limited` 与 `Retry-After` 表示：客户端据此提示稍后重试，与账号当天
// 额度用完（`quota_exceeded`）区分开。
func writeUpstreamStatus(w http.ResponseWriter, r *http.Request, status int, retryAfter string) {
	code, detail := httpx.CodeUpstreamFailed, "model source could not complete the request"
	switch {
	case keyRejected(status) || status < 400:
		status = http.StatusBadGateway
	case status == http.StatusTooManyRequests:
		code, detail = httpx.CodeRateLimited, "model source is temporarily rate limited"
		if retryAfter != "" {
			w.Header().Set("Retry-After", retryAfter)
		}
	}
	httpx.WriteProblem(w, r, status, code, detail)
}

// keyRejected 表示最后一个来源拒绝了服务端的 key。这是服务端的配置问题，
// 提供方的错误体里可能带着打码的 key、组织名与来源侧模型名，不转给客户端。
func keyRejected(status int) bool {
	return status == http.StatusUnauthorized || status == http.StatusForbidden
}

// chatFields 是转发前允许经过的 Responses 请求字段。客户端不发
// `previous_response_id`，服务端也不保存会话；`temperature` 与 `top_p` 仍然
// 放行，供管理端自测与排查使用，客户端不再发送这两个字段。
//
// `store` 放行但取值不由客户端决定：Responses 创建接口默认 `store: true`，
// 上游会把用户内容保存在模型来源一侧。转发前一律改写成 false。
var chatFields = map[string]bool{
	"model": true, "instructions": true, "input": true,
	"max_output_tokens": true, "temperature": true, "top_p": true,
	"stream": true, "tools": true, "tool_choice": true, "parallel_tool_calls": true,
	"reasoning": true, "text": true, "store": true,
}

// clientHintFields 是第三方 Responses 客户端常见、接受但不原样转发的字段。
// prompt_cache_key 参与会话调度，其他提示字段由服务端与来源决定。
var clientHintFields = map[string]bool{
	"prompt_cache_key": true, "prompt_cache_retention": true, "prompt_cache_options": true,
	"service_tier": true, "include": true,
}

func functionToolsOnly(raw json.RawMessage) bool {
	var tools []struct {
		Type string `json:"type"`
	}
	if json.Unmarshal(raw, &tools) != nil || tools == nil {
		return false
	}
	for _, tool := range tools {
		if tool.Type != "function" {
			return false
		}
	}
	return true
}

func allowFields(w http.ResponseWriter, r *http.Request, fields map[string]json.RawMessage, lenient bool, allowed ...map[string]bool) bool {
	for name := range fields {
		ok := false
		for _, set := range allowed {
			if set[name] {
				ok = true
				break
			}
		}
		if ok {
			continue
		}
		if lenient {
			// 第三方工具会带上服务端还没实现的字段；删掉再转发，比整次拒绝有用。
			delete(fields, name)
			continue
		}
		httpx.WriteProblem(w, r, http.StatusBadRequest, httpx.CodeInvalidRequest, "unsupported model request field")
		return false
	}
	return true
}

// stripClientHints 删掉接受但不转发的字段，剩下的才是交给来源的请求体。
func stripClientHints(fields map[string]json.RawMessage) {
	for name := range clientHintFields {
		delete(fields, name)
	}
}

// retryable 报告这个状态码是否换下一个来源再试：限流、服务端错误、key 被拒与
// 上游账户欠费都可能只是这个来源的问题；400、404、422 这类说明请求本身有问题，
// 换来源也一样，直接返回给客户端。402 的含义见 httpFailure 与 ADR-0075。
func retryable(status int) bool {
	return status == http.StatusUnauthorized || status == http.StatusForbidden ||
		status == http.StatusPaymentRequired ||
		status == http.StatusRequestTimeout || status == http.StatusTooManyRequests ||
		status >= 500
}

type chatReply struct {
	started time.Time
	firstMS int64

	stats      streamStats
	route      liveRoute
	status     int
	body       []byte
	stream     io.ReadCloser
	attempt    routeAttempt
	completion responseCompletion
	// retryAfter 是上游最后一次拒绝时给出的等待时长，原样转给客户端。
	retryAfter string
	// release 归还在读取非流式正文时占用的实例预算。正文交回写回方之后才调用，
	// 中间不能提前归还，否则写回期间这块字节没有被计入在途占用。
	release func()
}

// releaseBody 归还非流式正文的实例预算；没有预留或调用方已经归还时为空操作。
func (r *chatReply) releaseBody() {
	if r.release != nil {
		r.release()
		r.release = nil
	}
}

// dispatch tries the next candidate while a response can still be replaced.
// For a stream, ownership of its body and its settlement moves to Responses.
// deadline 是本轮截止时间，用于给每次流式尝试分到等待首个输出的时间。
func (p *Proxy) dispatch(ctx context.Context, plan *attemptPlan, fields map[string]json.RawMessage, stream bool, output int64, deadline time.Time) (chatReply, error) {
	var lastErr error = errors.New("no usable route")
	var reply chatReply
	// 预留按与客户端相同的口径估算：输入按请求里的文字与图片算，不按请求体
	// 字节数算；输出按常见长度占位。上游预留按未命中缓存估算，用户按有效交付计量。
	estimate := Usage{Input: estimateChatInput(fields), Output: reservedOutput(output)}
	plan.contextTokens = estimate.Input + output
	wait, _ := p.firstOutputBudget(plan, 0, deadline)
	plan.prepareRoutes(p.router, estimate, wait, nil)
	for i, rt := range plan.candidates {
		if !p.attemptsRemain(plan) {
			break
		}
		if err := ctx.Err(); err != nil {
			return reply, err
		}
		if !deadline.IsZero() && !p.now().Before(deadline) {
			return reply, errRoundExpired
		}
		body, err := responsesUpstreamBody(fields, rt, plan.session)
		if err != nil {
			return reply, err
		}
		var firstOutput time.Duration
		var budgetOnly bool
		if stream {
			firstOutput, budgetOnly = p.firstOutputBudget(plan, i, deadline)
		}
		attempt, started, err := p.beginAttempt(ctx, plan, rt, estimate)
		if err != nil {
			return reply, err
		}
		if !started {
			continue
		}
		reply = chatReply{route: rt, attempt: attempt}
		attemptStarted := p.now()
		resp, err := p.attempt(ctx, rt.Provider, upstreamResponsesPath, body, stream, firstOutput, plan.session)
		if err != nil {
			if budgetOnly && errors.Is(err, errFirstOutputTimeout) {
				// 最后一次尝试的首字时限就是这一轮剩下的时间，它到点说明预算用完；
				// 本轮总时限的计时器与首字时限的计时器可能同时到点，谁先触发都按
				// 预算用完结束，不算来源故障，也不让客户端收到 candidates_exhausted。
				p.finishAttemptStopped(plan, attempt, 0, Usage{}, true, roundBudgetHealth)
				return reply, errRoundExpired
			}
			// 响应头之前中断的尝试没有可交付内容，建立连接本身不计费。
			p.finishAttemptUnbilled(plan, attempt, 0, Usage{}, requestFailure(ctx, err))
			if ctx.Err() != nil {
				return reply, ctx.Err()
			}
			lastErr = err
			continue
		}
		reply.status = resp.StatusCode
		mediaType, _, mediaErr := mime.ParseMediaType(resp.Header.Get("Content-Type"))
		// 只在 2xx 时根据错误页识别无效响应。其他状态交给拒绝分支，
		// 以免响应格式覆盖来源级故障或丢失上游限流的等待时间。
		if !stream && reply.status >= 200 && reply.status < 300 &&
			(mediaType == "text/html" || mediaType == "application/problem+json") {
			resp.Body.Close()
			outcome := healthOutcome{reason: "响应类型不可用", scope: routeFailure, sourceReached: true}
			p.finishAttemptUnbilled(plan, attempt, reply.status, Usage{}, outcome)
			lastErr = errors.New("provider did not return a usable response")
			continue
		}
		if reply.status < 200 || reply.status >= 300 {
			resp.Body.Close()
			reply.retryAfter = resp.Header.Get("Retry-After")
			p.log.Warn("模型来源拒绝了请求",
				slog.String("request_id", httpx.RequestIDFrom(ctx)),
				slog.String("provider", rt.Provider.ID),
				slog.String("upstream_model", rt.UpstreamModel),
				slog.Int("status", reply.status),
			)
			p.finishAttemptUnbilled(plan, attempt, reply.status, Usage{}, httpFailure(reply.status, reply.retryAfter))
			if retryable(reply.status) {
				lastErr = nil
				continue
			}
			return reply, nil
		}
		if stream {
			if mediaErr != nil || mediaType != "text/event-stream" {
				// 来源用 2xx 回了一份整段响应（来源忽略了 stream，或者回的是错误
				// 体）。请求可能已经被处理并计费：响应里带 usage 就按 usage 结算，
				// 能解析成 Responses 响应对象就按正文估算输出，两者都拿不到时才按
				// 没有产生上游费用记 0（ADR-0070）。正文不转给客户端，换下一个来源。
				wait := 250 * time.Millisecond
				if firstOutput > 0 {
					wait = min(wait, firstOutput-p.now().Sub(attemptStarted))
				}
				amount, output := p.discardedUsage(resp.Body, mediaType, wait)
				outcome := healthOutcome{reason: "流式响应类型不可用", scope: routeFailure, sourceReached: true}
				if amount.Total() <= 0 && output <= 0 {
					p.finishAttemptUnbilled(plan, attempt, reply.status, amount, outcome)
				} else {
					p.finishAttemptFailed(plan, attempt, reply.status, amount, output, outcome)
				}
				lastErr = errors.New("provider did not return a chat stream")
				continue
			}
			// 首个有效输出之前先暂存，收到响应头、心跳与开场事件后仍能换路。
			if firstOutput <= 0 {
				reply.started = attemptStarted
				reply.stream = resp.Body
				return reply, nil
			}
			wait := firstOutput - p.now().Sub(attemptStarted)
			if !deadline.IsZero() {
				if left := deadline.Sub(p.now()); left < wait {
					wait = left
				}
			}
			gate := p.gateFirstOutput(resp.Body, wait, &reply.stats)
			if reason := reply.stats.gateResult(gate); reason != "" {
				p.logStream(plan.model.Name, rt, &reply.stats, reason)
			}
			if gate.timeout {
				resp.Body.Close()
				// 首字时限来自本轮预算时，是这一轮没有时间了，不算来源故障。
				if !deadline.IsZero() && !p.now().Before(deadline) {
					p.finishAttemptStopped(plan, attempt, reply.status, Usage{}, true, roundBudgetHealth)
					return reply, errRoundExpired
				}
				p.finishAttemptUnbilled(plan, attempt, reply.status, Usage{},
					healthOutcome{reason: "首个有效输出超时", scope: routeFailure, sourceReached: true})
				lastErr = errors.New("model source did not deliver output in time")
				continue
			}
			if gate.err != nil {
				resp.Body.Close()
				if ctx.Err() != nil {
					p.finishAttemptStopped(plan, attempt, reply.status, Usage{}, false, canceledHealth)
					return reply, ctx.Err()
				}
				reason := "首个有效输出之前中断"
				scope := routeFailure
				if errors.Is(gate.err, errStreamEventTooLarge) || errors.Is(gate.err, errStreamEncoding) {
					reason = gate.err.Error()
				} else if errors.Is(gate.err, errPreludeTooLarge) {
					reason = errPreludeTooLarge.Error()
				} else if errors.Is(gate.err, errReasoningPreludeTooLarge) {
					// 思考增量超过扫描上限不是来源故障，换下一条候选但不计入路由失败。
					reason = errReasoningPreludeTooLarge.Error()
					scope = noHealthFailure
				}
				p.finishAttemptUnbilled(plan, attempt, reply.status, Usage{},
					healthOutcome{reason: reason, scope: scope, sourceReached: true})
				lastErr = gate.err
				continue
			}
			if gate.failure != nil {
				resp.Body.Close()
				result, status, outcome := preludeFailure(gate.failure, resp.Header.Get("Retry-After"))
				// 首个有效输出之前收到终止事件：事件里没有用量时来源明确报告这次
				// 失败，按没有产生计费结算；带用量时按用量结算。
				if result.usage.Total() <= 0 {
					p.finishAttemptUnbilled(plan, attempt, reply.status, result.usage, outcome)
				} else {
					p.finishAttemptFailed(plan, attempt, reply.status, result.usage, 0, outcome)
				}
				lastErr = errors.New(outcome.reason)
				if status != 0 {
					reply.status, reply.retryAfter = status, outcome.retryAfter
					lastErr = nil
				}
				continue
			}
			reply.stream = &prefixed{head: bytes.NewReader(gate.buf), body: resp.Body}
			p.router.observeFirst(plan.model, rt, p.now().Sub(attemptStarted))
			reply.firstMS = max(1, p.now().Sub(attemptStarted).Milliseconds())
			p.metrics.ObserveLLMFirstOutput(plan.model.Name, rt.Provider.ID, p.now().Sub(attemptStarted))
			return reply, nil
		}
		// 非流式响应要整段读进内存再写回客户端：先按上限从实例预算里预留，
		// 占不到时没有写出任何内容，整次请求按实例繁忙结束，不换来源重试。
		release, reserved := p.mem.reserve(p.cfg.MaxResponseBytes)
		if !reserved {
			// 来源已经用 2xx 回了响应，可能已经计费，但正文被直接关掉、拿不到
			// 任何用量；客户端收到 429 会重试，这次不向账号结算，成本由实例承担。
			resp.Body.Close()
			p.finishAttemptUnbilled(plan, attempt, reply.status, Usage{},
				healthOutcome{reason: "服务端响应预算不足", sourceReached: true})
			return reply, errInstanceBusy
		}
		b, err := readResponse(resp.Body, p.cfg.MaxResponseBytes)
		resp.Body.Close()
		var response responseObject
		if err == nil {
			response, err = parseResponseObject(b)
		}
		amount := parseUsage(b, KindChat)
		if err != nil {
			// 这次正文不再写回，占位随尝试一起结束。
			release()
			outcome := healthOutcome{reason: "聊天响应不可用", scope: routeFailure, sourceReached: true}
			if ctx.Err() != nil {
				p.finishAttemptStopped(plan, attempt, reply.status, amount, false, canceledHealth)
				return reply, ctx.Err()
			}
			// 来源回了 2xx 但正文读不出来或解析不成响应对象：ADR-0070 定的是页面与
			// 错误体这类没有可用回答的正文记 0，与流式路径同一口径，不能退回到按输入
			// 估算扣额度；正文里带了 usage 时仍按 usage 结算。
			if amount.Total() <= 0 {
				p.finishAttemptUnbilled(plan, attempt, reply.status, amount, outcome)
			} else {
				p.finishAttemptFailed(plan, attempt, reply.status, amount, 0, outcome)
			}
			lastErr = err
			continue
		}
		end := responseEnd(response.Status, response.IncompleteDetails)
		outcome := end.outcome()
		outcome.sourceReached = true
		if outcome.scope != routeFailure {
			// 在结算前完成 DSML 改写：若实例内存不足或改写后超过响应上限，
			// 按未计费结束本次尝试，避免用户被扣费后收到 429/502。
			if adapter := newDSMLAdapter(rt, fields); adapter != nil && adapter.mayRewrite(b) {
				rewriteRelease, rewriteReserved := p.mem.reserve(p.cfg.MaxResponseBytes)
				if !rewriteReserved {
					release()
					p.finishAttemptUnbilled(plan, attempt, reply.status, amount,
						healthOutcome{reason: "服务端响应预算不足", sourceReached: true})
					return reply, errInstanceBusy
				}
				rewritten, rewriteErr := adapter.responseLimited(b, p.cfg.MaxResponseBytes)
				if rewriteErr != nil {
					rewriteRelease()
					release()
					p.finishAttemptUnbilled(plan, attempt, reply.status, amount,
						healthOutcome{reason: "改写后响应超过上限", sourceReached: true})
					return reply, rewriteErr
				}
				release()
				b, release = rewritten, rewriteRelease
			}
		}
		delivered := newDelivery(ctx)
		if outcome.scope != routeFailure {
			if adapter := newDSMLAdapter(rt, fields); adapter != nil {
				var normalized responseObject
				if json.Unmarshal(b, &normalized) == nil {
					response = normalized
				}
			}
			delivered.output(response.Output)
		}
		outputEstimate := estimateResponseOutput(response.Output)
		p.finishAttempt(plan, attempt, attemptResult{
			usage: amount, delivered: delivered, outputEstimate: outputEstimate,
			unbilled: end != responseCompleted && end != responseOutputLimit && outputEstimate <= 0 && amount.Total() <= 0,
			success:  end == responseCompleted, outputLimited: end == responseOutputLimit,
			firstMS: max(1, p.now().Sub(attemptStarted).Milliseconds()),
		}, reply.status, outcome)
		if outcome.scope == routeFailure {
			release()
			lastErr = errors.New(outcome.reason)
			continue
		}
		// 正文交给写回方，占位要等到写回结束才归还。
		reply.body, reply.completion, reply.release = b, end, release
		return reply, nil
	}
	if plan.providerRefusal != nil {
		return reply, plan.providerRefusal
	}
	if plan.started == 0 && plan.capacityBusy {
		return reply, errInstanceBusy
	}
	return reply, lastErr
}

// dispatch 在一次尝试结束时只有四种结果，下面四个函数分别收尾，是否换来源或
// 返回哪个错误仍留在 dispatch：按 0 结算、按来源用量或估算结算、被取消或预算
// 用完、拿到完整响应。

// finishAttemptUnbilled 结束一次没有可核对上游用量的尝试：请求没有发出、来源
// 明确拒绝，或响应正文不可用。usage 只进统计列，结算量固定为 0。
func (p *Proxy) finishAttemptUnbilled(plan *attemptPlan, attempt routeAttempt, status int, usage Usage, outcome healthOutcome) {
	p.finishAttempt(plan, attempt, attemptResult{usage: usage, unbilled: true}, status, outcome)
}

// finishAttemptFailed 结束一次已经到达来源、但失败或响应不可用的尝试：按来源
// 报告的 usage 结算，没有 usage 时按输出估算与输入估算补齐。
func (p *Proxy) finishAttemptFailed(plan *attemptPlan, attempt routeAttempt, status int, usage Usage, outputEstimate int64, outcome healthOutcome) {
	p.finishAttempt(plan, attempt, attemptResult{usage: usage, outputEstimate: outputEstimate}, status, outcome)
}

// finishAttemptStopped 只在交付前调用。取消或预算用完时，未取得实际用量的尝试记 0。
func (p *Proxy) finishAttemptStopped(plan *attemptPlan, attempt routeAttempt, status int, usage Usage, clientCanceled bool, outcome healthOutcome) {
	p.finishAttempt(plan, attempt, attemptResult{usage: usage, unbilled: usage.Total() <= 0, clientCanceled: clientCanceled}, status, outcome)
}

// firstOutputBudget 给这一次流式尝试分到等待首个有效输出的时间：不超过
// FirstOutputTimeout（没有配置时退回 HeaderTimeout），也不超过本轮剩余预算按
// 还能尝试的候选数平分的份额，首发与备用因此都落在同一轮预算内。返回的第二个值
// 表示这个时限取自本轮剩余预算、而且这是最后一次允许的尝试，它到点就等于预算
// 用完，调用方据此回 504 而不是把来源的首字超时当成来源故障。没有配置任何时限、
// 也没有客户端预算时返回 0，表示不设这个期限；本轮预算是否已经用完由 dispatch
// 在发起尝试之前核对。
func (p *Proxy) firstOutputBudget(plan *attemptPlan, index int, deadline time.Time) (time.Duration, bool) {
	limit := p.cfg.FirstOutputTimeout
	if limit <= 0 {
		limit = p.cfg.HeaderTimeout
	}
	if deadline.IsZero() {
		return limit, false
	}
	left := deadline.Sub(p.now())
	if left <= 0 {
		return 0, false
	}
	remaining := len(plan.candidates) - index
	if p.cfg.MaxAttempts > 0 {
		if room := p.cfg.MaxAttempts - plan.started; room < remaining {
			remaining = room
		}
	}
	if remaining < 1 {
		remaining = 1
	}
	share := left / time.Duration(remaining)
	if limit <= 0 || share < limit {
		return share, remaining <= 1
	}
	return limit, false
}

// upstreamResponsesPath 是来源侧接收对话请求的路径。来源都是 OpenAI 兼容地址，
// 以 /v1 结尾；管理员在后台配置来源时写的就是这个结尾。
const upstreamResponsesPath = "/responses"

// attempt 向一个来源发一次请求。eventStream 表示这是等待流式事件的聊天请求，
// 请求带上 Accept: text/event-stream；headerTimeout 大于 0 时，响应头必须在这段
// 时间内到达，否则尝试下一条路由。非流式聊天要等整段回答生成完才有响应头，传 0。
//
// session 是这条讨论的调度键，同时作为 OpenCode Go 通道要求的 `x-opencode-session`
// 头发出去：它的网关按这个头把同一会话的请求排到同一个上游，缺这个头直接回 400
// `MissingSessionID`。其余来源忽略这个头，只在地址指向 OpenCode 时才带。
func (p *Proxy) attempt(ctx context.Context, prov *liveProvider, path string, body []byte, eventStream bool, headerTimeout time.Duration, session string) (*http.Response, error) {
	actx, cancel := context.WithCancel(ctx)
	var gotConnection atomic.Bool
	actx = httptrace.WithClientTrace(actx, &httptrace.ClientTrace{
		GotConn: func(httptrace.GotConnInfo) { gotConnection.Store(true) },
	})
	req, err := http.NewRequestWithContext(actx, http.MethodPost, prov.BaseURL+path, bytes.NewReader(body))
	if err != nil {
		cancel()
		return nil, sourceConnectionError{err}
	}
	req.Header.Set("Content-Type", "application/json")
	if prov.APIKey != "" {
		req.Header.Set("Authorization", "Bearer "+prov.APIKey)
	}
	if eventStream {
		req.Header.Set("Accept", "text/event-stream")
	}
	host := strings.ToLower(req.URL.Hostname())
	if path == upstreamResponsesPath && (host == "opencode.ai" || strings.HasSuffix(host, ".opencode.ai")) {
		if session == "" {
			// 后台自测与探活没有讨论标识，用固定值即可：这个头只要求同一个会话内
			// 稳定，否则网关按缺少会话标识拒绝整次请求。
			session = "zhixin-probe"
		}
		req.Header.Set("x-opencode-session", session)
	}
	var timer *time.Timer
	if headerTimeout > 0 {
		timer = time.AfterFunc(headerTimeout, cancel)
	}
	resp, err := p.sendToProvider(req, prov)
	if timer != nil && !timer.Stop() {
		// 期限在 Do 返回前后到点：响应体已经被取消，当作超时。连接是否已经建立
		// 要单独记下，供来源健康判定使用。
		if err == nil {
			resp.Body.Close()
		}
		cancel()
		resp, err = nil, &firstOutputTimeoutError{timeout: headerTimeout, connected: gotConnection.Load()}
	}
	if err != nil {
		cancel()
		var timeout *firstOutputTimeoutError
		if !gotConnection.Load() && !errors.As(err, &timeout) {
			err = sourceConnectionError{err}
		}
		return nil, err
	}
	resp.Body = cancelOnClose{ReadCloser: resp.Body, cancel: cancel}
	return resp, nil
}

type cancelOnClose struct {
	io.ReadCloser
	cancel context.CancelFunc
}

func (c cancelOnClose) Close() error {
	err := c.ReadCloser.Close()
	c.cancel()
	return err
}

// writeQuotaExceeded 回 429 quota_exceeded，并带上当天按积分计的已用量、免费额度与
// 用完的是哪一种额度：客户端按 reason 决定是引导购买积分还是只说稍后再试。实例预算
// 是运维口径，不写进给用户的响应（docs/积分规则.md 第 10 条）。
func (p *Proxy) writeQuotaExceeded(w http.ResponseWriter, r *http.Request, userID, day string, kind Kind, reason QuotaReason) {
	if reason == QuotaReasonProvider {
		httpx.WriteProblemExtra(w, r, http.StatusTooManyRequests, httpx.CodeQuotaExceeded,
			"daily provider budget exhausted", map[string]any{"reason": string(reason)})
		return
	}
	if pr, ok := auth.PrincipalFrom(r.Context()); ok && pr.KeyID != "" {
		httpx.WriteProblemExtra(w, r, http.StatusTooManyRequests, httpx.CodeQuotaExceeded,
			"available points are not enough for this request", map[string]any{"reason": string(QuotaReasonPoints)})
		return
	}
	used, err := p.quota.Used(r.Context(), userID, day, "")
	if err != nil {
		httpx.WriteInternal(w, r, p.log, err)
		return
	}
	limit, err := p.dailyLimit(r.Context(), userID)
	if err != nil {
		httpx.WriteInternal(w, r, p.log, err)
		return
	}
	detail := "daily free allowance used up"
	switch reason {
	case QuotaReasonPoints:
		detail = "available points are not enough for this request"
	case QuotaReasonConsent:
		detail = "purchase authorization required"
	case QuotaReasonPolicy:
		detail = "spending limit reached"
	case QuotaReasonSyncing:
		detail = "the points balance is being synced; retry later"
	}
	httpx.WriteProblemExtra(w, r, http.StatusTooManyRequests, httpx.CodeQuotaExceeded, detail,
		map[string]any{
			"reason":           string(reason),
			"estimated_points": quotedPoints(r),
			"day":              day,
			"kind":             string(kind),
			"used_points":      MicroYuanToPoints(used, p.cfg.MicroYuanPerPoint),
			"free_points":      limit / max(1, p.cfg.MicroYuanPerPoint),
		})
}

// quotaReasonOf 读出预留被拒的原因；不是带原因的额度错误时按账号额度用完处理。
func quotaReasonOf(err error) QuotaReason {
	var quota *QuotaExceededError
	if errors.As(err, &quota) {
		return quota.Reason
	}
	return QuotaReasonAccount
}

// usageEnvelope 读 Responses 与 Embeddings 两种响应里的用量：对话是
// input_tokens、output_tokens 与 total_tokens，嵌入是 prompt_tokens 与
// total_tokens，两种都认，取值以实际出现的字段为准。
type usageEnvelope struct {
	Usage *struct {
		InputTokens  int64 `json:"input_tokens"`
		OutputTokens int64 `json:"output_tokens"`
		PromptTokens int64 `json:"prompt_tokens"`
		TotalTokens  int64 `json:"total_tokens"`
		// InputTokensDetails 是 Responses 在命中上下文缓存时给出的明细，命中量
		// 读 cached_tokens；没有这个对象表示来源不支持或这次没有命中数据。
		// 命中量用指针，用来区分“来源报了 0”（这次确实没有命中）与“来源没有
		// 这个字段”（这次拿不到命中数据）。
		InputTokensDetails *struct {
			CachedTokens *int64 `json:"cached_tokens"`
		} `json:"input_tokens_details"`
	} `json:"usage"`
}

// input 返回来源报告的输入量、其中命中缓存的部分，以及来源有没有给出缓存字段。
// 没有输入量时缓存命中量也不单列，因为没有可用的分母，也就不算一条缓存上报；
// 命中量超过输入量时按输入量截断。
func (u usageEnvelope) input() (input, cached int64, reported bool) {
	if u.Usage == nil {
		return 0, 0, false
	}
	input = u.Usage.InputTokens
	if u.Usage.InputTokensDetails != nil && u.Usage.InputTokensDetails.CachedTokens != nil {
		cached, reported = *u.Usage.InputTokensDetails.CachedTokens, true
	}
	if input <= 0 {
		return 0, 0, false
	}
	if cached > input {
		cached = input
	}
	if cached < 0 {
		cached = 0
	}
	return input, cached, reported
}

func (u usageEnvelope) tokens(kind Kind) int64 {
	if u.Usage == nil {
		return 0
	}
	if u.Usage.TotalTokens > 0 {
		return u.Usage.TotalTokens
	}
	if kind == KindEmbedding {
		return u.Usage.PromptTokens
	}
	// 客户端每个请求都发 store: false，Responses 的用量只随响应出现一次；
	// 没有 total_tokens 时按输入与输出相加。
	if u.Usage.InputTokens > 0 || u.Usage.OutputTokens > 0 {
		return u.Usage.InputTokens + u.Usage.OutputTokens
	}
	return 0
}

// usage 把 envelope 里的字段整理成一次调用的用量。聊天在来源只报总量时不填
// Input 与 Cached，让 Billed 退回按原始 token 记账，避免把未知的输入当成输出。
func (u usageEnvelope) usage(kind Kind) Usage {
	if u.Usage == nil {
		return Usage{}
	}
	if kind == KindEmbedding {
		return Usage{Input: u.tokens(kind)}
	}
	input, cached, reported := u.input()
	out := Usage{Input: input, Cached: cached, CachedReported: reported}
	if total := u.tokens(kind); total > 0 {
		out.Output = max(total-input, 0)
	} else {
		out.Output = max(u.Usage.OutputTokens, 0)
	}
	return out
}

type incompleteDetails struct {
	Reason string `json:"reason"`
}

type responseObject struct {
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

// roundExpiredError 表示本轮时间预算先于服务端总时限用完；它 unwrap 为
// context.DeadlineExceeded，让 Responses 在守卫计时器尚未触发时也能区分两种超时。
type roundExpiredError struct{}

func (roundExpiredError) Error() string { return context.DeadlineExceeded.Error() }
func (roundExpiredError) Unwrap() error { return context.DeadlineExceeded }

var errRoundExpired error = roundExpiredError{}

// errFirstOutputTimeout 表示等待来源首个有效输出（响应头）的时限到了。这个时限
// 可能取自本轮剩余预算，调用方据此区分来源慢与这一轮没有时间了。
var errFirstOutputTimeout = errors.New("llmproxy: 首个有效输出超时")

// firstOutputTimeoutError 是等待响应头超时的具体错误，带一个“连接是否已经建立”
// 的标记。两种情况都按路由故障归类：时限本身是代理设的，连接没建起来也不能证明
// 整个来源不可用，不能因此跳过同一来源下的其他路由。sourceReached 按连接状态区分。
type firstOutputTimeoutError struct {
	timeout   time.Duration
	connected bool
}

func (e *firstOutputTimeoutError) Error() string {
	return fmt.Sprintf("%v (no response within %s)", errFirstOutputTimeout, e.timeout)
}

func (e *firstOutputTimeoutError) Unwrap() error { return errFirstOutputTimeout }

// errResponseTooLarge 表示上游响应超过配置的字节上限。非流式响应在写响应头之前
// 发现，调用方按 upstream_failed 回 problem，而不是把半截响应交给客户端；流式
// 响应在转发途中发现，调用方结束这次转发，已转出的内容照常交付，但不把到达上限
// 当成来源故障。
var errResponseTooLarge = errors.New("llmproxy: 上游响应过大")

// errInstanceBusy 表示实例的在途字节预算已经用完。发现时还没有写出任何响应内容，
// 调用方按 429 回 problem，客户端稍后重试；这里不排队等待，托管请求本身可能持续
// 几分钟，排队只是把内存压力换成 goroutine 积压。
var errInstanceBusy = errors.New("llmproxy: 实例在途内存预算已用完")

// readResponse 最多读 maxBytes；maxBytes 非正表示不限制。超限时返回
// errResponseTooLarge，不返回部分内容。
func readResponse(body io.Reader, maxBytes int64) ([]byte, error) {
	if maxBytes <= 0 {
		return io.ReadAll(body)
	}
	b, err := io.ReadAll(io.LimitReader(body, maxBytes+1))
	if err != nil {
		return nil, err
	}
	if int64(len(b)) > maxBytes {
		return nil, errResponseTooLarge
	}
	return b, nil
}

// discardedUsage 读一份不会转给客户端的 2xx 响应体，取出 usage 与整段响应的输出
// 估算：有 usage 时以 usage 为准，没有时只要能解析成 Responses 响应对象就按正文
// 估算输出。实例响应预算不够或正文不是 JSON 时返回零值，调用方据此把这次尝试记为
// 没有产生上游费用。
func (p *Proxy) discardedUsage(body io.ReadCloser, mediaType string, wait time.Duration) (Usage, int64) {
	if mediaType != "application/json" || wait <= 0 {
		body.Close()
		return Usage{}, 0
	}
	release, reserved := p.mem.reserve(p.cfg.MaxResponseBytes)
	if !reserved {
		body.Close()
		return Usage{}, 0
	}
	// 来源已违反流式协议，读取结算信息不能一直占用备用路由的首字预算。
	timer := time.AfterFunc(wait, func() { _ = body.Close() })
	b, _ := readResponse(body, p.cfg.MaxResponseBytes)
	if timer.Stop() {
		_ = body.Close()
	}
	release()
	if amount := parseUsage(b, KindChat); amount.Total() > 0 {
		return amount, 0
	}
	response, err := parseResponseObject(b)
	if err != nil {
		return Usage{}, 0
	}
	return Usage{}, estimateResponseOutput(response.Output)
}

// parseUsage 从一段响应体里读用量，聊天与嵌入共用。额度结算、账号统计与路由
// 统计都靠它取数，同一条响应只解析一次，不再各解析一遍而口径不一。
func parseUsage(b []byte, kind Kind) Usage {
	var env usageEnvelope
	if json.Unmarshal(b, &env) != nil {
		return Usage{}
	}
	return env.usage(kind)
}

// streamGuard 在流式转发期间守住空闲与总时限。总时限从发起上游请求时开始，空闲
// 时限在两次读到数据之间计时；任一超时都取消上游请求，阻塞中的 Read 返回错误，
// 响应到此结束。不用 http.Client.Timeout，因为它只能给整次请求一个硬时限，分不
// 出空闲与总量，也无法在响应头已经写出之后换成 problem 响应。
type streamGuard struct {
	body        io.Reader
	cancel      context.CancelFunc
	idleTimeout time.Duration
	idle        *time.Timer
	total       *time.Timer
	// fromBudget 表示总时限取自本轮预算而不是 StreamTotalTimeout；到点后调用方
	// 把这次结束记成预算用完，不算来源故障。
	fromBudget bool
	expired    atomic.Bool
}

// newStreamGuard 创建可取消的上游 context 与守卫；总时限是 StreamTotalTimeout
// 与本轮剩余预算中较小的一个，创建时立即开始计时。
func (p *Proxy) newStreamGuard(ctx context.Context, deadline time.Time) (context.Context, *streamGuard) {
	ctx, cancel := context.WithCancel(ctx)
	guard := &streamGuard{cancel: cancel}
	total := p.cfg.StreamTotalTimeout
	if !deadline.IsZero() {
		if left := deadline.Sub(p.now()); total <= 0 || left < total {
			total, guard.fromBudget = left, true
		}
	}
	if total > 0 {
		guard.total = time.AfterFunc(total, guard.expire)
	}
	return ctx, guard
}

// expire 取消上游请求并记下时限到点，调用方据此区分来源故障与预算用完。
func (g *streamGuard) expire() {
	g.expired.Store(true)
	g.cancel()
}

// watch 绑定上游响应体并开始空闲计时；之后每次读到数据由 Read 重置计时器。
func (g *streamGuard) watch(body io.Reader, idleTimeout time.Duration) {
	g.body = body
	g.idleTimeout = idleTimeout
	if idleTimeout > 0 {
		g.idle = time.AfterFunc(idleTimeout, g.cancel)
	}
}

func (g *streamGuard) Read(b []byte) (int, error) {
	n, err := g.body.Read(b)
	if n > 0 && g.idle != nil {
		g.idle.Reset(g.idleTimeout)
	}
	return n, err
}

// stop 在转发结束时停掉计时器并取消 context；响应已经结束，取消不再影响客户端。
func (g *streamGuard) stop() {
	if g.idle != nil {
		g.idle.Stop()
	}
	if g.total != nil {
		g.total.Stop()
	}
	g.cancel()
}

// streamLimit 把一次流式转发限制在 left 字节以内。读满之后它只再从来源读一个
// 字节：读到了说明来源还有内容，以 errResponseTooLarge 结束，调用方据此分清代理
// 自己的上限与来源提前结束；要不到时按正常的 EOF 结束。io.LimitReader 截断之后
// 只回一个普通 EOF，转发代码看不出区别，来源因此会被误记成提前结束、进冷却。
type streamLimit struct {
	body io.Reader
	left int64
}

func (l *streamLimit) Read(p []byte) (int, error) {
	if l.left <= 0 {
		var probe [1]byte
		n, err := l.body.Read(probe[:])
		if n > 0 {
			return 0, errResponseTooLarge
		}
		return 0, err
	}
	if int64(len(p)) > l.left {
		p = p[:l.left]
	}
	n, err := l.body.Read(p)
	l.left -= int64(n)
	return n, err
}

const maxStreamQueueBytes = 256 << 10

type streamQueuedEvent struct {
	progress       streamProgress
	lines          [][]byte
	bytes          int
	textRunes      int
	completion     responseCompletion
	outputEstimate int64
	usage          Usage
}

// streamEventQueue 用有界字节队列分开读取上游与写回客户端：读取侧只在队列
// 装满时用背压暂停读取，单条大事件在队列为空时允许直接入队以免卡死。
type streamEventQueue struct {
	mu       sync.Mutex
	items    []streamQueuedEvent
	bytes    int
	maxBytes int
	closed   bool
	err      error
	wakeR    chan struct{}
	wakeW    chan struct{}
}

func newStreamEventQueue(maxBytes int) *streamEventQueue {
	return &streamEventQueue{
		maxBytes: maxBytes,
		wakeR:    make(chan struct{}, 1),
		wakeW:    make(chan struct{}, 1),
	}
}

func signalQueue(ch chan struct{}) {
	select {
	case ch <- struct{}{}:
	default:
	}
}

func (q *streamEventQueue) push(ctx context.Context, ev streamQueuedEvent) bool {
	for {
		q.mu.Lock()
		if q.closed || ctx.Err() != nil {
			q.mu.Unlock()
			return false
		}
		if len(q.items) == 0 || q.bytes+ev.bytes <= q.maxBytes {
			q.items = append(q.items, ev)
			q.bytes += ev.bytes
			q.mu.Unlock()
			signalQueue(q.wakeW)
			return true
		}
		q.mu.Unlock()
		select {
		case <-ctx.Done():
			return false
		case <-q.wakeR:
		}
	}
}

func (q *streamEventQueue) pop() (ev streamQueuedEvent, ok, done bool, err error) {
	q.mu.Lock()
	defer q.mu.Unlock()
	if len(q.items) > 0 {
		ev = q.items[0]
		q.items[0] = streamQueuedEvent{}
		q.items = q.items[1:]
		if len(q.items) == 0 {
			q.items = nil
		}
		q.bytes -= ev.bytes
		signalQueue(q.wakeR)
		return ev, true, false, nil
	}
	if q.closed {
		return streamQueuedEvent{}, false, true, q.err
	}
	return streamQueuedEvent{}, false, false, nil
}

func (q *streamEventQueue) finish(err error) {
	q.mu.Lock()
	q.closed = true
	q.err = err
	q.mu.Unlock()
	signalQueue(q.wakeW)
}

func (q *streamEventQueue) abort() {
	q.mu.Lock()
	q.closed = true
	q.mu.Unlock()
	signalQueue(q.wakeR)
}

func (p *Proxy) streamWriteTimeout(now func() time.Time, deadline time.Time) time.Duration {
	d := p.cfg.StreamWriteTimeout
	if d <= 0 {
		return 0
	}
	if !deadline.IsZero() {
		left := deadline.Sub(now())
		if left <= 0 {
			return time.Millisecond
		}
		if left < d {
			return left
		}
	}
	return d
}

// copyStream forwards SSE event by event, flushing at each blank line, and picks
// the last usage object it sees. Text deltas are paced (ADR-0116) so a source
// that returns several increments at once still reaches the client at a steady
// rate; the event content and order stay unchanged. Failed or incomplete
// terminal events take precedence over a trailing [DONE] marker. The returned
// error is the one that ended the read, so the caller can tell a source that
// stopped early from the proxy's own byte limit; a client write failure is
// reported separately and comes with a nil error.
func (p *Proxy) copyStream(w http.ResponseWriter, body io.Reader) (result attemptResult, end responseCompletion, streamErr error, clientWriteFailed bool) {
	closer, _ := body.(io.Closer)
	return p.copyStreamContext(context.Background(), w, body, closer, time.Time{})
}

func (p *Proxy) copyStreamContext(ctx context.Context, w http.ResponseWriter, body io.Reader, closer io.Closer, deadline time.Time) (result attemptResult, end responseCompletion, streamErr error, clientWriteFailed bool) {
	return p.forwardStream(ctx, w, body, closer, deadline, &streamStats{}, nil, true)
}

// paced 为真时正文增量按 stream_pacer 摊开（应用门，ADR-0116）；开放门传 false，
// 原速转发（ADR-0156 决定 3）。
func (p *Proxy) forwardStream(ctx context.Context, w http.ResponseWriter, body io.Reader, closer io.Closer, deadline time.Time, stats *streamStats, adapter *dsmlAdapter, paced bool) (result attemptResult, end responseCompletion, streamErr error, clientWriteFailed bool) {
	result.delivered = newDelivery(ctx)
	now := p.now
	if now == nil {
		now = time.Now
	}
	rc := http.NewResponseController(w)
	pacer := newStreamPacer(now, nil)
	pacer.stats = stats
	readCtx, readCancel := context.WithCancel(ctx)
	defer readCancel()
	q := newStreamEventQueue(maxStreamQueueBytes)
	readerDone := make(chan struct{})
	go func() {
		defer close(readerDone)
		defer func() { stats.readEnd = time.Now() }()
		rd := bufio.NewReaderSize(body, 64*1024)
		// 一次只暂存一个事件：先读完这个事件的各行，确认完整后再放入队列，
		// 写出协程因此不会把一个事件拆成半截写给客户端。
		var progress streamProgress
		for {
			block, err := readStreamEvent(rd)
			if len(block) > 0 {
				data := streamEventData(block)
				// 首字前已统计的事件只重放，预读到的后续字节仍按新事件处理。
				if stats.replay > 0 {
					stats.replay -= len(block)
				} else if len(data) > 0 {
					stats.event(time.Now())
				}
				if err != nil {
					if !json.Valid(data) && !bytes.Equal(data, []byte("[DONE]")) {
						q.finish(err)
						return
					}
					if block[len(block)-1] != '\n' {
						if len(block) == maxStreamEventBytes {
							q.finish(errStreamEventTooLarge)
							return
						}
						block = append(block, '\n')
					}
					block = append(block, '\n')
				}
				completion, usage := parseStreamData(data, &progress)
				lines, runes, adaptErr := adapter.event(block, data, &progress)
				if adaptErr != nil {
					q.finish(adaptErr)
					return
				}
				ev := streamQueuedEvent{
					progress:       progress,
					lines:          lines,
					textRunes:      runes,
					completion:     completion,
					outputEstimate: streamOutputTokens(data),
					usage:          usage,
				}
				for _, line := range lines {
					ev.bytes += len(line)
				}
				stats.runes += ev.textRunes
				if !q.push(readCtx, ev) {
					return
				}
			}
			if err != nil {
				q.finish(err)
				return
			}
		}
	}()
	stopReader := func() {
		q.abort()
		readCancel()
		if closer != nil {
			_ = closer.Close()
		}
		<-readerDone
	}
	writeLines := func(lines [][]byte) error {
		if timeout := p.streamWriteTimeout(now, deadline); timeout > 0 {
			if err := rc.SetWriteDeadline(now().Add(timeout)); err != nil && !errors.Is(err, http.ErrNotSupported) {
				return err
			}
			defer func() {
				_ = rc.SetWriteDeadline(time.Time{})
			}()
		}
		for _, line := range lines {
			if _, err := w.Write(line); err != nil {
				return err
			}
		}
		if err := rc.Flush(); err != nil && !errors.Is(err, http.ErrNotSupported) {
			return err
		}
		return nil
	}
	var delivered streamProgress
	var deliveredBytes int64
	var deliveredOutput bool
	defer func() {
		// 读端可能已经收到正文，写端却只交付了开场事件或部分工具参数。
		// 没有实际用量时，只有首个有效输出写回成功后才按估算结算。
		result.unbilled = !deliveredOutput && result.usage.Total() <= 0
		if end != responseInterrupted {
			result.terminalDelivered = deliveredOutput
			result.success = deliveredOutput && end == responseCompleted
			return
		}
		if clientWriteFailed || errors.Is(streamErr, errResponseTooLarge) {
			return
		}
		switch {
		case errors.Is(context.Cause(ctx), errStreamShutdown):
			_ = writeLines(delivered.failure("server_shutdown", "Server shutting down before response completed"))
		case ctx.Err() == nil && streamErr != nil:
			_ = writeLines(delivered.failure("upstream_disconnected", "Upstream disconnected before response completed"))
		}
	}()
	writeEvent := func(ev streamQueuedEvent) (writeErr error, canceled bool) {
		if paced && ev.textRunes > 0 {
			if !pacer.waitContext(ctx, ev.textRunes) {
				return ctx.Err(), true
			}
		}
		if err := ctx.Err(); err != nil {
			return err, true
		}
		return writeLines(ev.lines), false
	}
	heartbeatInterval := p.cfg.StreamHeartbeatInterval
	var hbTimer *time.Timer
	var hbCh <-chan time.Time
	if heartbeatInterval > 0 {
		hbTimer = time.NewTimer(heartbeatInterval)
		defer hbTimer.Stop()
		hbCh = hbTimer.C
	}
	resetHeartbeat := func() {
		if hbTimer == nil {
			return
		}
		if !hbTimer.Stop() {
			select {
			case <-hbTimer.C:
			default:
			}
		}
		hbTimer.Reset(heartbeatInterval)
	}
	heartbeatLine := [][]byte{[]byte(": keepalive\n\n")}
	for {
		if err := ctx.Err(); err != nil {
			stopReader()
			return result, end, err, false
		}
		ev, ok, done, readErr := q.pop()
		if ok {
			if p.cfg.MaxResponseBytes > 0 && deliveredBytes+int64(ev.bytes) > p.cfg.MaxResponseBytes {
				stopReader()
				return result, end, errResponseTooLarge, false
			}
			writeErr, canceled := writeEvent(ev)
			if canceled {
				stopReader()
				return result, end, writeErr, false
			}
			if writeErr != nil {
				stopReader()
				return result, end, nil, true
			}
			resetHeartbeat()
			delivered = ev.progress
			deliveredBytes += int64(ev.bytes)
			if !deliveredOutput {
				for _, block := range ev.lines {
					if ready, _ := firstOutputStreamEvent(streamEventData(block)); ready {
						deliveredOutput = true
						break
					}
				}
			}
			end = max(end, ev.completion)
			result.outputEstimate += ev.outputEstimate
			for _, line := range ev.lines {
				result.delivered.forwarded(line)
			}
			if ev.usage.Total() > 0 {
				result.usage = ev.usage
			}
			continue
		}
		if done {
			<-readerDone
			// 收尾刷新也可能阻塞，沿用每次事件写入的超时与剩余预算。
			if err := writeLines(nil); err != nil {
				return result, end, nil, true
			}
			return result, end, readErr, false
		}
		select {
		case <-ctx.Done():
		case <-q.wakeW:
		case <-hbCh:
			if ctx.Err() != nil {
				continue
			}
			if writeErr := writeLines(heartbeatLine); writeErr != nil {
				stopReader()
				return result, end, nil, true
			}
			resetHeartbeat()
		}
	}
}

// streamData 解析一条流事件的完成状态与用量：用量先取 response 包装里的一份，
// 没有再取事件自身的一份；[DONE] 只表示结束，不带用量。
func streamData(data []byte) (responseCompletion, Usage) {
	return parseStreamData(data, nil)
}

func parseStreamData(data []byte, progress *streamProgress) (responseCompletion, Usage) {
	if bytes.Equal(data, []byte("[DONE]")) {
		return responseCompleted, Usage{}
	}
	var event struct {
		Sequence int64 `json:"sequence_number"`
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
		return responseInterrupted, Usage{}
	}
	if progress != nil {
		progress.next = max(progress.next+1, event.Sequence+1)
		if event.Response.ID != "" {
			progress.id = event.Response.ID
		}
	}
	amount := event.Response.usage(KindChat)
	if amount.Total() <= 0 {
		amount = event.usage(KindChat)
	}
	if len(event.Error) > 0 && !bytes.Equal(event.Error, []byte("null")) {
		return responseFailed, amount
	}
	switch event.Type {
	case "response.completed":
		return responseCompleted, amount
	case "response.incomplete":
		return responseEnd("incomplete", event.Response.IncompleteDetails), amount
	case "response.failed", "response.error", "error":
		return responseFailed, amount
	}
	return responseInterrupted, amount
}
