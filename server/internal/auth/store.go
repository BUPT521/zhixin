package auth

import (
	"context"
	"errors"
	"time"
)

// User is an account. One account holds one person's learning data (ADR-0008).
// 账号本身只保存密码；邮箱这类联系方式各在 user_identity 占一行（ADR-0038）。
type User struct {
	ID           string
	PasswordHash string
	CreatedAt    time.Time
}

// AccountRecord 是管理后台列账号时的一行：账号本身与它的全部登录方式。
// 账号页按创建时间倒序显示，登录方式也按创建时间排列。
type AccountRecord struct {
	User       User
	Identities []Identity
}

// Identity 是账号的一种登录方式。一种联系方式只能属于一个账号，
// (Kind, Identifier) 上有唯一约束；VerifiedAt 为零值表示还没有用验证码确认。
type Identity struct {
	ID         string
	UserID     string
	Kind       string
	Identifier string
	VerifiedAt time.Time
	CreatedAt  time.Time
}

// 登录方式的种类。取值也是 user_identity.kind 的 check 约束；代码现在只写
// email，phone 与 wechat 的位置已经留好。
const (
	KindEmail  = "email"
	KindPhone  = "phone"
	KindWechat = "wechat"
)

// Code purposes. The values are also the auth_code.purpose check constraint.
const (
	// PurposeVerifyContact 确认某一种登录方式；PurposeResetPassword 用于找回密码，
	// 顺带确认收到验证码的那种登录方式；PurposeLogin 用于用验证码登录（ADR-0106），
	// 旧账号首次确认邮箱必须通过重设密码撤销旧凭据。
	PurposeVerifyContact = "verify_contact"
	PurposeResetPassword = "reset_password"
	PurposeLogin         = "login"
)

// Code is one active verification or password reset code. 验证码按登录方式保存，
// 不挂在账号上：还没有注册的邮箱或手机号也能先发一枚，所以 UserID 允许为空。
// Only the issuance ID and HMAC-SHA256 are stored; the plain code exists
// only in the message sent to the user.
type Code struct {
	// 只用于发码时的条件写入。
	Cooldown             time.Duration
	ExpectedPasswordHash string `json:"-"`
	Purpose              string
	Kind                 string
	Identifier           string
	UserID               string
	CodeHash             string
	ExpiresAt            time.Time
	CreatedAt            time.Time
}

// Session is one signed-in device. Only token hashes are stored.
type Session struct {
	// PasswordUpgrade 仅在创建会话的事务中用于升级已核对的旧密码摘要，不写入会话表。
	PasswordUpgrade string `json:"-"`
	ID              string
	UserID          string
	DeviceName      string
	AccessHash      string
	RefreshHash     string
	AccessExpires   time.Time
	RefreshExpires  time.Time
	CreatedAt       time.Time
	// ContactVerified 表示这个账号至少有一种登录方式已经确认；按访问令牌查询
	// 会话时从 user_identity 算出。
	ContactVerified bool
}

// APIKey 是给用户自己的脚本或第三方工具调用模型的一把密钥（ADR-0063）。
// 密钥本身只在签发那一次返回，库里只存 SHA-256；Prefix 是前几位，用于列表展示
// 与撤销时辨认。没有有效期：不过期，只能显式撤销。ContactVerified 只在按摘要
// 鉴权时填充，与访问令牌同一口径（至少一种登录方式确认过）。
type APIKey struct {
	// 仅在签发事务中复核，不写入密钥记录。
	SessionID            string `json:"-"`
	ExpectedPasswordHash string `json:"-"`
	ID                   string
	UserID               string
	Name                 string
	Prefix               string
	Revoked              bool
	// RevokedAt 是撤销的时刻，只在存储层用于每日清理，列表与响应不返回。
	RevokedAt       time.Time
	LastUsedAt      time.Time
	CreatedAt       time.Time
	ContactVerified bool
}

// RefreshUsed 是一次已经轮换掉的刷新令牌摘要。旧令牌再次出现时，服务层用它
// 判断是同一客户端的重试还是令牌被复制：宽限期内且 request_id 一致算重试，
// 其余算盗用。只存摘要，不存令牌本身。
type RefreshUsed struct {
	TokenHash           string
	SessionID           string
	UserID              string
	RequestID           string
	RotatedAt           time.Time
	GraceUntil          time.Time
	ReplacedRefreshHash string
}

// PasswordReset 是一次重设密码要在一个事务（或同一把锁）里做完的四件事：
// 用掉验证码、换密码、把收到验证码的那种登录方式标为已确认、作废该账号的
// 全部会话。收到验证码本身就是这条联系方式属于本人的证据，所以顺带确认它。
type PasswordReset struct {
	UserID          string
	IdentityID      string
	Purpose         string
	Kind            string
	Identifier      string
	ExpectedHash    string
	NewPasswordHash string
	Now             time.Time
}

var (
	ErrNotFound = errors.New("auth: not found")
	// ErrIdentifierTaken 表示这种登录方式已经被别的账号登记。
	ErrIdentifierTaken = errors.New("auth: identifier already registered")
)

// Store persists users, identities and sessions. The PostgreSQL implementation
// follows internal/store/schema.sql.
type Store interface {
	// CreateAccount 在一个事务（或同一把锁）里写入账号与它的第一种登录方式：
	// 登录方式撞上唯一约束时整个账号都不落地，返回 ErrIdentifierTaken。
	CreateAccount(ctx context.Context, u User, ident Identity) error
	UserByID(ctx context.Context, id string) (User, error)
	// UserByIdentifier 按 (kind, identifier) 找账号；没有登记时返回 ErrNotFound。
	UserByIdentifier(ctx context.Context, kind, identifier string) (User, error)
	// ListAccounts 按创建时间倒序分页列出账号，返回这一页的账号与匹配总数。
	// query 为空时列出全部，否则匹配账号编号或登录方式标识的子串；它只供管理
	// 后台使用，登录与鉴权仍按 (kind, identifier) 精确查找。
	ListAccounts(ctx context.Context, query string, limit, offset int) ([]AccountRecord, int, error)
	// Identities 按创建顺序列出账号的登录方式。
	Identities(ctx context.Context, userID string) ([]Identity, error)
	// Identity 只认这个账号名下的登录方式；编号不存在或属于别的账号时返回
	// ErrNotFound。
	Identity(ctx context.Context, userID, identityID string) (Identity, error)
	// IdentityByIdentifier 按 (kind, identifier) 找登录方式，用于找回密码时定位
	// 收到验证码的那条联系方式；没有登记时返回 ErrNotFound。
	IdentityByIdentifier(ctx context.Context, kind, identifier string) (Identity, error)
	SetIdentityVerified(ctx context.Context, userID, identityID string, at time.Time) error
	// DeleteUser removes the account and, like the schema's ON DELETE CASCADE,
	// its identities and sessions.
	DeleteUser(ctx context.Context, id string) error

	// CreateSession 保存一条会话。maxPerUser 是这个账号保留的会话数上限，
	// 超出时在同一个事务或锁内先删最旧的再插入，并发登录也守得住。
	//
	// expectedPasswordHash 是登录时核对过的密码摘要。非空时，实现要在删除旧
	// 会话与插入新会话的同一个事务或锁里再核对一次账号当前的密码摘要，不一致
	// 返回 ErrInvalidCredentials：登录核对密码与写会话之间如果重设了密码，这次
	// 登录不能发出新会话。空字符串表示不核对，供只写会话的装配与测试使用。
	CreateSession(ctx context.Context, s Session, maxPerUser int, expectedPasswordHash string) error
	SessionByAccessHash(ctx context.Context, hash string) (Session, error)
	SessionByRefreshHash(ctx context.Context, hash string) (Session, error)
	// RotateSessionAndRecord 在同一个事务或同一把锁里完成轮换与重放记录：CAS
	// 换掉会话的两个令牌摘要，再写入旧摘要的重放记录。两步一起成功或一起不发
	// 生，刷新因此没有“令牌换了但重放记录没写入”的中间状态：写记录失败时会话
	// 保持原样，客户端拿旧令牌重试即可，不会既拿不到新令牌又失去旧令牌。
	//
	// oldRefreshHash 是这次要消费的会话当前摘要，used.TokenHash 是这次要记下的
	// 旧摘要。正常刷新两者相同，只写一条记录；宽限期内的重试里 used.TokenHash
	// 是客户端提交的更早摘要，与当前摘要不同，两条记录都指向本次发出的新令牌。
	// 记录里“本次发出的令牌”由实现按 newAccessHash 与 newRefreshHash 填好，调用
	// 方不用设置，轮换后的会话与记录因此不会写成两对不同的令牌。
	RotateSessionAndRecord(ctx context.Context, id, oldRefreshHash, newAccessHash, newRefreshHash string, accessExpires, refreshExpires time.Time, used RefreshUsed) error
	// UsedRefresh 返回已经轮换掉的刷新令牌摘要；没有记录时返回 ErrNotFound。
	UsedRefresh(ctx context.Context, tokenHash string) (RefreshUsed, error)
	DeleteSession(ctx context.Context, id string) error
	DeleteUserSessions(ctx context.Context, userID string) error
	// RevokeCredentials 在同一个事务撤销账号的会话和个人密钥。
	RevokeCredentials(ctx context.Context, userID string) (int64, error)

	// CreateKey 保存一把模型代理密钥，同时核对每个账号的有效密钥上限：达到
	// maxActive 把时返回 ErrKeyLimit。计数与写入在同一个事务或同一把锁里完成，
	// 并发签发不会各自按旧计数通过。
	CreateKey(ctx context.Context, key APIKey, keyHash string, maxActive int) error
	// KeysByUser 按创建时间倒序列出账号的全部密钥，包括已经撤销的。
	KeysByUser(ctx context.Context, userID string) ([]APIKey, error)
	// KeyByHash 按摘要找一把仍然有效的密钥；不存在或已经撤销时返回 ErrNotFound。
	// 返回的行里 ContactVerified 与访问令牌同一口径。
	KeyByHash(ctx context.Context, keyHash string) (APIKey, error)
	// RevokeKey 撤销当前账号名下的一把密钥。不存在、已经撤销或属于别的账号时
	// 返回 ErrNotFound，调用方据此回 404。
	RevokeKey(ctx context.Context, userID, id string) error
	// RevokeAllKeys 撤销账号名下所有仍然有效的密钥，返回撤销的条数。手动“撤销
	// 全部”与重设密码都用它，已经撤销的行保持不变。
	RevokeAllKeys(ctx context.Context, userID string) (int64, error)
	// TouchKey 把最近使用时间推进到 now；实现按十分钟粒度条件写入，大部分请求
	// 不会真的更新这一行。
	TouchKey(ctx context.Context, id string) error
	// PruneRevokedKeys 删除 revokedBefore 之前撤销的密钥行，返回删除的行数。已
	// 撤销的行只用于列表回看，超过保留期之后删掉，表不会随反复签发与撤销变长。
	PruneRevokedKeys(ctx context.Context, revokedBefore time.Time) (int64, error)
	// PruneExpired 删除刷新令牌已过期的会话与已过期的验证码；仍在有效期内的
	// 行不受影响。过期数据留在库里不影响正确性，清理只控制表的大小。
	PruneExpired(ctx context.Context, now, usedBefore time.Time) error
	// PruneUnverified 删除 before 之前创建、且没有任何一种已验证登录方式的账号，
	// 返回删除的账号数。账号的登录方式、会话、验证码与重放记录一并删除，与
	// schema 的 ON DELETE CASCADE 一致；保留期内注册的账号与已确认的账号不受影响。
	PruneUnverified(ctx context.Context, before time.Time) (int64, error)

	// ResetPassword 在一个事务里用掉验证码、换密码、确认那种登录方式并删除该
	// 账号的全部会话，四步要么一起成功，要么都不发生。验证码要同时匹配用途、
	// 登录方式、摘要且未过期才算用掉，否则返回 ErrInvalidCode。
	ResetPassword(ctx context.Context, reset PasswordReset) error

	// PutCode replaces the active code for one login identity and purpose.
	PutCode(ctx context.Context, c Code) error
	// Code returns ErrNotFound when no code is active.
	Code(ctx context.Context, purpose, kind, identifier string) (Code, error)
	// IncrementCodeAttempts adds one failed attempt and returns the new count.
	IncrementCodeAttempts(ctx context.Context, purpose, kind, identifier, expectedHash string) (int, error)
	DeleteCode(ctx context.Context, purpose, kind, identifier, expectedHash string) error
	// ConsumeCode 条件消费一枚验证码：只有用途、登录方式、摘要都对上且未过期时
	// 才删除并返回 true；没有这一枚、摘要对不上或已经过期时返回 false，且不删除。
	// 校验通过之后由调用方用它完成“先作废再发会话”的收尾，并发请求里只有先到的
	// 那个删到，后到的按无效验证码结束。
	ConsumeCode(ctx context.Context, purpose, kind, identifier, codeHash string, now time.Time) (bool, error)
}
