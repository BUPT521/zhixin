// Package auth implements accounts, password sign-in and opaque bearer tokens.
//
// Access tokens live one hour, refresh tokens thirty days and rotate on every
// refresh; the store keeps only SHA-256 hashes so a database leak does not
// leak usable tokens (ADR-0009).
//
// 账号与登录方式是分开的两张表：密码在 app_user，邮箱这类联系方式在
// user_identity，验证码按登录方式保存（ADR-0038）。
package auth

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"errors"
	"fmt"
	"log/slog"
	"math/big"
	"net/mail"
	"regexp"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/periodic"
)

var (
	ErrInvalidInput       = errors.New("auth: invalid input")
	ErrInvalidCredentials = errors.New("auth: invalid identifier or password")
	ErrInvalidToken       = errors.New("auth: invalid or expired token")
	// ErrInvalidCode 同时覆盖验证码不存在、已过期、已被换掉与输错次数过多，
	// 客户端不需要区分，也不让请求方据此判断账号是否存在。
	ErrInvalidCode = errors.New("auth: invalid or expired code")
	// ErrCodeTooSoon 表示这种登录方式刚发过验证码，要等冷却结束再发。
	ErrCodeTooSoon = errors.New("auth: a code was sent recently")
	// ErrMailUnavailable 表示服务端没有配置发信，验证码无法送达。
	ErrMailUnavailable = errors.New("auth: mail is not configured")
	// ErrEmailDomainNotAllowed 表示注册用的邮箱后缀不在内测范围内。登录与找回
	// 密码不受这条限制，已经有账号的其他邮箱仍然可以继续使用。
	ErrEmailDomainNotAllowed = errors.New("auth: email domain is not allowed")
	// ErrPasswordUpgradeRequired 表示账号的密码摘要仍是旧 Argon2id 参数，并且已经
	// 过了配置的升级截止时间；密码本身校验通过，但这次登录不再发放会话，客户端
	// 需要通过找回密码设置新密码。
	ErrPasswordUpgradeRequired = errors.New("auth: legacy password hash requires an upgrade before sign-in")
)

// Tokens is what the client stores after sign-in.
type Tokens struct {
	AccessToken      string    `json:"access_token"`
	RefreshToken     string    `json:"refresh_token"`
	TokenType        string    `json:"token_type"`
	AccessExpiresAt  time.Time `json:"access_expires_at"`
	RefreshExpiresAt time.Time `json:"refresh_expires_at"`
	UserID           string    `json:"user_id"`
}

// Principal is the authenticated caller of a request.
type Principal struct {
	UserID    string
	SessionID string
	// KeyID 非空表示这次请求用的是模型代理密钥（ADR-0063），不是访问令牌。
	// 只有开放门 /v1/open 下的模型接口接受密钥，其余受保护路由由中间件按作用域
	// 拒绝；应用门 /v1/llm 只接受访问令牌（ADR-0156 决定 3）。
	KeyID string
	// ContactVerified 表示这个账号至少有一种登录方式已经确认；托管额度与云端
	// 写入按它判断，不再只看邮箱（ADR-0038）。
	ContactVerified bool
}

// AccountDeleter removes data owned by the other services before the account
// row disappears. The server wires one function so deleting an account is a
// single idempotent operation rather than one registration per package.
type AccountDeleter func(ctx context.Context, userID string) error

// ActivityRecorder 记录账号在某一天活跃过；实现自己按天去重，见
// retention.Service。登录用户的留存按服务端收到的请求日期统计（ADR-0019），
// 所以每次鉴权成功都要经过它。
type ActivityRecorder interface {
	RecordUserActive(ctx context.Context, userID string) error
}

type Service struct {
	store             Store
	now               func() time.Time
	accessTTL         time.Duration
	refreshTTL        time.Duration
	deleteAccountData AccountDeleter
	activity          ActivityRecorder

	// passwords 限制同时进行的 argon2 计算数；为 nil 时不限制，只有装配处
	// 按内存预算设置之后才生效。
	passwords *PasswordBudget

	// maxSessions 是每个账号保留的会话数上限，新登录超过时删最旧的。生产由装配
	// 处用配置值调用 SetMaxSessions 覆盖；未装配时的兜底只服务测试。
	maxSessions int

	// unverifiedKeep 是没有任何已验证登录方式的账号的保留期：注册之后超过这段
	// 时间仍未确认的账号由每日清理删除。生产由装配处用配置值调用
	// SetUnverifiedKeep 覆盖；未装配时的兜底只服务测试。
	unverifiedKeep time.Duration

	// legacyPasswordDeadline 是旧 Argon2id 摘要的最后升级期限；零值表示不设
	// 截止，旧摘要的密码登录成功后照常升级并发放会话。
	legacyPasswordDeadline time.Time

	// registerEmailDomains 是注册允许的邮箱域名，按 @ 之后的部分精确匹配；
	// 为空表示不限制。支持运行时通过管理端动态调整，由 domainsMu 保护。
	domainsMu            sync.RWMutex
	registerEmailDomains []string

	// securityLog 记录刷新令牌重放这类安全事件；为 nil 时不记，事件内容只有
	// 账号、会话与请求标识，不含令牌。
	securityLog *slog.Logger

	// keyTouchMu 与 keyTouch 记录每把模型代理密钥最近一次尝试写 last_used_at 的
	// 时刻，十分钟内重复使用同一把密钥时跳过数据库；存储层的条件更新仍是最终
	// 频率约束，多实例部署时各实例各记一份。
	keyTouchMu sync.Mutex
	keyTouch   map[string]time.Time

	// 验证码按登录方式分发：senders 为 nil 时请求返回 ErrMailUnavailable；
	// codeSecret 用来给六位验证码做 HMAC，避免库里的哈希被穷举。
	senders      CodeSender
	codeSecret   []byte
	codeTTL      time.Duration
	codeCooldown time.Duration
	sendLimits   *httpx.Limiter
	// globalSendLimits 是实例级的发信上限，防止换地址与换收件地址刷 SMTP 配额。
	globalSendLimits *httpx.Limiter
}

type sendRateError struct{ retryAfter int64 }

func (sendRateError) Error() string { return "auth: recipient code budget exhausted" }

// instanceSendRateError 表示实例的发信总量用完了，与某一个收件地址无关。
type instanceSendRateError struct{ retryAfter int64 }

func (instanceSendRateError) Error() string { return "auth: instance mail budget exhausted" }

// mailPause 取发信器当前的暂停时长，写成 Retry-After 的整秒数。
func (s *Service) mailPause() int64 {
	p, ok := s.senders.(*Senders)
	if !ok {
		return 0
	}
	delay := p.PausedFor()
	if delay <= 0 {
		return 0
	}
	seconds := int64((delay + time.Second - 1) / time.Second)
	if seconds < 1 {
		seconds = 1
	}
	return seconds
}

const maxCodeAttempts = 5

// maxSessionsFallback 与 unverifiedKeepFallback 只服务没有调用 setter 的测试：
// 生产的默认值只在配置层写一份（ZHIXIN_MAX_SESSIONS_PER_USER 与
// ZHIXIN_UNVERIFIED_KEEP_DAYS），装配处一定会用配置值覆盖这两个兜底值。
const (
	maxSessionsFallback    = 20
	unverifiedKeepFallback = 7 * 24 * time.Hour
)

// 手机号的形状：可选的加号加 6 至 20 位数字。识别出来之后注册与登录仍然拒绝，
// 因为手机号的登录入口还没有接（ADR-0038）。
var phoneIdentifier = regexp.MustCompile(`^\+?[0-9]{6,20}$`)

func NewService(store Store, accessTTL, refreshTTL time.Duration) *Service {
	return &Service{
		store: store, now: time.Now, accessTTL: accessTTL, refreshTTL: refreshTTL,
		maxSessions: maxSessionsFallback, unverifiedKeep: unverifiedKeepFallback,
		keyTouch: map[string]time.Time{},
	}
}

// ConfigureCodes 装上验证码的发送分发与参数；不调用时确认登录方式与找回密码
// 一律返回 ErrMailUnavailable，登录与其他接口不受影响。secret 必须是稳定的随机
// 字节，服务重启后仍然有效；为空时由调用方生成。
func (s *Service) ConfigureCodes(senders CodeSender, secret []byte, ttl, cooldown time.Duration) {
	s.senders = senders
	s.codeSecret = append([]byte(nil), secret...)
	s.codeTTL = ttl
	s.codeCooldown = cooldown
}

// SetSendLimiter 装上按登录方式的收信预算，键是 kind:identifier，各种用途共用同一个桶。
func (s *Service) SetSendLimiter(limiter *httpx.Limiter) { s.sendLimits = limiter }

// SetGlobalSendLimiter 装上整个实例的发信上限，只有一个键：换大量没有注册过的
// 邮箱地址就能绕开按地址与按收件地址的桶，这个桶给 SMTP 服务商的配额兜底。
// 按预算扣在生成与写入验证码之前，超限时不留下记录。传 nil 表示关闭。
func (s *Service) SetGlobalSendLimiter(limiter *httpx.Limiter) {
	if limiter == nil {
		limiter = httpx.Disabled()
	}
	s.globalSendLimits = limiter
}

// SetAccountDataDeleter registers the one cleanup that runs before the account
// row is removed.
func (s *Service) SetAccountDataDeleter(d AccountDeleter) { s.deleteAccountData = d }

// SetActivityRecorder registers the daily active-day recorder. 不设置时登录用户
// 的活跃不统计，其他功能不受影响。
func (s *Service) SetActivityRecorder(r ActivityRecorder) { s.activity = r }

// SetPasswordBudget 按内存预算（MiB）限制同时进行的 argon2 计算数，注册、登录、
// 重设密码与删号共用这一个上限。不调用时不限制。
func (s *Service) SetPasswordBudget(mib int) {
	if mib <= 0 {
		s.passwords = nil
		return
	}
	s.passwords = NewPasswordBudget(mib)
}

// SetSecurityLog 装上安全事件的日志出口。刷新令牌被重放时写 "refresh token
// reuse"，字段只有 user_id、session_id 与 request_id。
func (s *Service) SetSecurityLog(log *slog.Logger) { s.securityLog = log }

// SetMaxSessions 设定每个账号保留的会话数上限；小于等于零的值忽略，避免把
// 账号锁在“一登录就踢掉自己”的状态里。
func (s *Service) SetMaxSessions(n int) {
	if n > 0 {
		s.maxSessions = n
	}
}

// SetUnverifiedKeep 设定未验证账号的保留天数；小于等于零的值忽略，沿用测试
// 兜底值。生产的默认值由配置层给出，配置层已经拒绝非正值，所以这里的零值分支
// 只服务没有调用它的测试。每日清理按注册时间早于 now-days、且没有任何一种已验证
// 登录方式的账号删除，忽略零值也避免把保留期配成 0 之后“注册即删”。
func (s *Service) SetUnverifiedKeep(days int) {
	if days > 0 {
		s.unverifiedKeep = time.Duration(days) * 24 * time.Hour
	}
}

// SetLegacyPasswordDeadline 设定旧 Argon2id 摘要的最后升级期限，零值表示不设
// 截止。装配处用配置值调用；到点之后，仍用旧参数摘要的账号在密码校验通过后由
// Login 返回 ErrPasswordUpgradeRequired，处理器回 403。
func (s *Service) SetLegacyPasswordDeadline(deadline time.Time) {
	s.legacyPasswordDeadline = deadline
}

// SetRegisterEmailDomains 限定注册允许的邮箱域名，按 @ 之后的部分精确匹配；
// 传入空清单表示不限制。登录、找回密码与已有账号的验证不受影响，所以内测
// 收紧注册之后，之前注册的其他邮箱仍然能用（ADR-0085）。
func (s *Service) SetRegisterEmailDomains(domains []string) {
	s.domainsMu.Lock()
	defer s.domainsMu.Unlock()
	s.registerEmailDomains = append([]string(nil), domains...)
}

// RegisterEmailDomains 返回当前允许注册的邮箱域名副本，供接口在拒绝时把清单
// 写进 problem 的 extra；不限制时返回空清单。
func (s *Service) RegisterEmailDomains() []string {
	s.domainsMu.RLock()
	defer s.domainsMu.RUnlock()
	return append([]string(nil), s.registerEmailDomains...)
}

// emailDomainAllowed 判断规范化之后的邮箱是否落在注册允许的域名里。比较的是
// @ 之后的完整域名，x@bupt.cn.example.com 不会因为以 bupt.cn 开头而通过。
func (s *Service) emailDomainAllowed(identifier string) bool {
	s.domainsMu.RLock()
	defer s.domainsMu.RUnlock()
	if len(s.registerEmailDomains) == 0 {
		return true
	}
	at := strings.LastIndexByte(identifier, '@')
	if at < 0 {
		return false
	}
	domain := identifier[at+1:]
	for _, allowed := range s.registerEmailDomains {
		if domain == allowed {
			return true
		}
	}
	return false
}

// PruneLoop 启动时清理一次过期会话、过期验证码、超过保留期的未验证账号与超过
// 保留期的已撤销密钥，之后每天清理一次，直到 ctx 结束。节奏与 retention.PruneLoop
// 一致：这些行不影响正确性，清理只控制表的大小；未验证账号超过保留期后删除，
// 释放联系方式与账号行；已撤销的密钥行超过保留期后删除，表不会随反复签发与撤销
// 无限变长。
func (s *Service) PruneLoop(ctx context.Context, store Store, log *slog.Logger) {
	prune := func() {
		now := s.now()
		if err := store.PruneExpired(ctx, now, now.Add(-max(s.refreshTTL, refreshGrace))); err != nil {
			log.Error("prune expired auth rows", slog.String("error", err.Error()))
		}
		// 没有任何一种已验证登录方式的账号按保留期删除：注册是公开入口，账号行
		// 与 argon2 哈希在确认之前就已经写入，超过保留期仍未确认的行没有云端
		// 数据，删掉可以释放联系方式与账号表空间（ADR-0037）。删除行数大于零时
		// 记一条，便于核对清理量；失败留到下一次每日清理重试。装了安全日志出口时
		// 写那里，否则写每日清理的日志，事件里只有删除的行数，不含账号与联系方式。
		removed, err := store.PruneUnverified(ctx, now.Add(-s.unverifiedKeep))
		switch {
		case err != nil:
			log.Error("prune unverified auth users", slog.String("error", err.Error()))
		case removed > 0:
			if s.securityLog != nil {
				s.securityLog.Info("pruned unverified auth users", slog.Int64("users", removed))
			} else {
				log.Info("pruned unverified auth users", slog.Int64("users", removed))
			}
		}
		// 已撤销的密钥行只用于列表回看；每账号 20 把的上限只算有效密钥，管不住
		// 反复签发与撤销累积的行，超过保留期就删掉（ADR-0063）。
		if removed, err := store.PruneRevokedKeys(ctx, now.Add(-revokedKeyKeep)); err != nil {
			log.Error("prune revoked api keys", slog.String("error", err.Error()))
		} else if removed > 0 {
			log.Info("pruned revoked api keys", slog.Int64("keys", removed))
		}
	}
	periodic.Run(ctx, time.Hour*24, prune)
}

// hashPassword 在预算内生成哈希。等待名额期间 ctx 结束时直接返回错误，不再
// 开启一次已经没人等的计算。
func (s *Service) hashPassword(ctx context.Context, password string) (string, error) {
	if err := s.passwords.Acquire(ctx); err != nil {
		return "", err
	}
	defer s.passwords.Release()
	return HashPassword(password)
}

// verifyPassword 在预算内核对密码。
func (s *Service) verifyPassword(ctx context.Context, encoded, password string) (bool, error) {
	if err := s.passwords.Acquire(ctx); err != nil {
		return false, err
	}
	defer s.passwords.Release()
	return VerifyPassword(encoded, password)
}

// RecordActivity 在鉴权成功之后记一次账号活跃。错误由调用方记日志，不影响
// 本次请求：统计失败不该让用户的操作失败。
func (s *Service) RecordActivity(ctx context.Context, userID string) error {
	if s.activity == nil {
		return nil
	}
	return s.activity.RecordUserActive(ctx, userID)
}

func newID() string {
	var b [16]byte
	_, _ = rand.Read(b[:])
	return hex.EncodeToString(b[:])
}

func normalizeEmail(email string) (string, error) {
	email = strings.ToLower(strings.TrimSpace(email))
	addr, err := mail.ParseAddress(email)
	if err != nil || addr.Address != email || len(email) > 254 {
		return "", ErrInvalidInput
	}
	return email, nil
}

// parseIdentifier 按值的形状识别登录方式并做规范化：含 @ 的按邮箱，符合
// 手机号形状的按手机号，其余是无效输入。微信的 identifier 来自开放平台回调，
// 不会出现在用户提交的登录请求里，所以这里识别不出 wechat。
func parseIdentifier(raw string) (kind, identifier string, err error) {
	value := strings.ToLower(strings.TrimSpace(raw))
	switch {
	case value == "":
		return "", "", ErrInvalidInput
	case strings.Contains(value, "@"):
		email, err := normalizeEmail(value)
		if err != nil {
			return "", "", err
		}
		return KindEmail, email, nil
	case phoneIdentifier.MatchString(value):
		return KindPhone, value, nil
	default:
		return "", "", ErrInvalidInput
	}
}

// signInIdentifier 是注册与登录接受的登录方式。现在只有邮箱有入口：手机号与
// 微信各自要先接一个登录入口，识别出来之后在这里拒绝；入口就位时只改这一处。
func signInIdentifier(raw string) (kind, identifier string, err error) {
	kind, identifier, err = parseIdentifier(raw)
	if err != nil {
		return "", "", err
	}
	if kind != KindEmail {
		return "", "", ErrInvalidInput
	}
	return kind, identifier, nil
}

const maxPasswordRunes = 128

// maxPasswordBytes 防止超长多字节串在计算符文数与送入 Argon2id 前消耗过量 CPU。
const maxPasswordBytes = maxPasswordRunes * utf8.UTFMax

func passwordTooLong(p string) bool {
	return len(p) > maxPasswordBytes || utf8.RuneCountInString(p) > maxPasswordRunes
}

func checkPassword(p string) error {
	if n := utf8.RuneCountInString(p); n < 8 || n > maxPasswordRunes {
		return ErrInvalidInput
	}
	return nil
}

// cleanDevice 清洗会话里记下的设备名，规则与备份入口共用：去首尾空白，超过
// 64 个字符按字符截断，非法 UTF-8 按空串处理。
func cleanDevice(name string) string {
	return httpx.CleanDeviceName(name)
}

// RequestRegisterVerification 给还没有注册的邮箱发一枚注册验证码。注册的第一步：
// 账号还不存在，所以验证码的 user_id 为空（ADR-0038 已经为“给还没有注册的联系
// 方式发码”留好位置）。格式不对、后缀不在允许的域名之内或邮箱已经注册过时直接
// 返回，不发信也不写验证码。
func (s *Service) RequestRegisterVerification(ctx context.Context, rawIdentifier string) error {
	kind, identifier, err := signInIdentifier(rawIdentifier)
	if err != nil {
		return ErrInvalidInput
	}
	if !s.emailDomainAllowed(identifier) {
		return ErrEmailDomainNotAllowed
	}
	if _, err := s.store.UserByIdentifier(ctx, kind, identifier); err == nil {
		return ErrIdentifierTaken
	} else if !errors.Is(err, ErrNotFound) {
		return err
	}
	return s.issueCode(ctx, "", PurposeVerifyContact, kind, identifier)
}

// Register creates an account with one login identity and signs the device in.
// 注册要带一枚发到该邮箱的验证码：验证码先校验、再作废，通不过时不写账号也不返回
// 令牌；验证通过之后账号的邮箱登录方式直接标为已确认，账号从创建起就满足托管额度
// 与云端写入对“至少一种登录方式已验证”的要求。
func (s *Service) Register(ctx context.Context, rawIdentifier, password, code, device string) (Tokens, error) {
	kind, identifier, err := signInIdentifier(rawIdentifier)
	if err != nil {
		return Tokens{}, err
	}
	if err := checkPassword(password); err != nil {
		return Tokens{}, err
	}
	// 后缀检查放在密码哈希之前：被挡下的注册不占 Argon2 预算，也不写账号行。
	if !s.emailDomainAllowed(identifier) {
		return Tokens{}, ErrEmailDomainNotAllowed
	}
	// 邮箱已经登记过时直接拒绝，既省一次验证码校验，也让重复注册的答复与发码那一步
	// 一致；发码那一步已经会拒掉已注册的邮箱，这里兜住两步之间的并发。
	if _, err := s.store.UserByIdentifier(ctx, kind, identifier); err == nil {
		return Tokens{}, ErrIdentifierTaken
	} else if !errors.Is(err, ErrNotFound) {
		return Tokens{}, err
	}
	// 验证码在密码哈希之前校验：输错的注册不占 Argon2 预算，也没有账号会被写。
	codeHash, err := s.checkCode(ctx, PurposeVerifyContact, kind, identifier, code)
	if err != nil {
		return Tokens{}, err
	}
	hash, err := s.hashPassword(ctx, password)
	if err != nil {
		return Tokens{}, err
	}
	// 哈希成功之后才消费验证码：等待哈希名额超时或哈希失败时不消耗这一枚，用户
	// 不必等冷却重发。消费是条件删除，校验与建号之间被重新发码覆盖或已被并发注册
	// 用掉时删到 0 行，这次注册不写账号。
	consumed, err := s.store.ConsumeCode(ctx, PurposeVerifyContact, kind, identifier, codeHash, s.now())
	if err != nil {
		return Tokens{}, err
	}
	if !consumed {
		return Tokens{}, ErrInvalidCode
	}
	now := s.now()
	u := User{ID: newID(), PasswordHash: hash, CreatedAt: now}
	ident := Identity{
		ID: newID(), UserID: u.ID, Kind: kind, Identifier: identifier,
		VerifiedAt: now, CreatedAt: now,
	}
	if err := s.store.CreateAccount(ctx, u, ident); err != nil {
		return Tokens{}, err
	}
	return s.issue(ctx, u.ID, device, hash)
}

// Login checks the password of the account that owns the identifier and opens a
// new session for the device.
func (s *Service) Login(ctx context.Context, rawIdentifier, password, device string) (Tokens, error) {
	if passwordTooLong(password) {
		return Tokens{}, ErrInvalidCredentials
	}
	kind, identifier, err := signInIdentifier(rawIdentifier)
	if err != nil {
		// Spend the same work as a real check so timing does not reveal which
		// identifiers are registered.
		if _, err := s.verifyPassword(ctx, dummyHash, password); errors.Is(err, errPasswordBusy) {
			return Tokens{}, err
		}
		return Tokens{}, ErrInvalidCredentials
	}
	u, err := s.store.UserByIdentifier(ctx, kind, identifier)
	if errors.Is(err, ErrNotFound) {
		if _, err := s.verifyPassword(ctx, dummyHash, password); errors.Is(err, errPasswordBusy) {
			return Tokens{}, err
		}
		return Tokens{}, ErrInvalidCredentials
	}
	if err != nil {
		return Tokens{}, err
	}
	ok, err := s.verifyPassword(ctx, u.PasswordHash, password)
	if errors.Is(err, errPasswordBusy) {
		return Tokens{}, err
	}
	if err != nil {
		// 库里的哈希格式或参数不合法时按凭据错误处理：这是库里那一行的问题，
		// 不能因此让这个账号每次登录都回 500，也不能借状态码区分账号是否存在。
		return Tokens{}, ErrInvalidCredentials
	}
	if !ok {
		return Tokens{}, ErrInvalidCredentials
	}
	legacy := IsLegacyPasswordHash(u.PasswordHash)
	// 密码已经核对通过，但摘要仍是旧参数且已过截止时间：不再升级摘要，也不发放
	// 会话，返回专门的错误让客户端通过找回密码设置新密码。
	if legacy && !s.legacyPasswordDeadline.IsZero() && !s.now().Before(s.legacyPasswordDeadline) {
		return Tokens{}, ErrPasswordUpgradeRequired
	}
	var upgrade string
	if legacy {
		upgrade, err = s.hashPassword(ctx, password)
		if err != nil {
			return Tokens{}, err
		}
	}
	tokens, err := s.issueWithUpgrade(ctx, u.ID, device, u.PasswordHash, upgrade)
	if errors.Is(err, ErrNotFound) {
		// 核对密码与写会话之间账号被删掉（另一台设备删号或管理后台注销）：这一次
		// 已经没有可依附的账号行，按凭据错误结束，避免将 ErrNotFound 误报为服务端故障。
		return Tokens{}, ErrInvalidCredentials
	}
	return tokens, err
}

var dummyHash, _ = HashPassword("zhixin-dummy-password")

// RequestLoginVerification sends a sign-in code to the account that owns the
// identifier. 验证码登录的第一步：给登记了这枚邮箱的账号发一枚六位验证码，没有
// 注册过的登录方式返回 ErrNotFound，不发信也不写验证码。发注册验证码那一步本来
// 就会答复邮箱是否已经注册，这里不新增可以探测的信息；收信预算与确认登录方式、
// 找回密码共用，同一条登录方式同一用途一分钟内只发一封。
func (s *Service) RequestLoginVerification(ctx context.Context, rawIdentifier string) error {
	kind, identifier, err := signInIdentifier(rawIdentifier)
	if err != nil {
		return ErrInvalidInput
	}
	u, err := s.store.UserByIdentifier(ctx, kind, identifier)
	if err != nil {
		// 没有这类登录方式时按 ErrNotFound 返回，交给处理器回 404。
		return err
	}
	return s.issueAccountCode(ctx, u.ID, PurposeLogin, kind, identifier, u.PasswordHash)
}

// LoginWithCode signs a device in with the six-digit code sent by
// RequestLoginVerification. 验证码不对、过期或输错次数过多都按 ErrInvalidCode
// 结束，账号不存在也是同一个答案。验证码立即作废，旧账号需经密码重设确认邮箱。
func (s *Service) LoginWithCode(ctx context.Context, rawIdentifier, code, device string) (Tokens, error) {
	kind, identifier, err := signInIdentifier(rawIdentifier)
	if err != nil {
		return Tokens{}, ErrInvalidCode
	}
	u, err := s.store.UserByIdentifier(ctx, kind, identifier)
	if errors.Is(err, ErrNotFound) {
		return Tokens{}, ErrInvalidCode
	}
	if err != nil {
		return Tokens{}, err
	}
	codeHash, err := s.checkCode(ctx, PurposeLogin, kind, identifier, code)
	if err != nil {
		return Tokens{}, err
	}
	// 验证码先作废再发会话：消费是一次条件删除，只有摘要与有效期都对得上的那一枚
	// 才删得到，两个请求同时提交同一枚时只有一个能继续，后到的按无效验证码结束。
	// 作废失败时这一次没有会话，用户重新发一枚即可，不会出现验证码用掉了、会话
	// 没有建起来又登不进去的循环。
	consumed, err := s.store.ConsumeCode(ctx, PurposeLogin, kind, identifier, codeHash, s.now())
	if err != nil {
		return Tokens{}, err
	}
	if !consumed {
		return Tokens{}, ErrInvalidCode
	}
	// 旧账号的初始密码可能由非邮箱持有人设置，只有重设密码可以完成认领。
	ident, err := s.store.IdentityByIdentifier(ctx, kind, identifier)
	if errors.Is(err, ErrNotFound) {
		return Tokens{}, ErrInvalidCode
	}
	if err != nil {
		return Tokens{}, err
	}
	if ident.VerifiedAt.IsZero() {
		return Tokens{}, ErrPasswordUpgradeRequired
	}
	// 传当前密码摘要：验证码校验与写会话之间如果重设了密码，这次登录不留下会话，
	// 与密码登录的收尾一致。存储按摘要不一致拒绝时同样按验证码失效答复，用户重发
	// 一枚或用新密码登录；账号在这期间被删掉时也没有可依附的行，同样按验证码失效
	// 结束，不把 ErrNotFound 冒成服务端故障。
	tokens, err := s.issue(ctx, u.ID, device, u.PasswordHash)
	if errors.Is(err, ErrInvalidCredentials) || errors.Is(err, ErrNotFound) {
		return Tokens{}, ErrInvalidCode
	}
	return tokens, err
}

var errRefreshLimited = errors.New("refresh rate limited")

// refreshGrace 是旧刷新令牌按“同一客户端重试”处理的宽限期。固定 60 秒，重试
// 不延长：宽限期若按每次重试重新计算，复制了令牌的一方可以每隔 59 秒重放一次
// 而永远不被发现。
const refreshGrace = 60 * time.Second

// refresh 轮换会话，旧刷新令牌立即失效。它是包内唯一的刷新入口，处理器在轮换
// 之前通过 allowed 按账号扣一次刷新预算；allowed 返回 false 时以
// errRefreshLimited 结束，旧令牌不消费，客户端稍后仍可用它重试。
//
// requestID 是客户端为这次刷新生成的标识，重试时原样带上；服务端据此判断旧
// 令牌是同一客户端的重试还是被复制之后的重放。
func (s *Service) refresh(ctx context.Context, refreshToken, requestID string, allowed func(string) bool) (Tokens, error) {
	now := s.now()
	oldHash := hashToken(refreshToken)
	sess, err := s.store.SessionByRefreshHash(ctx, oldHash)
	switch {
	case errors.Is(err, ErrNotFound):
		// 旧令牌已经不在会话表里：可能是已经轮换掉的令牌又出现，交给重放检测。
		return s.handleRefreshReuse(ctx, oldHash, requestID, now, allowed)
	case err != nil:
		return Tokens{}, err
	}
	if !now.Before(sess.RefreshExpires) {
		return Tokens{}, ErrInvalidToken
	}
	if allowed != nil && !allowed(sess.UserID) {
		return Tokens{}, errRefreshLimited
	}
	// 轮换与重放记录在存储的同一个事务或同一把锁里完成：客户端要么拿到新令牌
	// 且旧摘要已经记下，要么两步都没有发生、旧令牌仍然可用。两步之间不再有请求
	// 取消或写库失败留下的中间状态。
	return s.rotateSessionAndRecord(ctx, sess.ID, oldHash, sess.UserID, now, RefreshUsed{
		TokenHash:  oldHash,
		SessionID:  sess.ID,
		UserID:     sess.UserID,
		RequestID:  requestID,
		RotatedAt:  now,
		GraceUntil: now.Add(refreshGrace),
	})
}

// handleRefreshReuse 处理一个已经轮换掉的刷新令牌再次出现。
//
// 宽限期内、request_id 与原记录一致时按同一客户端的重试处理：用同一份记录再
// 轮换一次，宽限截止时间保持不变。其余情况（宽限期已过、request_id 缺失或不同）
// 视为令牌被复制，撤销该账号的全部会话与全部模型代理密钥，并记一条安全事件。
// 完全没有记录时连账号都无法定位，只回 401。
func (s *Service) handleRefreshReuse(ctx context.Context, oldHash, requestID string, now time.Time, allowed func(string) bool) (Tokens, error) {
	used, err := s.store.UsedRefresh(ctx, oldHash)
	if errors.Is(err, ErrNotFound) {
		return Tokens{}, ErrInvalidToken
	}
	if err != nil {
		return Tokens{}, err
	}
	if requestID == "" || requestID != used.RequestID || !now.Before(used.GraceUntil) {
		if s.securityLog != nil {
			// 只记账号、会话与请求标识，不记令牌本身。
			s.securityLog.Warn("refresh token reuse",
				slog.String("user_id", used.UserID),
				slog.String("session_id", used.SessionID),
				slog.String("request_id", requestID),
			)
		}
		// 先锁账号，再在同一事务撤销全部密钥与会话，避免并发签发留下新凭据。
		revoked, err := s.store.RevokeCredentials(ctx, used.UserID)
		if err != nil {
			return Tokens{}, err
		}
		if s.securityLog != nil && revoked > 0 {
			s.securityLog.Warn("revoked api keys after refresh token reuse",
				slog.String("user_id", used.UserID),
				slog.Int64("keys", revoked),
			)
		}
		return Tokens{}, ErrInvalidToken
	}
	// 重试换掉上一对令牌：存储会在同一个事务里把原旧令牌与刚用掉的令牌都记成
	// 指向新的一对，宽限截止时间沿用原记录。同一客户端在宽限期内连续重试因此都
	// 能拿到新令牌，而宽限期不会因为重试变长；这次轮换与两条记录一起成功或一起
	// 不发生，不存在只换令牌、旧摘要没记下的窗口。
	if allowed != nil && !allowed(used.UserID) {
		return Tokens{}, errRefreshLimited
	}
	return s.rotateSessionAndRecord(ctx, used.SessionID, used.ReplacedRefreshHash, used.UserID, now, RefreshUsed{
		TokenHash:  oldHash,
		SessionID:  used.SessionID,
		UserID:     used.UserID,
		RequestID:  used.RequestID,
		RotatedAt:  now,
		GraceUntil: used.GraceUntil,
	})
}

// rotateSessionAndRecord 生成一对新令牌，交给存储把轮换与重放记录放在同一个事务
// 或同一把锁里完成。used 是要写入记录的旧摘要：正常刷新时它就是这次消费的
// oldRefreshHash；宽限期内的重试里它是客户端提交的更早摘要，存储会同时记下它
// 与这次消费的当前摘要。记录里“本次发出的令牌”由存储按新摘要填好。CAS 失败
// 说明这次刷新已经输给并发的另一个请求，按无效令牌处理，不撤销会话。
func (s *Service) rotateSessionAndRecord(ctx context.Context, sessionID, oldRefreshHash, userID string, now time.Time, used RefreshUsed) (Tokens, error) {
	access, refresh := newToken(), newToken()
	accessExpires := now.Add(s.accessTTL)
	refreshExpires := now.Add(s.refreshTTL)
	err := s.store.RotateSessionAndRecord(ctx, sessionID, oldRefreshHash,
		hashToken(access), hashToken(refresh), accessExpires, refreshExpires, used)
	if errors.Is(err, ErrInvalidToken) {
		return Tokens{}, ErrInvalidToken
	}
	if err != nil {
		return Tokens{}, err
	}
	return Tokens{
		AccessToken:      access,
		RefreshToken:     refresh,
		TokenType:        "Bearer",
		AccessExpiresAt:  accessExpires,
		RefreshExpiresAt: refreshExpires,
		UserID:           userID,
	}, nil
}

// Authenticate resolves an access token.
func (s *Service) Authenticate(ctx context.Context, accessToken string) (Principal, error) {
	sess, err := s.store.SessionByAccessHash(ctx, hashToken(accessToken))
	if errors.Is(err, ErrNotFound) {
		return Principal{}, ErrInvalidToken
	}
	if err != nil {
		return Principal{}, err
	}
	if !s.now().Before(sess.AccessExpires) {
		return Principal{}, ErrInvalidToken
	}
	return Principal{
		UserID:          sess.UserID,
		SessionID:       sess.ID,
		ContactVerified: sess.ContactVerified,
	}, nil
}

// Logout ends one session.
func (s *Service) Logout(ctx context.Context, p Principal) error {
	err := s.store.DeleteSession(ctx, p.SessionID)
	if errors.Is(err, ErrNotFound) {
		return nil
	}
	return err
}

// Account 返回账号与它的登录方式，供 GET /v1/me 使用。账号在鉴权之后、读取之前
// 被删掉时已经没有可以继续使用的身份，按令牌失效结束，客户端据此重新登录，不能
// 把存储层的 ErrNotFound 冒成服务端故障。
func (s *Service) Account(ctx context.Context, p Principal) (User, []Identity, error) {
	u, err := s.store.UserByID(ctx, p.UserID)
	if errors.Is(err, ErrNotFound) {
		return User{}, nil, ErrInvalidToken
	}
	if err != nil {
		return User{}, nil, err
	}
	identities, err := s.store.Identities(ctx, p.UserID)
	if errors.Is(err, ErrNotFound) {
		return User{}, nil, ErrInvalidToken
	}
	if err != nil {
		return User{}, nil, err
	}
	return u, identities, nil
}

// RequestIdentityVerification sends a six-digit code to one of the account's own
// login identities. 已经确认过的直接返回 nil，不重复发送。
func (s *Service) RequestIdentityVerification(ctx context.Context, p Principal, identityID string) error {
	ident, err := s.store.Identity(ctx, p.UserID, identityID)
	if err != nil {
		return err
	}
	if !ident.VerifiedAt.IsZero() {
		return nil
	}
	return s.issueCode(ctx, p.UserID, PurposeVerifyContact, ident.Kind, ident.Identifier)
}

// ConfirmIdentityVerification 校验验证码，未验证的旧账号需要先重设密码。
// 与验证码登录、注册同序，按版本消费验证码，旧码不会误删新码或直接确认邮箱。
func (s *Service) ConfirmIdentityVerification(ctx context.Context, p Principal, identityID, code string) error {
	ident, err := s.store.Identity(ctx, p.UserID, identityID)
	if err != nil {
		return err
	}
	codeHash, err := s.checkCode(ctx, PurposeVerifyContact, ident.Kind, ident.Identifier, code)
	if err != nil {
		return err
	}
	consumed, err := s.store.ConsumeCode(ctx, PurposeVerifyContact, ident.Kind, ident.Identifier, codeHash, s.now())
	if err != nil {
		return err
	}
	if !consumed {
		return ErrInvalidCode
	}
	if ident.VerifiedAt.IsZero() {
		return ErrPasswordUpgradeRequired
	}
	return nil
}

// RequestPasswordReset sends a code to the account that owns the identifier. The
// recipient can recover an account even if that identity was never confirmed.
func (s *Service) RequestPasswordReset(ctx context.Context, rawIdentifier string) error {
	kind, identifier, err := parseIdentifier(rawIdentifier)
	if err != nil {
		return ErrInvalidInput
	}
	if s.senders == nil || len(s.codeSecret) == 0 {
		return ErrMailUnavailable
	}
	u, err := s.store.UserByIdentifier(ctx, kind, identifier)
	if errors.Is(err, ErrNotFound) {
		return nil
	}
	if err != nil {
		return err
	}
	err = s.issueAccountCode(ctx, u.ID, PurposeResetPassword, kind, identifier, u.PasswordHash)
	// 冷却、收件地址预算、实例总量与发信暂停一律按“已受理”返回 nil：重设密码
	// 的入口是公开的，回得不一样就能试出邮箱是否注册过，也试出限流的状态。
	var paused mailPauseError
	if errors.Is(err, ErrCodeTooSoon) || errors.As(err, new(sendRateError)) ||
		errors.As(err, new(instanceSendRateError)) || errors.As(err, &paused) {
		return nil
	}
	return err
}

// ResetPassword replaces the password, confirms the identity that received the
// code and ends every session of the account, including the device that asked
// for the reset.
func (s *Service) ResetPassword(ctx context.Context, rawIdentifier, code, newPassword string) error {
	kind, identifier, err := parseIdentifier(rawIdentifier)
	if err != nil {
		return ErrInvalidInput
	}
	if err := checkPassword(newPassword); err != nil {
		return err
	}
	ident, err := s.store.IdentityByIdentifier(ctx, kind, identifier)
	if errors.Is(err, ErrNotFound) {
		return ErrInvalidCode
	}
	if err != nil {
		return err
	}
	codeHash, err := s.checkCode(ctx, PurposeResetPassword, kind, identifier, code)
	if err != nil {
		return err
	}
	hash, err := s.hashPassword(ctx, newPassword)
	if err != nil {
		return err
	}
	// 校验过再交给存储在事务里重新比对一次摘要：验证码用掉、密码换掉、那种登录
	// 方式确认、会话清掉四件事一起提交，两个重试请求不会都成功，也不会出现
	// “密码换了但旧会话还在”的中间状态。
	err = s.store.ResetPassword(ctx, PasswordReset{
		UserID:          ident.UserID,
		IdentityID:      ident.ID,
		Purpose:         PurposeResetPassword,
		Kind:            kind,
		Identifier:      identifier,
		ExpectedHash:    codeHash,
		NewPasswordHash: hash,
		Now:             s.now(),
	})
	if errors.Is(err, ErrInvalidCode) {
		return ErrInvalidCode
	}
	return err
}

// issueCode 生成一枚六位验证码并交给按登录方式分发的发送接口。发信失败时删除
// 刚写入的记录，避免用户收到“已发送”却永远等不到消息；这种登录方式还没有接上
// 发送通道时返回 ErrSenderUnsupported。收信预算的键是 kind:identifier。
func (s *Service) issueCode(ctx context.Context, userID, purpose, kind, identifier string) error {
	return s.issueAccountCode(ctx, userID, purpose, kind, identifier, "")
}

func (s *Service) issueAccountCode(ctx context.Context, userID, purpose, kind, identifier, expectedPasswordHash string) error {
	if s.senders == nil || len(s.codeSecret) == 0 {
		return ErrMailUnavailable
	}
	capable := s.senders.CanSend(kind)
	if !capable {
		// 邮箱是对外承诺过的通道，没配置按“暂时不可用”返回，运维看日志能认出是
		// 配置问题；手机号与微信是还没有接上发送方，答案只能是“暂不支持”。
		if kind == KindEmail {
			return ErrMailUnavailable
		}
		return ErrSenderUnsupported
	}
	existing, err := s.store.Code(ctx, purpose, kind, identifier)
	switch {
	case err == nil && s.now().Sub(existing.CreatedAt) < s.codeCooldown:
		return ErrCodeTooSoon
	case err != nil && !errors.Is(err, ErrNotFound):
		return err
	}
	if delay := s.mailPause(); delay > 0 {
		return mailPauseError{retryAfter: delay}
	}
	// 收件预算与实例总量都用可退的扣减：邮件没有发出去就不该占掉当天的额度，
	// 否则 SMTP 抖一次、用户重试几次就会把当天四枚验证码的额度耗光。成功之后
	// 不退款，失败路径统一调用 refundAll。
	refunds := make([]func(), 0, 2)
	refundAll := func() {
		for _, refund := range refunds {
			if refund != nil {
				refund()
			}
		}
	}
	if s.sendLimits != nil {
		refund, delay := s.sendLimits.TakeRefundable(kind + ":" + identifier)
		if delay > 0 {
			return sendRateError{retryAfter: delay}
		}
		refunds = append(refunds, refund)
	}
	if s.globalSendLimits != nil {
		refund, delay := s.globalSendLimits.TakeRefundable("global")
		if delay > 0 {
			// 实例总量拦下时这一封信不会发，已经扣掉的收件预算要退回去。
			refundAll()
			return instanceSendRateError{retryAfter: delay}
		}
		refunds = append(refunds, refund)
	}
	code, err := newCode()
	if err != nil {
		refundAll()
		return err
	}
	now := s.now()
	version := newID()
	c := Code{
		Cooldown:             s.codeCooldown,
		ExpectedPasswordHash: expectedPasswordHash,
		Purpose:              purpose,
		Kind:                 kind,
		Identifier:           identifier,
		UserID:               userID,
		CodeHash:             version + "." + s.hashCode(purpose, kind, identifier, version+"."+code),
		ExpiresAt:            now.Add(s.codeTTL),
		CreatedAt:            now,
	}
	if err := s.store.PutCode(ctx, c); err != nil {
		refundAll()
		return err
	}
	err = s.senders.SendCode(ctx, kind, identifier, purpose, code, s.codeTTL)
	if err != nil {
		_ = s.store.DeleteCode(ctx, purpose, kind, identifier, c.CodeHash)
		refundAll()
		if errors.Is(err, ErrSenderUnsupported) {
			return ErrSenderUnsupported
		}
		// 暂停不是“没有配置发信”：保留带等待时长的类型，接口才能回 429 并给出
		// Retry-After，而不是回 503 让客户端以为这个实例不卖验证码。
		var pause mailPauseError
		if errors.As(err, &pause) {
			return pause
		}
		if errors.Is(err, ErrMailPaused) {
			return mailPauseError{retryAfter: max(1, s.mailPause())}
		}
		return fmt.Errorf("%w: %v", ErrMailUnavailable, err)
	}
	return nil
}

// checkCode 校验验证码；过期、输错达到上限与不存在都归为 ErrInvalidCode。
func (s *Service) checkCode(ctx context.Context, purpose, kind, identifier, code string) (string, error) {
	c, err := s.store.Code(ctx, purpose, kind, identifier)
	if errors.Is(err, ErrNotFound) {
		return "", ErrInvalidCode
	}
	if err != nil {
		return "", err
	}
	if !s.now().Before(c.ExpiresAt) {
		_ = s.store.DeleteCode(ctx, purpose, kind, identifier, c.CodeHash)
		return "", ErrInvalidCode
	}
	attempts, err := s.store.IncrementCodeAttempts(ctx, purpose, kind, identifier, c.CodeHash)
	if errors.Is(err, ErrNotFound) {
		return "", ErrInvalidCode
	}
	if err != nil {
		return "", err
	}
	if attempts > maxCodeAttempts {
		_ = s.store.DeleteCode(ctx, purpose, kind, identifier, c.CodeHash)
		return "", ErrInvalidCode
	}
	code = strings.TrimSpace(code)
	if len(code) != 6 {
		return "", ErrInvalidCode
	}
	// 新验证码使用随机版本区分两次签发，即使六位数字恰巧相同。旧码在原有效期内仍可校验。
	prefix := ""
	if v, _, ok := strings.Cut(c.CodeHash, "."); ok {
		prefix = v + "."
	}
	got := prefix + s.hashCode(purpose, kind, identifier, prefix+code)
	if subtle.ConstantTimeCompare([]byte(c.CodeHash), []byte(got)) != 1 {
		return "", ErrInvalidCode
	}
	return c.CodeHash, nil
}

// hashCode 把用途、登录方式与验证码一起做 HMAC：换了登录方式或用途之后同一枚
// 验证码对不上，库里也没有能直接穷举的明文。
func (s *Service) hashCode(purpose, kind, identifier, code string) string {
	mac := hmac.New(sha256.New, s.codeSecret)
	for _, part := range []string{purpose, kind, identifier, code} {
		mac.Write([]byte(part))
		mac.Write([]byte{0})
	}
	return hex.EncodeToString(mac.Sum(nil))
}

func newCode() (string, error) {
	n, err := rand.Int(rand.Reader, big.NewInt(1_000_000))
	if err != nil {
		return "", err
	}
	return fmt.Sprintf("%06d", n.Int64()), nil
}

// VerifyCurrentPassword 在不可撤销的操作之前重新核对一次密码：拿着别人设备上
// 的访问令牌不能直接把账号删掉，也不能清空云端数据。密码校验与登录共用同一个
// 内存预算与哈希校验规则。
func (s *Service) VerifyCurrentPassword(ctx context.Context, p Principal, password string) error {
	_, err := s.currentPasswordHash(ctx, p, password)
	return err
}

func (s *Service) currentPasswordHash(ctx context.Context, p Principal, password string) (string, error) {
	if passwordTooLong(password) {
		return "", ErrInvalidCredentials
	}
	u, err := s.store.UserByID(ctx, p.UserID)
	if errors.Is(err, ErrNotFound) {
		return "", ErrInvalidCredentials
	}
	if err != nil {
		return "", err
	}
	ok, err := s.verifyPassword(ctx, u.PasswordHash, password)
	if errors.Is(err, errPasswordBusy) {
		return "", err
	}
	if err != nil || !ok {
		return "", ErrInvalidCredentials
	}
	return u.PasswordHash, nil
}

// DeleteAccount removes every piece of server-side data for the account: the
// caller-supplied data first, then the user row. Identities, sessions, sync log,
// backups and usage go with it through the schema's ON DELETE CASCADE. Any
// cleanup failure stops before the user row is removed, so the request can be
// retried. 本人删号在装配处按账号独占执行，同账号的在途云端写在请求进来时就被
// 挡掉，所以这里不提前结束会话：清理失败时会话照旧可用，用户不必重新登录。
func (s *Service) DeleteAccount(ctx context.Context, p Principal, password string) error {
	if err := s.VerifyCurrentPassword(ctx, p, password); err != nil {
		return err
	}
	return s.deleteAccountStorage(ctx, p.UserID)
}

// DeleteAccountByID 注销一个账号，供管理后台使用：不核对账号本人的密码，现有数据
// 清理与 DeleteAccount 相同。管理入口不经过按账号的独占，所以先结束会话与模型代理
// 密钥，再删各业务包的数据，最后删账号行：清理对象存储可能持续数秒，这期间不应该
// 再以这个账号的身份读写云端数据，否则会给按前缀清理过的对象存储留下没有元数据的
// 孤儿字节。两步都是幂等的；清理失败时账号还在，管理员再点一次即可继续，用户需要
// 重新登录。账号不存在时返回 ErrNotFound。这个入口只在管理令牌之后被调用，调用方
// 负责确认要注销的编号。
func (s *Service) DeleteAccountByID(ctx context.Context, userID string) error {
	if _, err := s.store.UserByID(ctx, userID); err != nil {
		return err
	}
	if err := s.store.DeleteUserSessions(ctx, userID); err != nil {
		return err
	}
	if _, err := s.store.RevokeAllKeys(ctx, userID); err != nil {
		return err
	}
	return s.deleteAccountStorage(ctx, userID)
}

// deleteAccountStorage 先让各业务包删掉这个账号的数据（备份与附件的字节、嵌入
// 池里的链接等），再删账号行；删行成功之后子表按外键级联清空。清理失败时不删行，
// 调用方可以重试。
func (s *Service) deleteAccountStorage(ctx context.Context, userID string) error {
	if s.deleteAccountData != nil {
		if err := s.deleteAccountData(ctx, userID); err != nil {
			return err
		}
	}
	return s.store.DeleteUser(ctx, userID)
}

// issue 生成一对令牌并写入会话。expectedPasswordHash 由调用方传入刚核对过的
// 密码摘要，存储层在写会话的同一个事务或锁里再核对一次，登录核对密码与写会话
// 之间如果重设了密码，这次登录不会留下会话。
func (s *Service) issue(ctx context.Context, userID, device, expectedPasswordHash string) (Tokens, error) {
	return s.issueWithUpgrade(ctx, userID, device, expectedPasswordHash, "")
}

func (s *Service) issueWithUpgrade(ctx context.Context, userID, device, expectedPasswordHash, upgrade string) (Tokens, error) {
	now := s.now()
	access, refresh := newToken(), newToken()
	sess := Session{
		PasswordUpgrade: upgrade,
		ID:              newID(),
		UserID:          userID,
		DeviceName:      cleanDevice(device),
		AccessHash:      hashToken(access),
		RefreshHash:     hashToken(refresh),
		AccessExpires:   now.Add(s.accessTTL),
		RefreshExpires:  now.Add(s.refreshTTL),
		CreatedAt:       now,
	}
	if err := s.store.CreateSession(ctx, sess, s.maxSessions, expectedPasswordHash); err != nil {
		return Tokens{}, err
	}
	return Tokens{
		AccessToken:      access,
		RefreshToken:     refresh,
		TokenType:        "Bearer",
		AccessExpiresAt:  sess.AccessExpires,
		RefreshExpiresAt: sess.RefreshExpires,
		UserID:           userID,
	}, nil
}
