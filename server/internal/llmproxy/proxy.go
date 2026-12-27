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
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"sync"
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
		item := api.Model{Id: m.Name, Object: "model", OwnedBy: "zhixin", Kind: api.ModelKind(m.Kind)}
		if m.Kind == KindEmbedding && m.Dimensions > 0 {
			d := m.Dimensions
			item.Dimensions = &d
		}
		data = append(data, item)
	}
	httpx.WriteJSON(w, http.StatusOK, api.ModelList{Object: "list", Data: data})
}

func (p *Proxy) QuotaStatus(w http.ResponseWriter, r *http.Request) {
	pr := auth.MustPrincipal(r.Context())
	day := p.day()
	// 账号按最小积分单位累计，展示按积分换算。采购成本不参与这份余额。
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
	// 积分只在开通收款的实例上有：当天已核销多少、副本里还剩多少，账号页按这两个
	// 数写“免费额度用完之后今天用了多少、还剩多少”（ADR-0069）。两个字段各按自己
	// 的数据是否可用决定返回与否：副本缺失时已核销积分照常返回，不跟着一起变 null。
	points, err := p.points.Points(r.Context(), pr.UserID, day)
	if err != nil {
		httpx.WriteInternal(w, r, p.log, err)
		return
	}
	if points.ChargedKnown {
		charged := points.Charged
		out.ChargedPoints = &charged
	}
	if points.RemainingKnown {
		remaining := points.Remaining
		out.RemainingPoints = &remaining
	}
	httpx.WriteJSON(w, http.StatusOK, out)
}

// dailyLimit 按最小积分单位返回账号每日免费额度。后台没有单独调整时采用实例默认值。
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

// 两种代理的预留都在尝试上游之前完成。前端必须分清任务冲突、实例繁忙、
// 账号额度和采购预算，不应把这些问题统一解释为来源无响应。
func (p *Proxy) writeAttemptProblem(w http.ResponseWriter, r *http.Request, day string, kind Kind, err error) bool {
	var reservation quotaReservationError
	switch {
	case errors.Is(err, errInstanceBusy):
		httpx.TooMany(w, r, 1)
	case errors.Is(err, ErrTaskConflict):
		writeTaskConflict(w, r)
	case errors.Is(err, ErrQuotaExceeded):
		pr := auth.MustPrincipal(r.Context())
		p.writeQuotaExceeded(w, r, pr.UserID, day, kind, quotaReasonOf(err))
	case errors.Is(err, errRouteMissingPrice):
		httpx.WriteProblem(w, r, http.StatusServiceUnavailable, httpx.CodeUnavailable, errRouteMissingPrice.Error())
	case errors.As(err, &reservation):
		httpx.WriteInternal(w, r, p.log, err)
	default:
		return false
	}
	return true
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
