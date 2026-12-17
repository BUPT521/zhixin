// Package release 读取并校验应用安装包的发布清单，供应用内的更新检查使用。
//
// 清单是一份放在服务端本地的 JSON 文件：顶层 manifest 是对整份清单的外层签名，
// releases 里每个平台一条。服务端校验字段是否齐全、版本名与平台名的形状、地址
// 是否是可用的 https 地址、两条签名是否都能用可信密钥验证，并核对密钥有效期、
// 撤销时间、清单有效期、序号与历史状态。服务端不比较客户端版本，也不决定某次
// 更新是否必须安装：比较规则留在客户端一处，避免两边各写一套版本语义。形状校验
// 只做启动时的失败快检，防止清单写错之后客户端静默收不到更新。发布清单为什么用
// 文件而不是数据库见 ADR-0025，双签名与可信密钥的口径见 ADR-0127。
package release

import (
	"bytes"
	"crypto/ed25519"
	"crypto/mldsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// 版本名与平台名的形状只做格式校验，用来在启动时拒绝客户端一定解析不了的清单；
// 是否比客户端新、是否必须更新仍由客户端按自己的解析规则判断（ADR-0025），
// 服务端不比较版本。版本名的规则与客户端 release_version.dart 保持一致。
var (
	versionPattern  = regexp.MustCompile(`^\d+\.\d+\.\d+(?:[-+].*)?$`)
	platformPattern = regexp.MustCompile(`^[a-z][a-z0-9-]*$`)
)

// 清单两层的签名输入前缀：条目沿用 v2，外层 manifest 用 v3。
const (
	payloadPrefixV2 = "zhixin.release.v2."
	payloadPrefixV3 = "zhixin.release.v3."
)

var (
	// ErrUnsignedManifest 表示清单有记录但没有 manifest 外层签名。配置层按此
	// 记警告并停止下发，不阻塞启动。
	ErrUnsignedManifest = errors.New("release: 发布清单缺少 manifest 外层签名")
	// ErrExpiredManifest 表示 manifest 的 valid_until 早于当前时间。配置层按此
	// 记警告并停止下发，不阻塞启动。
	ErrExpiredManifest = errors.New("release: 发布清单已过有效期")
	// ErrManifestReplay 表示新清单的序号、内容或某个平台的构建号相对已接受的
	// 状态发生回退或同样内容的重复。配置层按此记警告并停止下发，不阻塞启动。
	ErrManifestReplay = errors.New("release: 发布清单疑似回放")
	// ErrManifestUntrusted 表示清单无法用可信密钥验证：找不到密钥、密钥已过期
	// 或已撤销、签名不符。配置层按此拒绝启动。
	ErrManifestUntrusted = errors.New("release: 发布清单不可信")
)

// Entry 是发布清单里一个平台的一条记录。
type Entry struct {
	// Platform 是平台名，例如 android。
	Platform string `json:"platform"`
	// Version 是版本名，例如 0.2.0。
	Version string `json:"version"`
	// Build 是 Android 的 versionCode。
	Build int64 `json:"build"`
	// PublishedAt 是这一版的发布日期，YYYY-MM-DD；留空表示没有写。
	PublishedAt string `json:"published_at"`
	// URL 是安装包地址，正式实例应写 https。
	URL string `json:"url"`
	// SHA256 是安装包的哈希，必填；发布清单与安装包对不上时客户端无法发现
	// 被替换的包，因此不再允许省略。
	SHA256 string `json:"sha256"`
	// Signature 是安装包 SHA-256 的 Ed25519 签名（base64），由应用使用内置公钥验证。
	Signature      string `json:"signature"`
	MLDSASignature string `json:"ml_dsa_signature"`
	// Size 是安装包的字节数，可选。
	Size int64 `json:"size"`
	// MinVersion 是建议客户端保持的最低版本；低于它的客户端在提示里用建议尽快
	// 更新的措辞，仍然可以关闭提示继续使用本机功能。
	MinVersion string `json:"min_version"`
	// Notes 是这一版的更新说明。
	Notes string `json:"notes"`
	// KeyID 是签发这条记录的可信密钥编号；留空表示服务端按可信密钥逐个尝试。
	KeyID string `json:"key_id,omitempty"`
}

// Manifest 是清单外层签名，覆盖整份清单的内容，并由服务端在分发之前验证。
type Manifest struct {
	// KeyID 是签发这份清单的可信密钥编号。
	KeyID string `json:"key_id"`
	// Sequence 是这份清单的序号，用来发现回放与回退。
	Sequence int64 `json:"sequence"`
	// ValidUntil 是清单有效期，RFC3339 秒级 UTC 文本。
	ValidUntil string `json:"valid_until"`
	// Signature 是 Ed25519 签名（base64）。
	Signature string `json:"signature"`
	// MLDSASignature 是 ML-DSA-65 签名（base64）。
	MLDSASignature string `json:"ml_dsa_signature"`
}

// Document 是发布清单文件的完整内容。Manifest 为空表示清单没有外层签名，
// 旧版单层清单就是这种形状；Releases 为空表示还没有发布过安装包。
type Document struct {
	Manifest *Manifest `json:"manifest,omitempty"`
	Releases []Entry   `json:"releases"`
}

// TrustFile 是可信发布密钥文件，与服务端的 ZHIXIN_RELEASE_TRUST_FILE 对应。
type TrustFile struct {
	Keys []TrustedKey `json:"keys"`
}

// TrustedKey 是一把可信发布密钥。not_before 与 not_after 必填，revoked_at
// 可选；公钥字段是原始字节的标准 base64。
type TrustedKey struct {
	ID               string `json:"id"`
	Ed25519PublicKey string `json:"ed25519_public_key"`
	MLDSAPublicKey   string `json:"ml_dsa_public_key"`
	NotBefore        string `json:"not_before"`
	NotAfter         string `json:"not_after"`
	RevokedAt        string `json:"revoked_at,omitempty"`

	ed25519Key ed25519.PublicKey
	mlDsaKey   *mldsa.PublicKey
	notBefore  time.Time
	notAfter   time.Time
	revokedAt  *time.Time
}

// Payload 返回一条记录的 v2 签名输入。字段顺序与整数格式固定，签名覆盖这些
// 字节而不是结构体，客户端也按同样的拼接方式重算。
func Payload(e Entry) []byte {
	parts := []string{
		b64(e.Platform),
		b64(e.Version),
		b64(strconv.FormatInt(e.Build, 10)),
		b64(e.PublishedAt),
		b64(e.URL),
		b64(e.SHA256),
		b64(e.Signature),
		b64(strconv.FormatInt(e.Size, 10)),
		b64(e.MinVersion),
		b64(e.Notes),
	}
	return []byte(payloadPrefixV2 + strings.Join(parts, "."))
}

// ManifestPayload 返回整份清单的 v3 签名输入：key_id、十进制序号、归一化成
// UTC 秒级 RFC3339 的有效期，随后是每条记录的 v2 签名输入（带前缀）各自再取
// 标准 base64，用英文句点连接。
func ManifestPayload(m Manifest, entries []Entry) ([]byte, error) {
	validUntil, err := ParseValidUntil(m.ValidUntil)
	if err != nil {
		return nil, err
	}
	parts := []string{
		b64(m.KeyID),
		b64(strconv.FormatInt(m.Sequence, 10)),
		b64(validUntil.UTC().Format(time.RFC3339)),
	}
	for _, e := range entries {
		parts = append(parts, base64.StdEncoding.EncodeToString(Payload(e)))
	}
	return []byte(payloadPrefixV3 + strings.Join(parts, ".")), nil
}

// ParseValidUntil 解析 manifest 的 valid_until。只接受 RFC3339 文本，返回值
// 归一到 UTC，签名输入与有效期判断都用同一份归一结果。
func ParseValidUntil(raw string) (time.Time, error) {
	t, err := time.Parse(time.RFC3339, strings.TrimSpace(raw))
	if err != nil {
		return time.Time{}, fmt.Errorf("release: manifest 的 valid_until 必须是 RFC3339 时间: %w", err)
	}
	return t.UTC(), nil
}

// ParseFile 读取清单并做形状校验，不验证签名。路径为空表示还没有发布过安装包，
// 返回空文档。文件存在但内容不合法时返回错误。开发阶段不承诺向下兼容，清单
// 格式可以随服务端一起改（ADR-0001）。
func ParseFile(path string) (*Document, error) {
	path = strings.TrimSpace(path)
	if path == "" {
		return nil, nil
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("release: 读不到发布清单: %w", err)
	}
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	var doc Document
	if err := dec.Decode(&doc); err != nil {
		return nil, fmt.Errorf("release: 发布清单不是合法的 JSON: %w", err)
	}
	// 顶层对象之后还有内容时不接受：多写一段说明性文字或第二个对象，都说明
	// 文件被改坏了。
	if err := dec.Decode(&struct{}{}); !errors.Is(err, io.EOF) {
		return nil, errors.New("release: 发布清单只能有一个 JSON 对象")
	}
	if err := validateShape(&doc); err != nil {
		return nil, err
	}
	return &doc, nil
}

// Load 读取、校验并验证发布清单，通过后把序号与构建号写回状态文件。path 为空
// 表示还没有发布过安装包，返回空文档；trustPath 与 statePath 在清单有记录时
// 必须给出。错误用 errors.Is 区分：ErrUnsignedManifest、ErrExpiredManifest 与
// ErrManifestReplay 由配置层记警告并停止下发，其余错误拒绝启动。
func Load(path, trustPath, statePath string) (*Document, error) {
	return LoadAt(time.Now(), path, trustPath, statePath)
}

// LoadAt 与 Load 相同，只是把当前时间作为参数传入，便于测试有效期与密钥窗口。
func LoadAt(now time.Time, path, trustPath, statePath string) (*Document, error) {
	doc, err := ParseFile(path)
	if err != nil {
		return nil, err
	}
	if doc == nil || doc.Manifest == nil {
		return doc, nil
	}
	if strings.TrimSpace(trustPath) == "" {
		return nil, errors.New("release: 配置了发布清单时必须配置可信密钥文件")
	}
	if strings.TrimSpace(statePath) == "" {
		return nil, errors.New("release: 配置了发布清单时必须配置状态文件")
	}
	trust, err := ParseTrustFile(trustPath)
	if err != nil {
		return nil, err
	}
	if err := VerifyDocument(now, doc, trust); err != nil {
		return nil, err
	}
	payload, err := ManifestPayload(*doc.Manifest, doc.Releases)
	if err != nil {
		return nil, err
	}
	state, err := readState(statePath)
	if err != nil {
		return nil, err
	}
	next, err := checkReplay(state, doc, payload)
	if err != nil {
		return nil, err
	}
	// 同一份清单重复加载时状态没有变化，不再重写文件：服务重启、迁移子命令和
	// 只读核对都不需要写盘，也少一次权限要求。
	if !state.equal(next) {
		if err := writeState(statePath, next); err != nil {
			return nil, err
		}
	}
	return doc, nil
}

// VerifyDocument 验证 manifest 外层签名与每条记录的签名，并核对密钥有效期、
// 撤销时间与清单有效期。历史状态不在这里判断，见 LoadAt。全部通过返回 nil。
func VerifyDocument(now time.Time, doc *Document, trust *TrustFile) error {
	if doc == nil {
		return nil
	}
	if doc.Manifest == nil {
		if len(doc.Releases) > 0 {
			return ErrUnsignedManifest
		}
		return nil
	}
	if trust == nil {
		return errors.New("release: 没有可信密钥，无法验证发布清单")
	}
	m := *doc.Manifest
	key, err := trust.keyByID(m.KeyID, now)
	if err != nil {
		return err
	}
	payload, err := ManifestPayload(m, doc.Releases)
	if err != nil {
		return err
	}
	if err := verifyEd25519(key.ed25519Key, payload, m.Signature); err != nil {
		return fmt.Errorf("%w: manifest 的 Ed25519 签名不符（key_id %q）", ErrManifestUntrusted, m.KeyID)
	}
	if err := verifyMLDSA(key.mlDsaKey, payload, m.MLDSASignature); err != nil {
		return fmt.Errorf("%w: manifest 的 ML-DSA-65 签名不符（key_id %q）", ErrManifestUntrusted, m.KeyID)
	}
	for i := range doc.Releases {
		e := doc.Releases[i]
		keys, err := trust.entryKeys(e.KeyID, now)
		if err != nil {
			return err
		}
		verified := false
		for _, candidate := range keys {
			if verifyEntry(candidate, e) == nil {
				verified = true
				break
			}
		}
		if !verified {
			return fmt.Errorf("%w: %s 的条目签名验证失败（key_id %q）", ErrManifestUntrusted, e.Platform, e.KeyID)
		}
	}
	// 有效期在签名验证之后判断：先确认这确实是可信的清单，再按过期处理。
	validUntil, err := ParseValidUntil(m.ValidUntil)
	if err != nil {
		return err
	}
	if now.After(validUntil) {
		return fmt.Errorf("%w: valid_until %s 早于当前时间 %s", ErrExpiredManifest,
			validUntil.Format(time.RFC3339), now.UTC().Format(time.RFC3339))
	}
	return nil
}

// ParseTrustFile 读取并校验可信密钥文件：编号唯一，公钥长度正确，有效期完整
// 且起点早于终点，撤销时间可解析。
func ParseTrustFile(path string) (*TrustFile, error) {
	data, err := os.ReadFile(strings.TrimSpace(path))
	if err != nil {
		return nil, fmt.Errorf("release: 读不到可信密钥文件: %w", err)
	}
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	var trust TrustFile
	if err := dec.Decode(&trust); err != nil {
		return nil, fmt.Errorf("release: 可信密钥文件不是合法的 JSON: %w", err)
	}
	if err := dec.Decode(&struct{}{}); !errors.Is(err, io.EOF) {
		return nil, errors.New("release: 可信密钥文件只能有一个 JSON 对象")
	}
	if len(trust.Keys) == 0 {
		return nil, errors.New("release: 可信密钥文件里没有密钥")
	}
	seen := make(map[string]bool, len(trust.Keys))
	for i := range trust.Keys {
		k := &trust.Keys[i]
		k.ID = strings.TrimSpace(k.ID)
		k.Ed25519PublicKey = strings.TrimSpace(k.Ed25519PublicKey)
		k.MLDSAPublicKey = strings.TrimSpace(k.MLDSAPublicKey)
		k.NotBefore = strings.TrimSpace(k.NotBefore)
		k.NotAfter = strings.TrimSpace(k.NotAfter)
		k.RevokedAt = strings.TrimSpace(k.RevokedAt)
		switch {
		case k.ID == "":
			return nil, fmt.Errorf("release: 可信密钥文件第 %d 条缺少 id", i+1)
		case seen[k.ID]:
			return nil, fmt.Errorf("release: 可信密钥文件里 id %q 出现了不止一次", k.ID)
		case k.Ed25519PublicKey == "":
			return nil, fmt.Errorf("release: 可信密钥 %q 缺少 ed25519_public_key", k.ID)
		case k.MLDSAPublicKey == "":
			return nil, fmt.Errorf("release: 可信密钥 %q 缺少 ml_dsa_public_key", k.ID)
		case k.NotBefore == "" || k.NotAfter == "":
			return nil, fmt.Errorf("release: 可信密钥 %q 的 not_before 与 not_after 都必填", k.ID)
		}
		seen[k.ID] = true
		raw, err := base64.StdEncoding.Strict().DecodeString(k.Ed25519PublicKey)
		if err != nil || len(raw) != ed25519.PublicKeySize {
			return nil, fmt.Errorf("release: 可信密钥 %q 的 ed25519_public_key 必须是 %d 字节公钥的 base64", k.ID, ed25519.PublicKeySize)
		}
		k.ed25519Key = ed25519.PublicKey(raw)
		mldsaRaw, err := base64.StdEncoding.Strict().DecodeString(k.MLDSAPublicKey)
		if err != nil || len(mldsaRaw) != mldsa.MLDSA65().PublicKeySize() {
			return nil, fmt.Errorf("release: 可信密钥 %q 的 ml_dsa_public_key 必须是 %d 字节公钥的 base64", k.ID, mldsa.MLDSA65().PublicKeySize())
		}
		k.mlDsaKey, err = mldsa.NewPublicKey(mldsa.MLDSA65(), mldsaRaw)
		if err != nil {
			return nil, fmt.Errorf("release: 可信密钥 %q 的 ml_dsa_public_key 无法解析: %w", k.ID, err)
		}
		k.notBefore, err = parseKeyTime(k.ID, "not_before", k.NotBefore)
		if err != nil {
			return nil, err
		}
		k.notAfter, err = parseKeyTime(k.ID, "not_after", k.NotAfter)
		if err != nil {
			return nil, err
		}
		if !k.notBefore.Before(k.notAfter) {
			return nil, fmt.Errorf("release: 可信密钥 %q 的 not_before 必须早于 not_after", k.ID)
		}
		if k.RevokedAt != "" {
			revoked, err := parseKeyTime(k.ID, "revoked_at", k.RevokedAt)
			if err != nil {
				return nil, err
			}
			k.revokedAt = &revoked
		}
	}
	return &trust, nil
}

// keyByID 按编号取密钥，并核对有效期与撤销状态。
func (t *TrustFile) keyByID(id string, now time.Time) (*TrustedKey, error) {
	for i := range t.Keys {
		k := &t.Keys[i]
		if k.ID != id {
			continue
		}
		if err := k.checkActive(now); err != nil {
			return nil, err
		}
		return k, nil
	}
	return nil, fmt.Errorf("%w: key_id %q 不在可信密钥文件里", ErrManifestUntrusted, id)
}

// entryKeys 返回可以用来验证某条记录的密钥。记录没写 key_id 时逐个尝试全部
// 当前有效的密钥；写了就只接受那一把。
func (t *TrustFile) entryKeys(keyID string, now time.Time) ([]*TrustedKey, error) {
	if keyID != "" {
		k, err := t.keyByID(keyID, now)
		if err != nil {
			return nil, err
		}
		return []*TrustedKey{k}, nil
	}
	var out []*TrustedKey
	for i := range t.Keys {
		k := &t.Keys[i]
		if k.checkActive(now) == nil {
			out = append(out, k)
		}
	}
	if len(out) == 0 {
		return nil, fmt.Errorf("%w: 没有当前有效的可信密钥", ErrManifestUntrusted)
	}
	return out, nil
}

// checkActive 判断密钥在 now 是否可用：已到起点、未到终点、未撤销。
func (k *TrustedKey) checkActive(now time.Time) error {
	if k.revokedAt != nil && !now.Before(*k.revokedAt) {
		return fmt.Errorf("%w: 可信密钥 %q 已于 %s 撤销", ErrManifestUntrusted, k.ID, k.revokedAt.UTC().Format(time.RFC3339))
	}
	if now.Before(k.notBefore) {
		return fmt.Errorf("%w: 可信密钥 %q 在 %s 之后才生效", ErrManifestUntrusted, k.ID, k.notBefore.UTC().Format(time.RFC3339))
	}
	if !now.Before(k.notAfter) {
		return fmt.Errorf("%w: 可信密钥 %q 已于 %s 过期", ErrManifestUntrusted, k.ID, k.notAfter.UTC().Format(time.RFC3339))
	}
	return nil
}

// verifyEntry 核对一条记录的两项签名：Ed25519 覆盖 SHA-256 的 64 个小写十六
// 进制字符，ML-DSA-65 覆盖 v2 签名输入。
func verifyEntry(k *TrustedKey, e Entry) error {
	if err := verifyEd25519(k.ed25519Key, []byte(e.SHA256), e.Signature); err != nil {
		return err
	}
	return verifyMLDSA(k.mlDsaKey, Payload(e), e.MLDSASignature)
}

func verifyEd25519(pub ed25519.PublicKey, message []byte, signature string) error {
	sig, err := base64.StdEncoding.Strict().DecodeString(signature)
	if err != nil {
		return fmt.Errorf("release: 签名不是标准 base64: %w", err)
	}
	if !ed25519.Verify(pub, message, sig) {
		return errors.New("release: Ed25519 签名不符")
	}
	return nil
}

func verifyMLDSA(pub *mldsa.PublicKey, message []byte, signature string) error {
	sig, err := base64.StdEncoding.Strict().DecodeString(signature)
	if err != nil {
		return fmt.Errorf("release: 签名不是标准 base64: %w", err)
	}
	if err := mldsa.Verify(pub, message, sig, nil); err != nil {
		return fmt.Errorf("release: ML-DSA-65 签名不符: %w", err)
	}
	return nil
}

// validateShape 校验清单的形状。先检查每条记录的基础字段，再判断有没有外层
// 签名：有记录而没有 manifest 的旧清单返回 ErrUnsignedManifest，由配置层记
// 警告并停止下发。错误信息都指出是哪一条或哪个平台。
func validateShape(doc *Document) error {
	seen := make(map[string]bool, len(doc.Releases))
	for i := range doc.Releases {
		e := &doc.Releases[i]
		e.Platform = strings.TrimSpace(e.Platform)
		e.Version = strings.TrimSpace(e.Version)
		e.PublishedAt = strings.TrimSpace(e.PublishedAt)
		e.URL = strings.TrimSpace(e.URL)
		e.SHA256 = strings.TrimSpace(e.SHA256)
		e.Signature = strings.TrimSpace(e.Signature)
		e.MinVersion = strings.TrimSpace(e.MinVersion)
		e.Notes = strings.TrimSpace(e.Notes)
		e.KeyID = strings.TrimSpace(e.KeyID)
		switch {
		case e.Platform == "":
			return fmt.Errorf("release: 第 %d 条缺少 platform", i+1)
		case !platformPattern.MatchString(e.Platform):
			return fmt.Errorf("release: %s 的 platform 只能用小写字母、数字与连字符", e.Platform)
		case e.Version == "":
			return fmt.Errorf("release: %s 缺少 version", e.Platform)
		case !versionPattern.MatchString(e.Version):
			return fmt.Errorf("release: %s 的 version 必须是 x.y.z（可以带 -dev 或 +构建号 后缀）", e.Platform)
		case e.MinVersion != "" && !versionPattern.MatchString(e.MinVersion):
			return fmt.Errorf("release: %s 的 min_version 必须是 x.y.z（可以带后缀）", e.Platform)
		case e.Build <= 0:
			// Android 的 versionCode 从 1 开始，漏写 build 与写 0 都会让客户端
			// 把它当成“同样的构建号”而不提示更新。
			return fmt.Errorf("release: %s 的 build 必须大于 0", e.Platform)
		case e.Size < 0:
			return fmt.Errorf("release: %s 的 size 不能是负数", e.Platform)
		}
		if seen[e.Platform] {
			return fmt.Errorf("release: 平台 %s 出现了不止一条", e.Platform)
		}
		seen[e.Platform] = true
		if err := checkURL(e.URL); err != nil {
			return fmt.Errorf("release: %s 的 url %w", e.Platform, err)
		}
		if !httpx.ValidSHA256(e.SHA256) {
			return fmt.Errorf("release: %s 的 sha256 必填，且必须是 64 位小写十六进制", e.Platform)
		}
		sig, err := base64.StdEncoding.DecodeString(e.Signature)
		if err != nil || len(sig) != ed25519.SignatureSize {
			return fmt.Errorf("release: %s 的 signature 必须是 %d 字节 Ed25519 签名的 base64", e.Platform, ed25519.SignatureSize)
		}
	}
	// 旧版单层清单没有 manifest；有记录时停止下发，而不是当作写错的文件拒绝
	// 启动，因为服务仍然可以正常提供其他功能。
	if doc.Manifest == nil {
		if len(doc.Releases) > 0 {
			return ErrUnsignedManifest
		}
		return nil
	}
	m := doc.Manifest
	m.KeyID = strings.TrimSpace(m.KeyID)
	m.ValidUntil = strings.TrimSpace(m.ValidUntil)
	m.Signature = strings.TrimSpace(m.Signature)
	m.MLDSASignature = strings.TrimSpace(m.MLDSASignature)
	switch {
	case m.KeyID == "":
		return errors.New("release: manifest 缺少 key_id")
	case m.Sequence <= 0:
		return fmt.Errorf("release: manifest 的 sequence 必须大于 0，得到 %d", m.Sequence)
	case m.MLDSASignature == "":
		return errors.New("release: manifest 缺少 ml_dsa_signature")
	}
	if _, err := ParseValidUntil(m.ValidUntil); err != nil {
		return err
	}
	if err := checkBase64Size("manifest", "signature", m.Signature, ed25519.SignatureSize); err != nil {
		return err
	}
	if err := checkBase64Size("manifest", "ml_dsa_signature", m.MLDSASignature, mldsa.MLDSA65().SignatureSize()); err != nil {
		return err
	}
	// 有外层签名之后，每条记录的 ML-DSA-65 签名也必须在形状上成立。
	for i := range doc.Releases {
		e := &doc.Releases[i]
		if e.MLDSASignature == "" {
			return fmt.Errorf("release: %s 缺少 ml_dsa_signature", e.Platform)
		}
		if err := checkBase64Size(e.Platform, "ml_dsa_signature", e.MLDSASignature, mldsa.MLDSA65().SignatureSize()); err != nil {
			return err
		}
	}
	return nil
}

// checkBase64Size 要求字段是严格的标准 base64，且解码后正好 size 字节。
func checkBase64Size(where, field, raw string, size int) error {
	decoded, err := base64.StdEncoding.Strict().DecodeString(raw)
	if err != nil || len(decoded) != size || base64.StdEncoding.EncodeToString(decoded) != raw {
		return fmt.Errorf("release: %s 的 %s 必须是 %d 字节签名的标准 base64", where, field, size)
	}
	return nil
}

// checkURL 只接受 https 绝对地址：正式更新包必须走加密连接，否则清单与安装包
// 都可能在中途被替换。本机联调也走 https 或直接改清单测试，不为 http 开口子。
func checkURL(raw string) error {
	if raw == "" {
		return errors.New("不能为空")
	}
	u, err := url.Parse(raw)
	if err != nil {
		return errors.New("不是合法的地址")
	}
	if u.Scheme != "https" {
		return errors.New("必须使用 https")
	}
	if u.Host == "" {
		return errors.New("缺少主机名")
	}
	return nil
}

// stateFile 是状态文件的 JSON 形状：已接受的最大序号与内容哈希，以及每个平台
// 已接受的最高构建号与对应哈希。
type stateFile struct {
	Sequence      int64                 `json:"sequence"`
	ContentSHA256 string                `json:"content_sha256"`
	Builds        map[string]stateBuild `json:"builds"`
}

type stateBuild struct {
	Build  int64  `json:"build"`
	SHA256 string `json:"sha256"`
}

// equal 比较两份状态是否完全一致；Builds 是 map，不能直接用 == 比较结构体。
func (s stateFile) equal(other stateFile) bool {
	if s.Sequence != other.Sequence || s.ContentSHA256 != other.ContentSHA256 ||
		len(s.Builds) != len(other.Builds) {
		return false
	}
	for platform, build := range s.Builds {
		if other.Builds[platform] != build {
			return false
		}
	}
	return true
}

// readState 读取状态文件。文件不存在表示还没有接受过清单，返回零值。
func readState(path string) (stateFile, error) {
	var state stateFile
	data, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return state, nil
	}
	if err != nil {
		return state, fmt.Errorf("release: 读不到发布清单状态文件: %w", err)
	}
	if err := json.Unmarshal(data, &state); err != nil {
		return state, fmt.Errorf("release: 发布清单状态文件不是合法的 JSON: %w", err)
	}
	return state, nil
}

// checkReplay 比较新清单与已接受的状态，返回要通过写回的新状态。序号回退、
// 同一序号内容不同、构建号回退、同一构建号哈希不同都按回放处理。
func checkReplay(state stateFile, doc *Document, payload []byte) (stateFile, error) {
	m := *doc.Manifest
	sum := sha256.Sum256(payload)
	content := hex.EncodeToString(sum[:])
	if state.Sequence > m.Sequence {
		return state, fmt.Errorf("%w: 新清单的 sequence %d 小于已接受的 %d", ErrManifestReplay, m.Sequence, state.Sequence)
	}
	if m.Sequence == state.Sequence && state.ContentSHA256 != "" && state.ContentSHA256 != content {
		return state, fmt.Errorf("%w: sequence %d 的内容与已接受的不一致", ErrManifestReplay, m.Sequence)
	}
	next := state
	if next.Builds == nil {
		next.Builds = make(map[string]stateBuild, len(doc.Releases))
	}
	for _, e := range doc.Releases {
		old, ok := next.Builds[e.Platform]
		if ok {
			if e.Build < old.Build {
				return state, fmt.Errorf("%w: %s 的 build %d 小于已接受的 %d", ErrManifestReplay, e.Platform, e.Build, old.Build)
			}
			if e.Build == old.Build && old.SHA256 != "" && !strings.EqualFold(old.SHA256, e.SHA256) {
				return state, fmt.Errorf("%w: %s 的 build %d 的 sha256 与已接受的不一致", ErrManifestReplay, e.Platform, e.Build)
			}
		}
		next.Builds[e.Platform] = stateBuild{Build: e.Build, SHA256: e.SHA256}
	}
	next.Sequence = m.Sequence
	next.ContentSHA256 = content
	return next, nil
}

// writeState 原子写回状态文件：先写同目录临时文件并设为 0600，再改名覆盖，
// 这样进程中途退出也不会留下半个 JSON。
func writeState(path string, state stateFile) error {
	data, err := json.MarshalIndent(state, "", "  ")
	if err != nil {
		return fmt.Errorf("release: 序列化发布清单状态: %w", err)
	}
	dir := filepath.Dir(path)
	tmp, err := os.CreateTemp(dir, ".release-state-*")
	if err != nil {
		return fmt.Errorf("release: 写发布清单状态文件: %w", err)
	}
	tmpName := tmp.Name()
	defer os.Remove(tmpName)
	if err := tmp.Chmod(0o600); err != nil {
		tmp.Close()
		return fmt.Errorf("release: 写发布清单状态文件: %w", err)
	}
	if _, err := tmp.Write(append(data, '\n')); err != nil {
		tmp.Close()
		return fmt.Errorf("release: 写发布清单状态文件: %w", err)
	}
	if err := tmp.Close(); err != nil {
		return fmt.Errorf("release: 写发布清单状态文件: %w", err)
	}
	if err := os.Rename(tmpName, path); err != nil {
		return fmt.Errorf("release: 写发布清单状态文件: %w", err)
	}
	return nil
}

// parseKeyTime 解析可信密钥文件里的时间字段，错误信息带上密钥编号与字段名。
func parseKeyTime(id, field, raw string) (time.Time, error) {
	t, err := time.Parse(time.RFC3339, raw)
	if err != nil {
		return time.Time{}, fmt.Errorf("release: 可信密钥 %q 的 %s 必须是 RFC3339 时间: %w", id, field, err)
	}
	return t, nil
}

func b64(s string) string {
	return base64.StdEncoding.EncodeToString([]byte(s))
}
