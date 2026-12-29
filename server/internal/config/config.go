// Package config reads the server configuration from environment variables.
//
// Every secret (database password, upstream model key, admin token, the key
// that encrypts provider keys in the database) arrives through the
// environment; nothing is read from files in the repository. The exception is
// the release manifest and its trust data: the manifest path comes from
// ZHIXIN_RELEASE_FILE, the trusted-key file from ZHIXIN_RELEASE_TRUST_FILE and
// the replay state file from ZHIXIN_RELEASE_STATE_FILE; all three live outside
// the repository. See ADR-0009, ADR-0025 and ADR-0127.
package config

import (
	"errors"
	"fmt"
	"log/slog"
	"math"
	"net"
	"net/mail"
	"net/netip"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode"

	"github.com/BUPT521/zhixin/server/internal/glitchtip"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/payment"
	"github.com/BUPT521/zhixin/server/internal/release"
)

// Config is the complete runtime configuration of zhixin-api.
type Config struct {
	// Addr is the listen address, e.g. ":8080".
	Addr string
	// MetricsAddr is the optional listen address for Prometheus /metrics
	// (e.g. "127.0.0.1:9090"). Empty disables the metrics listener.
	MetricsAddr string
	// PprofAddr is the optional loopback-only listen address for net/http/pprof
	// (e.g. "127.0.0.1:6060"). Empty disables pprof.
	PprofAddr string
	// DatabaseURL is the PostgreSQL DSN required by all server commands.
	DatabaseURL string
	// DBMaxConns 与 DBMinConns 配置 PostgreSQL 连接池大小；避免默认 4 条连接在
	// 并发同步请求下饿死鉴权、额度与健康检查。
	DBMaxConns int32
	DBMinConns int32
	// DBMaxConnLifetime、DBMaxConnIdleTime 与 DBHealthCheckPeriod 控制连接复用与探活周期。
	DBMaxConnLifetime   time.Duration
	DBMaxConnIdleTime   time.Duration
	DBHealthCheckPeriod time.Duration
	// DBStatementTimeout、DBLockTimeout 与 DBIdleInTxSessionTimeout 保护连接池不被
	// 慢查询、等锁或空闲事务长期占满；设为 0 表示关闭对应上限。
	DBStatementTimeout       time.Duration
	DBLockTimeout            time.Duration
	DBIdleInTxSessionTimeout time.Duration
	// Alipay 是即刻收复用的支付宝应用凭证；为空表示这个实例没有配置收款。
	Alipay *payment.Gateway
	// NowPay 是即刻收直连的商品配置；为空表示不卖积分包，购买接口只回空余额。
	NowPay *NowPayConfig
	// Location decides where a "day" starts for the model quota.
	Location *time.Location

	AccessTTL  time.Duration
	RefreshTTL time.Duration

	// MaxJSONBytes caps ordinary JSON request bodies.
	MaxJSONBytes int64
	// BodyIdleTimeout 是读取请求体时两次读到数据之间允许的最长等待。读完、关闭
	// 或出错时清除，避免影响后续的 SSE 响应。
	BodyIdleTimeout time.Duration
	// BodyTotalTimeout limits the time to receive the complete request body.
	BodyTotalTimeout time.Duration
	// MaxBackupBytes caps a single uploaded backup snapshot.
	MaxBackupBytes int64
	// MaxAttachmentBytes caps one uploaded attachment object.
	MaxAttachmentBytes int64
	// UploadTempBudgetBytes caps the space reserved by concurrent backup and attachment uploads.
	UploadTempBudgetBytes int64
	UploadSessionDir      string
	// SyncMaxConcurrent caps sync commit pulls and pushes together per instance.
	SyncMaxConcurrent int64
	// MaxAccountAttachmentBytes 是一个账号全部附件的总量上限；超过时上传返回
	// 413 storage_full，并带上已用量与上限。
	MaxAccountAttachmentBytes int64
	// 两个方向的日用量分别计入账号和全站，并发数按方向独立计算。
	TransferUploadBytes, TransferDownloadBytes             int64
	TransferUploadGlobalBytes, TransferDownloadGlobalBytes int64
	TransferPerAccount, TransferPerIP, TransferGlobal      int
	// SyncPullMaxBytes 是一次拉取响应的字节上限：分页按它提前收尾，has_more
	// 为真，客户端继续拉下一页。
	SyncPullMaxBytes int64
	// AttachmentOrphanGrace 是未在活跃同步行中被引用的历史附件回收宽限期：
	// 上传刚完成尚未推送时或设备刚删除引用的短窗口内保留字节，超过宽限期再回收（Z11）。
	AttachmentOrphanGrace time.Duration
	// BackupsKept is how many snapshots are retained per account.
	BackupsKept int
	// BackupReconcileInterval 是对象存储对账的周期：列出 backups/ 下的对象，
	// 库里找不到对应元数据的遗留字节移入隔离区（ADR-0037、Z10）。设 0 表示只在启动
	// 时对账一次，之后不再重跑；彻底关闭（含启动那一次）使用 ReconcileEnabled。
	BackupReconcileInterval time.Duration
	// ReconcileEnabled 控制后台对象存储对账是否启用（含启动时那一次与周期任务，
	// 涵盖备份/附件与嵌入池），默认开启（Z10）。
	ReconcileEnabled bool
	// BlobDir is the local directory for backup and attachment bytes. Used
	// when S3 is not configured.
	BlobDir string
	// S3 configures S3-compatible object storage; an empty endpoint means the
	// local directory is used instead (ADR-0016).
	S3 objectstore.S3Config
	// ApplySchema runs schema.sql on startup; meant for a fresh database.
	ApplySchema bool

	// AuthRatePerSecond 与 AuthBurst 是登录、注册按来源地址的令牌桶参数；
	// RefreshRatePerSecond 与 RefreshBurst 是刷新令牌按账号与地址的参数。
	// 设 AuthRatePerSecond 为 0 关闭限流（本地联调与测试用）。
	AuthRatePerSecond    float64
	AuthBurst            int
	RefreshRatePerSecond float64
	RefreshBurst         int
	// LoginFailRatePerSecond 与 LoginFailBurst 是按规范化邮箱计数的登录失败
	// 预算：默认约每分钟补一个令牌、最多攒十个，超出的尝试短暂返回 429。
	LoginFailRatePerSecond float64
	LoginFailBurst         int
	// RegisterGlobalRatePerSecond 与 RegisterGlobalBurst 是注册的全局上限：
	// 除按来源地址限流外，整个实例共用一个注册额度（ADR-0037）。设 0 关闭。
	RegisterGlobalRatePerSecond float64
	RegisterGlobalBurst         int
	// RegisterEmailDomains 是注册允许的邮箱域名，按 @ 之后的部分精确匹配，
	// 例如 bupt.cn。为空表示不限制后缀；* 表示不限制（ADR-0085）。
	RegisterEmailDomains []string
	// Argon2MemoryBudgetMiB 是密码哈希同时占用的内存预算；并发上限由它除以
	// 单次哈希的 64 MiB 算出，注册、登录、重设密码与删号共用这个上限。
	Argon2MemoryBudgetMiB int
	// MaxSessionsPerUser 是每个账号保留的会话数上限，新登录超过时删最旧的。
	MaxSessionsPerUser int
	// RateLimitKeys 是每个进程内限流器保留的最大桶数；超过时清理空闲桶或淘汰
	// 最久未用的键，避免按地址分桶的表无限增长。
	RateLimitKeys int

	// UploadRatePerSecond 与 UploadBurst 限制备份与附件上传按账号的速率；
	// 这两类请求会先落临时文件，设 0 关闭。
	UploadRatePerSecond float64
	UploadBurst         int

	// 邮箱验证与找回密码的发信。SMTPAddr 为空时这些接口返回 503；MailLog
	// 只在本机联调时把邮件写进日志，生产不能打开。
	SMTPAddr     string
	SMTPFrom     string
	SMTPUsername string
	SMTPPassword string
	SMTPTLS      string
	MailLog      bool
	// CodeSecret 是验证码 HMAC 的密钥；为空时每次启动随机生成，旧验证码随
	// 重启失效。生产应固定一个随机值，才不会因为重启让用户重发。
	CodeSecret string
	CodeTTL    time.Duration
	// CodeCooldown 是同一账号两次发送验证码的最小间隔。
	CodeCooldown time.Duration
	// CodeRatePerSecond 与 CodeBurst 限制发送验证码与重设密码的尝试，按账号
	// 或来源地址计；设 0 关闭。
	CodeRatePerSecond float64
	CodeBurst         int
	// MailGlobalRatePerSecond 与 MailGlobalBurst 是整个实例的发信上限，与按地址、
	// 按收件地址的桶同时生效：换大量新邮箱请求验证码也绕不过去。设 0 关闭。
	MailGlobalRatePerSecond float64
	MailGlobalBurst         int
	// SMTPMaxConcurrent 是同时占用的 SMTP 连接数，SMTPMaxAttempts 是一次发送
	// 对临时失败的总尝试次数，SMTPMaxRetryAfter 是愿意等待服务商限速的上限。
	SMTPMaxConcurrent int
	SMTPMaxAttempts   int
	SMTPMaxRetryAfter time.Duration

	// FeedbackRatePerSecond 与 FeedbackBurst 限制应用内反馈的提交，按来源地址
	// 计；设 0 关闭。
	FeedbackRatePerSecond float64
	FeedbackBurst         int
	// FeedbackGlobalRatePerSecond 与 FeedbackGlobalBurst 是反馈写入的全局上限，
	// 与按地址的桶同时生效，防止换地址把整张表刷满。
	FeedbackGlobalRatePerSecond float64
	FeedbackGlobalBurst         int
	// FeedbackKeepDays 是反馈的保留天数；更早的行由每日清理删除，正文与联系
	// 方式不无限期保留。设 0 关闭每日清理。
	FeedbackKeepDays int
	// TelemetrySecret 是匿名安装标识的 HMAC 密钥（ADR-0019）；为空时每次启动
	// 随机生成，重启后同一个安装会被当成新的，留存数字偏高。
	TelemetrySecret string
	// TelemetryRatePerSecond 与 TelemetryBurst 限制匿名活跃上报，按来源地址计；
	// 设 0 关闭。
	TelemetryRatePerSecond float64
	TelemetryBurst         int
	// TelemetryGlobalRatePerSecond 与 TelemetryGlobalBurst 是匿名上报的全局写入
	// 上限，含义与反馈的全局上限相同。
	TelemetryGlobalRatePerSecond float64
	TelemetryGlobalBurst         int
	// TrustedProxies 是允许写入 X-Forwarded-For 的反向代理地址或网段。只有直接
	// 对端落在其中时才相信这个头的末项；没有配置时只看直接对端，客户端自己写
	// 这个头也换不到另一个限流桶。
	TrustedProxies []netip.Prefix

	// ReleaseFile 是发布清单文件；为空表示还没有对外发布过安装包，更新检查
	// 返回空数组。
	ReleaseFile string
	// ReleaseTrustFile 是可信发布密钥文件；ReleaseFile 非空时必须配置。
	ReleaseTrustFile string
	// ReleaseStateFile 记录已接受的最大序号与每个平台的最高构建号；ReleaseFile
	// 非空时必须配置，加载通过的清单会原子写回这里。
	ReleaseStateFile string
	// ReleaseManifest 是清单外层签名；没有外层签名或清单已过期、疑似回放时为空，
	// 更新检查只返回空列表。
	ReleaseManifest *release.Manifest
	// Releases 是启动时从 ReleaseFile 读入并验证过的清单，见 release.Load。
	Releases []release.Entry

	LLM LLMConfig
	// SpeechAPIKey 只用于豆包流式语音识别，不复用聊天模型的密钥。
	SpeechAPIKey     string
	SpeechResourceID string

	// AdminToken 是管理后台的令牌；为空时 /admin 一律 404。
	AdminToken string
	// GlitchTipURL 与 GlitchTipToken 是错误上报页签的可选配置；两者同时为
	// 空时页签显示未配置，只设置其中一个会在启动时报错。令牌只在服务端使用。
	GlitchTipURL   string
	GlitchTipToken string
	// AdminRatePerSecond 与 AdminBurst 限制管理令牌校验失败的次数，按来源地址
	// 计；设 0 关闭。
	AdminRatePerSecond float64
	AdminBurst         int
	// SecretKey 是加密数据库里模型来源 key 的 32 字节密钥（ZHIXIN_SECRET_KEY）。
	// 为空时不能保存带 key 的来源，已保存的 key 也无法解密。
	SecretKey []byte
	// SecretKeyPrevious 是主密钥轮换期间的上一把密钥（ZHIXIN_SECRET_KEY_PREVIOUS），
	// 格式与 SecretKey 相同；为空表示没有配置。它只用于读取旧密文，新写入的密文
	// 一律用 SecretKey 加密。
	SecretKeyPrevious []byte
}

// NowPayConfig 是即刻收直连的商品配置（ZHIXIN_NOWPAY_*），决定按积分包卖聊天
// 额度。商品、档位与价格都在「即刻收」小程序里配置，这里只放商品 ID、返回地址与
// 积分折算比例。
type NowPayConfig struct {
	// ProductID 是小程序商品详情页复制的外部商品 ID，不能由应用生成。
	ProductID string
	// CallbackURL 只在购买页返回之后跳转用，不是到账通知；留空时由客户端自己回到
	// 应用。配置时必须是 HTTPS 地址。
	CallbackURL string
}

// parseNowPay 读即刻收的商品配置并做自检。商品 ID 走 128 个字符以内的字母数字与
// 连接符，保持与支付宝返回的形态一致，也避免把配置错误带进签名。积分折算比例在
// LLMConfig 里统一读取，购买、核销与前台展示共用同一个值。
func parseNowPay(get func(string, string) string, productID string) (*NowPayConfig, error) {
	if len(productID) > 128 || !productIDPattern.MatchString(productID) {
		return nil, errors.New("ZHIXIN_NOWPAY_PRODUCT_ID 必须是「即刻收」小程序里的商品 ID")
	}
	callback := strings.TrimSpace(get("ZHIXIN_NOWPAY_CALLBACK_URL", ""))
	if callback != "" {
		parsed, err := url.Parse(callback)
		if err != nil || parsed.Scheme != "https" || parsed.Hostname() == "" ||
			parsed.User != nil || parsed.Fragment != "" || len(callback) > 512 {
			return nil, errors.New("ZHIXIN_NOWPAY_CALLBACK_URL 必须是 HTTPS 地址，且不带账号信息与片段")
		}
	}
	return &NowPayConfig{ProductID: productID, CallbackURL: callback}, nil
}

var productIDPattern = regexp.MustCompile(`^[A-Za-z0-9_-]{4,128}$`)

// LLMConfig configures the model proxy.
//
// Sources and models come from the admin page (llm_provider, llm_model and
// llm_route); there is no environment-variable source any more, see
// ADR-0035.
type LLMConfig struct {
	// RestrictProviders requires public HTTPS endpoints for database sources.
	RestrictProviders bool
	// DailyFreePoints 是每个账号每天的免费积分，聊天与嵌入共用，按自然日重置
	// （docs/积分规则.md 第 2 条）。对外的额度一律按积分配置与展示。
	DailyFreePoints int64
	// DailyMicroYuan 和 MicroYuanPerPoint 延用旧存储字段名，值是积分子单位。
	DailyMicroYuan    int64
	MicroYuanPerPoint int64
	// ProviderDailyMicroYuan 是按采购报价计算的独立上游成本上限。
	ProviderDailyMicroYuan int64
	// MaxRequestBytes caps a proxied request body (images are inlined as base64).
	MaxRequestBytes int64
	// RequireVerifiedContact 要求账号至少有一种登录方式已经确认才开放托管额度；
	// 为真时聊天与嵌入入口对没有确认过的账号返回 403 contact_unverified。
	RequireVerifiedContact bool
	// ConcurrentPerUser 是同一账号同时进行的托管请求上限；在读取请求体之前就
	// 检查，超出的请求直接 429。
	ConcurrentPerUser int
	// OpenRatePerSecond 与 OpenBurst 是开放门按模型代理密钥的令牌桶参数：外部
	// 脚本的突发流量与应用内的请求各自限流，互不挤占（ADR-0156 决定 3）。
	// 速率非正表示关闭开放门的独立限流。
	OpenRatePerSecond float64
	OpenBurst         int
	// MaxInstanceBytes 是整个实例同时在途的托管请求可占用的内存上限，按字节计。
	// 请求体、非流式响应与嵌入批次在读写之前从这一份预算里预留，占不到时返回
	// 429；它把实例内存与账号数量解耦（ADR-0036）。输出上限放大到 32768 token
	// 之后，默认值跟着放大到 512 MiB，同时在途的请求数因此不会被压到个位数
	// （ADR-0053）。
	MaxInstanceBytes int64
	// MaxResponseBytes 是一次响应的字节上限。非流式响应超过时按
	// upstream_failed 处理，避免一次请求把内存与带宽占满；流式响应超过时由代理
	// 结束转发，已经转出的内容照常交付，这次结束不记来源故障。
	MaxResponseBytes int64
	// StreamIdleTimeout 是流式响应两次收到数据之间的最长等待；超过时中断上游
	// 请求并结束响应。
	StreamIdleTimeout time.Duration
	// StreamTotalTimeout 是一次流式响应的总时限。
	StreamTotalTimeout time.Duration
	// StreamWriteTimeout 是流式响应向客户端写出单个事件并刷新的最长等待；超时按
	// 客户端断开处理，避免慢客户端或半开连接长期占住实例名额与上游连接。
	StreamWriteTimeout time.Duration
	StreamDrainTimeout time.Duration
	// StreamHeartbeatInterval 是流式响应在没有事件可写时补发 SSE 注释心跳的间隔；
	// 设为 0 表示不主动补发心跳。
	StreamHeartbeatInterval time.Duration
	// EmbeddingMaxInputs caps the number of inputs in one embeddings request.
	EmbeddingMaxInputs int
	// MaxAttempts caps how many sources one request may try.
	MaxAttempts int
	// HeaderTimeout is how long a source may take to send response headers for
	// a streamed chat or an embeddings request before the next source is tried.
	HeaderTimeout time.Duration
	// FirstOutputTimeout 是一次流式聊天尝试等待首个有效输出的上限，答案是多条
	// 候选时再按本轮剩余预算平分，首发与备用因此都落在同一轮预算内。它只约束
	// 首个输出之前，交付正文之后的等待由 StreamIdleTimeout 约束。
	FirstOutputTimeout time.Duration
	// RoundBudgetMax 是服务端接受的本轮预算上限：客户端在请求头里带本轮剩余
	// 时间，值再大也只按这个上限执行，整段回答、空闲等待与首字等待都不超过它。
	RoundBudgetMax time.Duration
	// ForegroundReserved 是每个账号为聊天与检索查询保留的并发名额：材料导入与
	// 索引补算只能使用其余名额，两者合计仍不超过 ConcurrentPerUser。后台至少
	// 保留一个名额，所以设得等于并发上限也不会把后台完全挡住；设 0 表示不为
	// 前台保留，后台可以使用全部名额。
	ForegroundReserved int
	// BackgroundInstancePercent 是实例在途字节预算中后台批次最多占用的百分比，
	// 其余留给前台。0 与 100 都表示不单独限制后台，具体比例按并发走查确定。
	BackgroundInstancePercent int
	// PDFParserProvider 选择按页精细解析后端：http 表示自托管的 HTTP 适配器，
	// paddleocr 表示 PaddleOCR 官方托管 API；为空时按已填写的地址或令牌推断。
	PDFParserProvider string
	// PDFParserURL 与 PDFParserKey 是 http 模式的上游地址与鉴权密钥；为空时
	// `/v1/materials/pdf/parse` 返回 503，不扣减积分（ADR-0132、ADR-0151）。
	PDFParserURL string
	PDFParserKey string
	// PaddleOCRToken 是 PaddleOCR 官方托管 API 的访问令牌；与
	// ZHIXIN_PDF_PARSER_URL 互斥，token 只用于向官方服务提交与查询任务。
	PaddleOCRToken string
	// PDFParserProfile 标识引擎版本与识别参数，off 关闭复用。
	PDFParserProfile string
	// PDFParserPageMicroYuan 是每页精细解析的默认采购成本单价（微元），
	// 默认 2000 微元/页；用户侧页价由积分价目 llm_tariff 单独维护。
	PDFParserPageMicroYuan int64
	// PDFParserTimeout 是一次云端 PDF 解析的总超时；上游卡住时按上游失败结算 0，
	// 避免长期占用账号并发名额与在途积分预留。
	PDFParserTimeout time.Duration
}

// Load builds a Config from getenv (normally os.Getenv).
// MaxDailyFreePoints 是每日免费积分与按账号调整值的上限。上限让免费积分乘面值不会
// 溢出 int64，也挡住把成本微元误填成积分的配置；管理后台按同一上限校验。
const MaxDailyFreePoints = 1000000

// PointUnits 是账本精度：1 积分 = 10,000 个记账单位 = 10,000 个基准输入 Token
// （空闲时段未命中缓存输入按官方 5 折 0.50 元/百万 Token 计，即 0.005 元/分），
// 不参与采购报价换算。
const PointUnits int64 = 10000

func Load(getenv func(string) string) (Config, error) {
	return load(getenv, nil)
}

// Preview 使用启动校验规则，跳过会更新本机发布状态文件的清单读取。
func Preview(getenv func(string) string, resolved map[string]string) (Config, error) {
	return load(getenv, resolved)
}

func load(getenv func(string) string, resolved map[string]string) (Config, error) {
	var errs []error
	get := func(key, def string) string {
		v := strings.TrimSpace(getenv(key))
		if v == "" {
			v = def
		}
		if resolved != nil {
			resolved[key] = v
		}
		return v
	}
	fnum := func(key, def string) float64 {
		v := get(key, def)
		f, err := strconv.ParseFloat(v, 64)
		if err != nil || math.IsNaN(f) || math.IsInf(f, 0) || f < 0 {
			errs = append(errs, fmt.Errorf("%s: want a finite non-negative number such as 0.2", key))
			return 0
		}
		return f
	}
	dur := func(key, def string) time.Duration {
		d, err := time.ParseDuration(get(key, def))
		if err != nil || d <= 0 {
			errs = append(errs, fmt.Errorf("%s: want a positive duration such as 1h", key))
		}
		return d
	}
	num := func(key, def string) int64 {
		n, err := strconv.ParseInt(get(key, def), 10, 64)
		if err != nil || n <= 0 {
			errs = append(errs, fmt.Errorf("%s: want a positive integer", key))
		}
		return n
	}
	// nonnegNum 解析允许取 0 的整数：这类配置用 0 表示关闭或“不单独限制”。
	nonnegNum := func(key, def string) int64 {
		n, err := strconv.ParseInt(get(key, def), 10, 64)
		if err != nil || n < 0 {
			errs = append(errs, fmt.Errorf("%s: want a non-negative integer such as 0", key))
		}
		return n
	}
	// nonnegDur 解析允许取 0 的时长：0 表示关闭周期任务，启动时那次照常执行。
	nonnegDur := func(key, def string) time.Duration {
		d, err := time.ParseDuration(get(key, def))
		if err != nil || d < 0 {
			errs = append(errs, fmt.Errorf("%s: want 0 or a positive duration such as 1h", key))
		}
		return d
	}
	// boolean 解析只接受 0 或 1 的开关。写 true、yes 这类值不再静默当成关闭；
	// 拼错 ZHIXIN_LLM_REQUIRE_VERIFIED_CONTACT 会直接关掉聊天与嵌入的 403 门槛，
	// 所以按错误处理，与 dur 和 num 写错时的行为一致。
	boolean := func(key, def string) bool {
		switch v := get(key, def); v {
		case "0":
			return false
		case "1":
			return true
		default:
			errs = append(errs, fmt.Errorf("%s: want 0 or 1", key))
			return false
		}
	}

	loc, err := time.LoadLocation(get("ZHIXIN_TIMEZONE", "Asia/Shanghai"))
	if err != nil {
		errs = append(errs, fmt.Errorf("ZHIXIN_TIMEZONE: %w", err))
	}

	proxies, err := parseTrustedProxies(get("ZHIXIN_TRUSTED_PROXIES", ""))
	if err != nil {
		errs = append(errs, err)
	}

	// 内测期间注册只接受学校邮箱，默认 bupt.cn；公测开放注册时把这一项写成 *。
	registerEmailDomains, err := ParseRegisterEmailDomains(get("ZHIXIN_REGISTER_EMAIL_DOMAINS", "bupt.cn"))
	if err != nil {
		errs = append(errs, err)
	}

	cfg := Config{
		Addr:                        get("ZHIXIN_ADDR", ":8080"),
		MetricsAddr:                 get("ZHIXIN_METRICS_ADDR", ""),
		PprofAddr:                   get("ZHIXIN_PPROF_ADDR", ""),
		DatabaseURL:                 get("ZHIXIN_DATABASE_URL", ""),
		DBMaxConns:                  int32(num("ZHIXIN_DB_MAX_CONNS", "16")),
		DBMinConns:                  int32(nonnegNum("ZHIXIN_DB_MIN_CONNS", "2")),
		DBMaxConnLifetime:           nonnegDur("ZHIXIN_DB_MAX_CONN_LIFETIME", "30m"),
		DBMaxConnIdleTime:           nonnegDur("ZHIXIN_DB_MAX_CONN_IDLE_TIME", "5m"),
		DBHealthCheckPeriod:         nonnegDur("ZHIXIN_DB_HEALTH_CHECK_PERIOD", "30s"),
		DBStatementTimeout:          nonnegDur("ZHIXIN_DB_STATEMENT_TIMEOUT", "30s"),
		DBLockTimeout:               nonnegDur("ZHIXIN_DB_LOCK_TIMEOUT", "10s"),
		DBIdleInTxSessionTimeout:    nonnegDur("ZHIXIN_DB_IDLE_TX_TIMEOUT", "60s"),
		Location:                    loc,
		AccessTTL:                   dur("ZHIXIN_ACCESS_TTL", "1h"),
		RefreshTTL:                  dur("ZHIXIN_REFRESH_TTL", "720h"),
		MaxJSONBytes:                num("ZHIXIN_MAX_JSON_BYTES", "1048576"),
		BodyIdleTimeout:             dur("ZHIXIN_BODY_IDLE_TIMEOUT", "60s"),
		BodyTotalTimeout:            dur("ZHIXIN_BODY_TOTAL_TIMEOUT", "30m"),
		MaxBackupBytes:              num("ZHIXIN_MAX_BACKUP_BYTES", "1073741824"),
		MaxAttachmentBytes:          num("ZHIXIN_MAX_ATTACHMENT_BYTES", "536870912"),
		TransferUploadBytes:         num("ZHIXIN_DAILY_UPLOAD_BYTES", "3221225472"),
		TransferDownloadBytes:       num("ZHIXIN_DAILY_DOWNLOAD_BYTES", "5368709120"),
		TransferUploadGlobalBytes:   num("ZHIXIN_GLOBAL_DAILY_UPLOAD_BYTES", "68719476736"),
		TransferDownloadGlobalBytes: num("ZHIXIN_GLOBAL_DAILY_DOWNLOAD_BYTES", "25769803776"),
		TransferPerAccount:          int(num("ZHIXIN_TRANSFER_PER_ACCOUNT", "4")),
		TransferPerIP:               int(num("ZHIXIN_TRANSFER_PER_IP", "16")),
		TransferGlobal:              int(num("ZHIXIN_TRANSFER_GLOBAL", "64")),
		MaxAccountAttachmentBytes:   num("ZHIXIN_MAX_ACCOUNT_ATTACHMENT_BYTES", "2147483648"),
		SyncMaxConcurrent:           num("ZHIXIN_SYNC_MAX_CONCURRENT", "4"),
		SyncPullMaxBytes:            num("ZHIXIN_SYNC_PULL_MAX_BYTES", "4194304"),
		AttachmentOrphanGrace:       dur("ZHIXIN_ATTACHMENT_ORPHAN_GRACE", "24h"),
		BackupsKept:                 int(num("ZHIXIN_BACKUPS_KEPT", "5")),
		BackupReconcileInterval:     nonnegDur("ZHIXIN_BACKUP_RECONCILE_INTERVAL", "24h"),
		ReconcileEnabled:            boolean("ZHIXIN_RECONCILE_ENABLED", "1"),
		BlobDir:                     get("ZHIXIN_BLOB_DIR", "data/blobs"),
		ApplySchema:                 boolean("ZHIXIN_APPLY_SCHEMA", "0"),
		S3: objectstore.S3Config{
			Endpoint:       get("ZHIXIN_S3_ENDPOINT", ""),
			Bucket:         get("ZHIXIN_S3_BUCKET", "zhixin"),
			AccessKey:      get("ZHIXIN_S3_ACCESS_KEY", ""),
			SecretKey:      get("ZHIXIN_S3_SECRET_KEY", ""),
			Region:         get("ZHIXIN_S3_REGION", ""),
			UseSSL:         boolean("ZHIXIN_S3_USE_SSL", "1"),
			PublicEndpoint: get("ZHIXIN_S3_PUBLIC_ENDPOINT", ""),
			DirectUpload:   boolean("ZHIXIN_S3_DIRECT_UPLOAD", "0"),
			PublicUseSSL:   boolean("ZHIXIN_S3_PUBLIC_USE_SSL", get("ZHIXIN_S3_USE_SSL", "1")),
			PresignTTL:     dur("ZHIXIN_S3_PRESIGN_TTL", "5m"),
			Referer:        get("ZHIXIN_S3_REFERER", ""),
		},

		AuthRatePerSecond:           fnum("ZHIXIN_AUTH_RATE", "0.2"),
		AuthBurst:                   int(num("ZHIXIN_AUTH_BURST", "10")),
		RefreshRatePerSecond:        fnum("ZHIXIN_REFRESH_RATE", "1"),
		RefreshBurst:                int(num("ZHIXIN_REFRESH_BURST", "30")),
		LoginFailRatePerSecond:      fnum("ZHIXIN_LOGIN_FAIL_RATE", "0.017"),
		LoginFailBurst:              int(num("ZHIXIN_LOGIN_FAIL_BURST", "10")),
		RegisterGlobalRatePerSecond: fnum("ZHIXIN_REGISTER_GLOBAL_RATE", "0.05"),
		RegisterGlobalBurst:         int(num("ZHIXIN_REGISTER_GLOBAL_BURST", "10")),
		RegisterEmailDomains:        registerEmailDomains,
		Argon2MemoryBudgetMiB:       int(num("ZHIXIN_ARGON2_MEMORY_BUDGET_MIB", "256")),
		MaxSessionsPerUser:          int(num("ZHIXIN_MAX_SESSIONS_PER_USER", "20")),
		RateLimitKeys:               int(num("ZHIXIN_RATE_LIMIT_KEYS", "100000")),
		UploadRatePerSecond:         fnum("ZHIXIN_UPLOAD_RATE", "0.5"),
		UploadBurst:                 int(num("ZHIXIN_UPLOAD_BURST", "5")),

		SMTPAddr:          get("ZHIXIN_SMTP_ADDR", ""),
		SMTPFrom:          get("ZHIXIN_SMTP_FROM", ""),
		SMTPUsername:      get("ZHIXIN_SMTP_USERNAME", ""),
		SMTPPassword:      get("ZHIXIN_SMTP_PASSWORD", ""),
		SMTPTLS:           get("ZHIXIN_SMTP_TLS", "starttls"),
		MailLog:           boolean("ZHIXIN_MAIL_LOG", "0"),
		CodeSecret:        get("ZHIXIN_CODE_SECRET", ""),
		CodeTTL:           dur("ZHIXIN_CODE_TTL", "10m"),
		CodeCooldown:      dur("ZHIXIN_CODE_COOLDOWN", "60s"),
		CodeRatePerSecond: fnum("ZHIXIN_CODE_RATE", "0.02"),
		CodeBurst:         int(num("ZHIXIN_CODE_BURST", "1")),
		// 发信总量按服务商免费额的保守值定：日发 200 封折成每秒约 0.002 封，
		// 高峰一小时发 60 封折成每秒约 0.017 封，取 0.05 留三倍余量，桶容量 20。
		// 具体通道的日上限与每小时上限不同，部署时按实际通道调，见运维手册。
		MailGlobalRatePerSecond: fnum("ZHIXIN_MAIL_GLOBAL_RATE", "0.05"),
		MailGlobalBurst:         int(num("ZHIXIN_MAIL_GLOBAL_BURST", "20")),
		SMTPMaxConcurrent:       int(num("ZHIXIN_SMTP_MAX_CONCURRENT", "4")),
		SMTPMaxAttempts:         int(num("ZHIXIN_SMTP_MAX_ATTEMPTS", "3")),
		SMTPMaxRetryAfter:       dur("ZHIXIN_SMTP_MAX_RETRY_AFTER", "30s"),

		FeedbackRatePerSecond:       fnum("ZHIXIN_FEEDBACK_RATE", "0.02"),
		FeedbackBurst:               int(num("ZHIXIN_FEEDBACK_BURST", "3")),
		FeedbackGlobalRatePerSecond: fnum("ZHIXIN_FEEDBACK_GLOBAL_RATE", "2"),
		FeedbackGlobalBurst:         int(num("ZHIXIN_FEEDBACK_GLOBAL_BURST", "30")),
		FeedbackKeepDays:            int(nonnegNum("ZHIXIN_FEEDBACK_KEEP_DAYS", "365")),

		TelemetrySecret:              get("ZHIXIN_TELEMETRY_SECRET", ""),
		TelemetryRatePerSecond:       fnum("ZHIXIN_TELEMETRY_RATE", "0.2"),
		TelemetryBurst:               int(num("ZHIXIN_TELEMETRY_BURST", "20")),
		TelemetryGlobalRatePerSecond: fnum("ZHIXIN_TELEMETRY_GLOBAL_RATE", "5"),
		TelemetryGlobalBurst:         int(num("ZHIXIN_TELEMETRY_GLOBAL_BURST", "100")),

		TrustedProxies: proxies,

		ReleaseFile:      get("ZHIXIN_RELEASE_FILE", ""),
		ReleaseTrustFile: get("ZHIXIN_RELEASE_TRUST_FILE", ""),
		ReleaseStateFile: get("ZHIXIN_RELEASE_STATE_FILE", ""),

		LLM: LLMConfig{
			RestrictProviders:         get("ZHIXIN_DATABASE_URL", "") != "",
			DailyFreePoints:           num("ZHIXIN_LLM_DAILY_FREE_POINTS", "40"),
			MicroYuanPerPoint:         PointUnits,
			ProviderDailyMicroYuan:    num("ZHIXIN_LLM_PROVIDER_DAILY_MICRO_YUAN", "64000000"),
			MaxRequestBytes:           num("ZHIXIN_LLM_MAX_REQUEST_BYTES", "8388608"),
			RequireVerifiedContact:    boolean("ZHIXIN_LLM_REQUIRE_VERIFIED_CONTACT", "1"),
			ConcurrentPerUser:         int(num("ZHIXIN_LLM_CONCURRENT_PER_USER", "4")),
			OpenRatePerSecond:         fnum("ZHIXIN_LLM_OPEN_RATE", "1"),
			OpenBurst:                 int(num("ZHIXIN_LLM_OPEN_BURST", "10")),
			MaxInstanceBytes:          num("ZHIXIN_LLM_MAX_INSTANCE_BYTES", "536870912"),
			MaxResponseBytes:          num("ZHIXIN_LLM_MAX_RESPONSE_BYTES", "33554432"),
			StreamIdleTimeout:         dur("ZHIXIN_LLM_STREAM_IDLE_TIMEOUT", "90s"),
			StreamTotalTimeout:        dur("ZHIXIN_LLM_STREAM_TOTAL_TIMEOUT", "30m"),
			StreamDrainTimeout:        dur("ZHIXIN_LLM_STREAM_DRAIN_TIMEOUT", "15s"),
			StreamWriteTimeout:        dur("ZHIXIN_LLM_STREAM_WRITE_TIMEOUT", "15s"),
			StreamHeartbeatInterval:   nonnegDur("ZHIXIN_LLM_STREAM_HEARTBEAT_INTERVAL", "10s"),
			EmbeddingMaxInputs:        int(num("ZHIXIN_LLM_EMBEDDING_MAX_INPUTS", "256")),
			MaxAttempts:               int(num("ZHIXIN_LLM_MAX_ATTEMPTS", "3")),
			HeaderTimeout:             dur("ZHIXIN_LLM_HEADER_TIMEOUT", "60s"),
			FirstOutputTimeout:        dur("ZHIXIN_LLM_FIRST_OUTPUT_TIMEOUT", "20s"),
			RoundBudgetMax:            dur("ZHIXIN_LLM_ROUND_BUDGET_MAX", "5m"),
			ForegroundReserved:        int(nonnegNum("ZHIXIN_LLM_FOREGROUND_RESERVED", "2")),
			BackgroundInstancePercent: int(nonnegNum("ZHIXIN_LLM_BACKGROUND_INSTANCE_PERCENT", "60")),
			PDFParserProvider:         strings.ToLower(strings.TrimSpace(get("ZHIXIN_PDF_PARSER_PROVIDER", ""))),
			PDFParserURL:              strings.TrimSpace(get("ZHIXIN_PDF_PARSER_URL", "")),
			PDFParserProfile:          strings.TrimSpace(get("ZHIXIN_PDF_PARSER_PROFILE", "v1")),
			PDFParserKey:              strings.TrimSpace(get("ZHIXIN_PDF_PARSER_KEY", "")),
			PaddleOCRToken:            strings.TrimSpace(get("ZHIXIN_PADDLEOCR_ACCESS_TOKEN", "")),
			PDFParserPageMicroYuan:    nonnegNum("ZHIXIN_PDF_PARSER_PAGE_MICRO_YUAN", "2000"),
			PDFParserTimeout:          dur("ZHIXIN_PDF_PARSER_TIMEOUT", "2m"),
		},

		SpeechAPIKey:       strings.TrimSpace(get("ZHIXIN_SPEECH_API_KEY", "")),
		SpeechResourceID:   strings.TrimSpace(get("ZHIXIN_SPEECH_RESOURCE_ID", "volc.seedasr.sauc.duration")),
		AdminToken:         get("ZHIXIN_ADMIN_TOKEN", ""),
		AdminRatePerSecond: fnum("ZHIXIN_ADMIN_RATE", "0.05"),
		AdminBurst:         int(num("ZHIXIN_ADMIN_BURST", "5")),
	}
	glitchURL, glitchToken, glitchErrs := parseGlitchTipConfig(getenv)
	cfg.GlitchTipURL, cfg.GlitchTipToken = glitchURL, glitchToken
	errs = append(errs, glitchErrs...)
	cfg.UploadSessionDir = get("ZHIXIN_UPLOAD_SESSION_DIR", "")
	const uploadBudgetKey = "ZHIXIN_UPLOAD_TEMP_BUDGET_BYTES"
	const defaultUploadConcurrency = 4
	maxUploadBytes := max(cfg.MaxBackupBytes, cfg.MaxAttachmentBytes)
	if get(uploadBudgetKey, "") != "" {
		cfg.UploadTempBudgetBytes = num(uploadBudgetKey, "")
		if cfg.UploadTempBudgetBytes > 0 && cfg.UploadTempBudgetBytes < maxUploadBytes {
			errs = append(errs, fmt.Errorf("%s: must cover the larger of ZHIXIN_MAX_BACKUP_BYTES and ZHIXIN_MAX_ATTACHMENT_BYTES (%d bytes)", uploadBudgetKey, maxUploadBytes))
		}
	} else if maxUploadBytes > math.MaxInt64/defaultUploadConcurrency {
		errs = append(errs, fmt.Errorf("%s: set explicitly because the default upload budget exceeds int64", uploadBudgetKey))
	} else {
		cfg.UploadTempBudgetBytes = maxUploadBytes * defaultUploadConcurrency
	}
	if cfg.SpeechResourceID != "volc.seedasr.sauc.duration" && cfg.SpeechResourceID != "volc.seedasr.sauc.concurrent" {
		errs = append(errs, errors.New("ZHIXIN_SPEECH_RESOURCE_ID: expected a Doubao streaming ASR 2.0 resource"))
	}
	if strings.ContainsAny(cfg.SpeechAPIKey, "\r\n") {
		errs = append(errs, errors.New("ZHIXIN_SPEECH_API_KEY: invalid header value"))
	}
	if cfg.AdminToken != "" && len(cfg.AdminToken) < 32 {
		errs = append(errs, errors.New("ZHIXIN_ADMIN_TOKEN: use at least 32 characters, e.g. `openssl rand -base64 32`"))
	}
	if cfg.LLM.DailyFreePoints > MaxDailyFreePoints {
		errs = append(errs, fmt.Errorf("ZHIXIN_LLM_DAILY_FREE_POINTS 必须是 1 到 %d 之间的整数", MaxDailyFreePoints))
	}
	if cfg.LLM.DailyFreePoints > 0 && cfg.LLM.DailyFreePoints <= MaxDailyFreePoints &&
		cfg.LLM.MicroYuanPerPoint > 0 && cfg.LLM.MicroYuanPerPoint <= 1000000000 {
		cfg.LLM.DailyMicroYuan = cfg.LLM.DailyFreePoints * cfg.LLM.MicroYuanPerPoint
	}
	if cfg.LLM.BackgroundInstancePercent > 100 {
		errs = append(errs, errors.New("ZHIXIN_LLM_BACKGROUND_INSTANCE_PERCENT: want 0 to 100"))
	}
	if cfg.LLM.PDFParserPageMicroYuan > 100_000_000 {
		errs = append(errs, errors.New("ZHIXIN_PDF_PARSER_PAGE_MICRO_YUAN 必须在 0 到 1 亿微元之间"))
	}
	if cfg.LLM.PDFParserTimeout < time.Second || cfg.LLM.PDFParserTimeout > time.Hour {
		errs = append(errs, errors.New("ZHIXIN_PDF_PARSER_TIMEOUT 必须在 1 秒到 1 小时之间"))
	}
	provider := cfg.LLM.PDFParserProvider
	if provider == "" {
		switch {
		case cfg.LLM.PDFParserURL != "":
			provider = "http"
		case cfg.LLM.PaddleOCRToken != "":
			provider = "paddleocr"
		}
	}
	cfg.LLM.PDFParserProvider = provider
	switch provider {
	case "":
	case "http":
		if cfg.LLM.PDFParserURL == "" {
			errs = append(errs, errors.New("ZHIXIN_PDF_PARSER_URL 在 http 模式下不能为空"))
		} else if parsed, parseErr := url.Parse(cfg.LLM.PDFParserURL); parseErr != nil ||
			(parsed.Scheme != "http" && parsed.Scheme != "https") || parsed.Host == "" {
			errs = append(errs, errors.New("ZHIXIN_PDF_PARSER_URL 必须是合法的 http 或 https URL"))
		} else if cfg.LLM.RestrictProviders && parsed.Scheme != "https" {
			errs = append(errs, errors.New("ZHIXIN_PDF_PARSER_URL 在生产数据库模式下必须使用 https"))
		}
	case "paddleocr":
		if cfg.LLM.PaddleOCRToken == "" {
			errs = append(errs, errors.New("ZHIXIN_PADDLEOCR_ACCESS_TOKEN 在 paddleocr 模式下不能为空"))
		}
		if cfg.LLM.PDFParserURL != "" {
			errs = append(errs, errors.New("ZHIXIN_PDF_PARSER_URL 与 paddleocr 模式互斥，请删除地址或改用 http 模式"))
		}
	default:
		errs = append(errs, errors.New("ZHIXIN_PDF_PARSER_PROVIDER 只能是 http 或 paddleocr"))
	}
	if raw := get("ZHIXIN_SECRET_KEY", ""); raw != "" {
		key, err := ParseKey(raw)
		if err != nil {
			errs = append(errs, fmt.Errorf("ZHIXIN_SECRET_KEY: %w", err))
		}
		cfg.SecretKey = key
	} else if cfg.AdminToken != "" && cfg.DatabaseURL != "" {
		// 后台打开、数据库也在用时，key 必须加密入库；没有密钥就等于后台只能
		// 配置不带 key 的来源，这多半是漏配，直接报错比悄悄降级好。
		errs = append(errs, errors.New("ZHIXIN_SECRET_KEY is required when ZHIXIN_ADMIN_TOKEN and ZHIXIN_DATABASE_URL are set"))
	}
	if raw := get("ZHIXIN_SECRET_KEY_PREVIOUS", ""); raw != "" {
		key, err := ParseKey(raw)
		if err != nil {
			errs = append(errs, fmt.Errorf("ZHIXIN_SECRET_KEY_PREVIOUS: %w", err))
		}
		cfg.SecretKeyPrevious = key
	}
	if cfg.S3.DirectUpload && cfg.S3.PublicEndpoint == "" {
		errs = append(errs, errors.New("ZHIXIN_S3_DIRECT_UPLOAD requires ZHIXIN_S3_PUBLIC_ENDPOINT"))
	}
	if cfg.S3.Configured() {
		if !cfg.S3.UseSSL && !isLoopbackHost(endpointHost(cfg.S3.Endpoint)) {
			errs = append(errs, errors.New("ZHIXIN_S3_USE_SSL: 非回环对象存储必须使用 HTTPS"))
		}
		if cfg.S3.AccessKey == "" || cfg.S3.SecretKey == "" {
			errs = append(errs, errors.New("ZHIXIN_S3_ACCESS_KEY and ZHIXIN_S3_SECRET_KEY are required when ZHIXIN_S3_ENDPOINT is set"))
		}
		if strings.Contains(cfg.S3.Endpoint, "://") {
			errs = append(errs, errors.New("ZHIXIN_S3_ENDPOINT: give host and port only; use ZHIXIN_S3_USE_SSL to pick https"))
		}
		if r := cfg.S3.Referer; r != "" {
			if !strings.HasPrefix(r, "https://") && !strings.HasPrefix(r, "http://") {
				errs = append(errs, errors.New("ZHIXIN_S3_REFERER: give an absolute http or https URL"))
			} else if strings.ContainsAny(r, " \t\r\n") {
				errs = append(errs, errors.New("ZHIXIN_S3_REFERER: a Referer cannot contain whitespace"))
			}
		}
		if cfg.S3.PublicEndpoint != "" {
			if !cfg.S3.PublicUseSSL && !isLoopbackHost(endpointHost(cfg.S3.PublicEndpoint)) {
				errs = append(errs, errors.New("ZHIXIN_S3_PUBLIC_USE_SSL: 非回环直连对象存储必须使用 HTTPS"))
			}
			if strings.Contains(cfg.S3.PublicEndpoint, "://") {
				errs = append(errs, errors.New("ZHIXIN_S3_PUBLIC_ENDPOINT: give host and port only; use ZHIXIN_S3_PUBLIC_USE_SSL to pick https"))
			}
			if cfg.S3.Region == "" {
				errs = append(errs, errors.New("ZHIXIN_S3_REGION is required when ZHIXIN_S3_PUBLIC_ENDPOINT is set"))
			}
			if cfg.S3.PresignTTL < 30*time.Second || cfg.S3.PresignTTL > 15*time.Minute {
				errs = append(errs, errors.New("ZHIXIN_S3_PRESIGN_TTL: must be between 30s and 15m"))
			}
		}
	} else if cfg.S3.PublicEndpoint != "" {
		errs = append(errs, errors.New("ZHIXIN_S3_ENDPOINT is required when ZHIXIN_S3_PUBLIC_ENDPOINT is set"))
	}
	if cfg.SMTPAddr != "" {
		if cfg.SMTPFrom == "" {
			errs = append(errs, errors.New("ZHIXIN_SMTP_FROM is required when ZHIXIN_SMTP_ADDR is set"))
		} else if _, err := mail.ParseAddress(cfg.SMTPFrom); err != nil {
			errs = append(errs, fmt.Errorf("ZHIXIN_SMTP_FROM: %w", err))
		}
		switch cfg.SMTPTLS {
		case "starttls", "implicit", "none":
		default:
			errs = append(errs, fmt.Errorf("ZHIXIN_SMTP_TLS: want starttls, implicit or none, got %q", cfg.SMTPTLS))
		}
		if cfg.SMTPUsername != "" && cfg.SMTPPassword == "" {
			errs = append(errs, errors.New("ZHIXIN_SMTP_PASSWORD is required when ZHIXIN_SMTP_USERNAME is set"))
		}
	}
	// 邮件连接如果跨出本机又不加密，验证码会以明文经过网络；
	// 只允许回环地址在 none 模式下联调。
	if cfg.SMTPAddr != "" && cfg.SMTPTLS == "none" {
		if host := endpointHost(cfg.SMTPAddr); !isLoopbackHost(host) {
			errs = append(errs, fmt.Errorf("ZHIXIN_SMTP_TLS: 非回环 SMTP 连接必须使用 starttls 或 implicit，不能是 none（%s）", host))
		}
	}
	// 生产配置自检：配置了数据库说明这是长期运行的实例，验证码邮件写日志、
	// 验证码与匿名统计密钥缺失都会在重启或日志泄露时出问题，启动直接拒绝。
	if cfg.DatabaseURL != "" {
		if cfg.MailLog {
			errs = append(errs, errors.New("ZHIXIN_MAIL_LOG must be 0 when ZHIXIN_DATABASE_URL is set: verification codes must not be written to logs"))
		}
		for _, s := range []struct{ name, value string }{{"ZHIXIN_CODE_SECRET", cfg.CodeSecret}, {"ZHIXIN_TELEMETRY_SECRET", cfg.TelemetrySecret}} {
			if s.value != "" && (len(s.value) < 32 || strings.IndexFunc(s.value, unicode.IsSpace) >= 0) {
				errs = append(errs, fmt.Errorf("%s must contain at least 32 bytes without whitespace", s.name))
			}
		}
		if cfg.CodeSecret != "" && cfg.CodeSecret == cfg.TelemetrySecret {
			errs = append(errs, errors.New("ZHIXIN_CODE_SECRET and ZHIXIN_TELEMETRY_SECRET must be independent"))
		}
		if cfg.CodeSecret == "" {
			errs = append(errs, errors.New("ZHIXIN_CODE_SECRET is required when ZHIXIN_DATABASE_URL is set: codes would stop working after a restart"))
		}
		if cfg.TelemetrySecret == "" {
			errs = append(errs, errors.New("ZHIXIN_TELEMETRY_SECRET is required when ZHIXIN_DATABASE_URL is set: install hashes would change on restart"))
		}
	}
	appID := get("ZHIXIN_ALIPAY_APP_ID", "")
	privateKey := get("ZHIXIN_ALIPAY_PRIVATE_KEY", "")
	publicKey := get("ZHIXIN_ALIPAY_PUBLIC_KEY", "")
	if appID != "" || privateKey != "" || publicKey != "" {
		gateway, err := payment.NewGateway(appID, privateKey, publicKey)
		if err != nil {
			errs = append(errs, err)
		}
		cfg.Alipay = gateway
	}

	// 即刻收直连沿用同一个支付宝应用的应用凭证：网关、RSA2 签名与公共参数相同，
	// 商品 ID 从「即刻收」小程序商品详情复制，应用不能自己生成（ADR-0067）。
	// 没有商品 ID 表示不卖积分包。
	productID := strings.TrimSpace(get("ZHIXIN_NOWPAY_PRODUCT_ID", ""))
	if productID != "" {
		nowPay, err := parseNowPay(get, productID)
		if err != nil {
			errs = append(errs, err)
		} else if cfg.Alipay == nil {
			errs = append(errs, errors.New("ZHIXIN_NOWPAY_PRODUCT_ID 需要同一套 ZHIXIN_ALIPAY_* 应用凭证"))
		} else if cfg.DatabaseURL == "" {
			errs = append(errs, errors.New("即刻收收款需要 ZHIXIN_DATABASE_URL 保存购买入口与核销流水"))
		} else {
			cfg.NowPay = nowPay
		}
	}

	// 带 key 的上游地址由管理后台保存，地址在保存时校验（见 llmproxy.Admin）。
	if cfg.AccessTTL >= cfg.RefreshTTL {
		errs = append(errs, errors.New("ZHIXIN_ACCESS_TTL must be shorter than ZHIXIN_REFRESH_TTL"))
	}
	// 发布清单的信任加固：配置了清单就必须同时配置可信密钥文件与状态文件。
	// 缺少外层签名、已过有效期或疑似回放的清单记警告并停止下发，登录与同步
	// 仍可使用；签名不可信、格式错误或状态文件损坏则拒绝启动。
	if cfg.ReleaseFile != "" {
		if cfg.ReleaseTrustFile == "" {
			errs = append(errs, errors.New("ZHIXIN_RELEASE_TRUST_FILE is required when ZHIXIN_RELEASE_FILE is set"))
		}
		if cfg.ReleaseStateFile == "" {
			errs = append(errs, errors.New("ZHIXIN_RELEASE_STATE_FILE is required when ZHIXIN_RELEASE_FILE is set"))
		}
	}
	if resolved == nil && cfg.ReleaseFile != "" && cfg.ReleaseTrustFile != "" && cfg.ReleaseStateFile != "" {
		doc, err := release.Load(cfg.ReleaseFile, cfg.ReleaseTrustFile, cfg.ReleaseStateFile)
		switch {
		case errors.Is(err, release.ErrUnsignedManifest):
			slog.Warn("发布清单缺少 manifest 外层签名，暂停提供更新，直至部署带外层签名的清单")
		case errors.Is(err, release.ErrExpiredManifest):
			slog.Warn("发布清单已过有效期，暂停提供更新，请签发新清单", "error", err)
		case errors.Is(err, release.ErrManifestReplay):
			slog.Warn("发布清单的序号或构建号相对已接受状态回退，暂停提供更新", "error", err)
		case err != nil:
			errs = append(errs, err)
		default:
			cfg.Releases = doc.Releases
			cfg.ReleaseManifest = doc.Manifest
		}
	}
	if cfg.MetricsAddr != "" {
		if err := validateListenAddr("ZHIXIN_METRICS_ADDR", cfg.MetricsAddr, false); err != nil {
			errs = append(errs, err)
		}
	}
	if cfg.PprofAddr != "" {
		if err := validateListenAddr("ZHIXIN_PPROF_ADDR", cfg.PprofAddr, true); err != nil {
			errs = append(errs, err)
		}
	}
	if cfg.LLM.StreamDrainTimeout > 15*time.Second {
		errs = append(errs, errors.New("ZHIXIN_LLM_STREAM_DRAIN_TIMEOUT: maximum 15s to allow final writes before shutdown"))
	}
	if cfg.DBMaxConns > 0 && cfg.DBMinConns > cfg.DBMaxConns {
		errs = append(errs, errors.New("ZHIXIN_DB_MIN_CONNS must not exceed ZHIXIN_DB_MAX_CONNS"))
	}
	return cfg, errors.Join(errs...)
}

// parseGlitchTipConfig 读取可选的两项 GlitchTip 配置。空值表示该页签关闭；
// 校验错误只报变量名与原因，不带令牌。
func parseGlitchTipConfig(getenv func(string) string) (string, string, []error) {
	rawURL := strings.TrimSpace(getenv("ZHIXIN_GLITCHTIP_URL"))
	token := strings.TrimSpace(getenv("ZHIXIN_GLITCHTIP_TOKEN"))
	if rawURL == "" && token == "" {
		return "", "", nil
	}
	if rawURL == "" || token == "" {
		return "", "", []error{errors.New("ZHIXIN_GLITCHTIP_URL and ZHIXIN_GLITCHTIP_TOKEN must be set together")}
	}
	var errs []error
	if strings.ContainsAny(token, " \t\r\n") {
		errs = append(errs, errors.New("ZHIXIN_GLITCHTIP_TOKEN must not contain whitespace"))
	}
	u, err := url.Parse(rawURL)
	if err != nil || !glitchtip.ValidBaseURL(u) {
		errs = append(errs, errors.New("ZHIXIN_GLITCHTIP_URL must be an HTTPS or loopback HTTP base URL without query or fragment"))
		return "", "", errs
	}
	u.Path = strings.TrimRight(u.Path, "/")
	u.RawPath = ""
	return u.String(), token, errs
}

// emailDomainPattern 是允许配置的邮箱域名形状：至少两段，每段 1 至 63 个
// 字母、数字或连字符，且不以连字符开头或结尾。注册按 @ 之后的部分精确匹配，
// 子域不会因为父域在清单里而放行。
var emailDomainPattern = regexp.MustCompile(`^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$`)

// ParseRegisterEmailDomains 解析注册允许的邮箱域名清单。值可以带前导 @，
// 大小写不敏感；* 表示不限制。清单一律小写，便于与服务层规范化之后的邮箱
// 比较。
func ParseRegisterEmailDomains(raw string) ([]string, error) {
	raw = strings.ToLower(strings.TrimSpace(raw))
	if raw == "*" {
		return nil, nil
	}
	var out []string
	for _, part := range strings.Split(raw, ",") {
		domain := strings.TrimPrefix(strings.TrimSpace(part), "@")
		if len(domain) > 253 || !emailDomainPattern.MatchString(domain) {
			return nil, fmt.Errorf("ZHIXIN_REGISTER_EMAIL_DOMAINS: %q 不是邮箱域名，例如 bupt.cn；不限制时写 *", part)
		}
		out = append(out, domain)
	}
	return out, nil
}

// ValidateEmailDomainList 校验并规范化动态配置提交的注册邮箱域名数组；
// 空数组或仅包含 `*` 时返回空切片表示不限制后缀。
func ValidateEmailDomainList(domains []string) ([]string, error) {
	if len(domains) == 0 {
		return []string{}, nil
	}
	if len(domains) > 200 {
		return nil, errors.New("注册邮箱域名清单最多 200 条")
	}
	if len(domains) == 1 && strings.TrimSpace(domains[0]) == "*" {
		return []string{}, nil
	}
	out := make([]string, 0, len(domains))
	seen := make(map[string]bool, len(domains))
	for _, part := range domains {
		domain := strings.ToLower(strings.TrimPrefix(strings.TrimSpace(part), "@"))
		if len(domain) > 253 || !emailDomainPattern.MatchString(domain) {
			return nil, fmt.Errorf("%q 不是合法的邮箱域名，例如 bupt.cn；不限制时传空数组或 *", part)
		}
		if !seen[domain] {
			seen[domain] = true
			out = append(out, domain)
		}
	}
	return out, nil
}

// parseTrustedProxies 解析反向代理地址与网段。只接受单地址或带前缀长度的
// 网段；不允许信任全部地址，否则客户端自己写 X-Forwarded-For 就能换一个
// 限流桶，配置等于没配。
func parseTrustedProxies(raw string) ([]netip.Prefix, error) {
	var out []netip.Prefix
	for _, part := range strings.Split(raw, ",") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		var prefix netip.Prefix
		if strings.Contains(part, "/") {
			p, err := netip.ParsePrefix(part)
			if err != nil {
				return nil, fmt.Errorf("ZHIXIN_TRUSTED_PROXIES: %q 不是地址或网段: %w", part, err)
			}
			prefix = p.Masked()
		} else {
			addr, err := netip.ParseAddr(part)
			if err != nil {
				return nil, fmt.Errorf("ZHIXIN_TRUSTED_PROXIES: %q 不是地址或网段: %w", part, err)
			}
			addr = addr.Unmap()
			prefix = netip.PrefixFrom(addr, addr.BitLen())
		}
		if prefix.Bits() == 0 {
			return nil, fmt.Errorf("ZHIXIN_TRUSTED_PROXIES: %q 信任全部地址，拒绝", part)
		}
		out = append(out, prefix)
	}
	return out, nil
}

// endpointHost 从 host:port 取主机名；解析不了时原样返回，交给回环判断处理。
func endpointHost(addr string) string {
	if host, _, err := net.SplitHostPort(addr); err == nil {
		return host
	}
	return addr
}

// validateListenAddr validates an optional host:port listen address. When
// requireLoopback is true, only loopback hosts (127.0.0.1, ::1, localhost) are
// accepted and empty hosts are rejected.
func validateListenAddr(key, addr string, requireLoopback bool) error {
	host, portStr, err := net.SplitHostPort(addr)
	if err != nil {
		return fmt.Errorf("%s: want host:port such as 127.0.0.1:9090", key)
	}
	port, err := strconv.Atoi(portStr)
	if err != nil || port < 0 || port > 65535 {
		return fmt.Errorf("%s: port must be between 0 and 65535", key)
	}
	if requireLoopback && !isLoopbackHost(host) {
		return fmt.Errorf("%s: must bind to a loopback address such as 127.0.0.1:6060", key)
	}
	return nil
}

// isLoopbackHost 判断主机名是否指向本机。localhost 与回环地址都算本机；
// 空主机名不算，宁可拒绝也不把带凭据的连接当成联调。
func isLoopbackHost(host string) bool {
	host = strings.TrimSpace(strings.Trim(host, "[]"))
	if host == "" {
		return false
	}
	if strings.EqualFold(host, "localhost") {
		return true
	}
	addr, err := netip.ParseAddr(host)
	if err != nil {
		return false
	}
	return addr.Unmap().IsLoopback()
}
