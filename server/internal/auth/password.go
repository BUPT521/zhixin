package auth

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"strings"

	"golang.org/x/crypto/argon2"
)

// RFC 9106 §4 的第二组推荐参数。
// argonMemoryKiB 是单次哈希占用的内存，密码预算用的 MiB 数由它换算（budget.go）。
const (
	argonMemoryKiB = 64 * 1024
	argonTime      = 3
	argonThreads   = 4
	argonKeyLen    = 32
	argonSaltLen   = 16
)

var b64 = base64.RawStdEncoding

// HashPassword returns a PHC-formatted argon2id hash.
func HashPassword(password string) (string, error) {
	salt := make([]byte, argonSaltLen)
	if _, err := rand.Read(salt); err != nil {
		return "", err
	}
	key := argon2.IDKey([]byte(password), salt, argonTime, argonMemoryKiB, argonThreads, argonKeyLen)
	return fmt.Sprintf("$argon2id$v=%d$m=%d,t=%d,p=%d$%s$%s",
		argon2.Version, argonMemoryKiB, argonTime, argonThreads, b64.EncodeToString(salt), b64.EncodeToString(key)), nil
}

var errBadHash = errors.New("auth: malformed password hash")

// LegacyPasswordParams 是旧密码摘要使用的 Argon2id 参数串。项目只接受新参数与
// 这一套旧参数，校验占用不得超过预算中的单次上限。
const LegacyPasswordParams = "m=19456,t=2,p=1"

// hashParams 是从 PHC 字符串解析并校验过的参数。
type hashParams struct {
	memory  uint32
	time    uint32
	threads uint8
	salt    []byte
	key     []byte
}

// parsePasswordHash 解析 PHC 格式并校验参数范围，任何不合法都返回 errBadHash，
// 调用方据此把它当作凭据错误，不再继续计算。
func parsePasswordHash(encoded string) (hashParams, error) {
	if len(encoded) > 128 {
		return hashParams{}, errBadHash
	}
	parts := strings.Split(encoded, "$")
	if len(parts) != 6 || parts[0] != "" || parts[1] != "argon2id" || parts[2] != fmt.Sprintf("v=%d", argon2.Version) {
		return hashParams{}, errBadHash
	}
	mem, iter, threads := uint32(argonMemoryKiB), uint32(argonTime), uint8(argonThreads)
	switch parts[3] {
	case LegacyPasswordParams:
		mem, iter, threads = 19456, 2, 1
	case fmt.Sprintf("m=%d,t=%d,p=%d", mem, iter, threads):
	default:
		return hashParams{}, errBadHash
	}
	salt, err := b64.Strict().DecodeString(parts[4])
	if err != nil || len(salt) != argonSaltLen || b64.EncodeToString(salt) != parts[4] {
		return hashParams{}, errBadHash
	}
	key, err := b64.Strict().DecodeString(parts[5])
	if err != nil || len(key) != argonKeyLen || b64.EncodeToString(key) != parts[5] {
		return hashParams{}, errBadHash
	}
	return hashParams{memory: mem, time: iter, threads: threads, salt: salt, key: key}, nil
}

// IsLegacyPasswordHash 报告摘要是否按旧的 Argon2id 参数（m=19456,t=2,p=1）计算。
// 格式不合法的摘要不算旧摘要：登录校验会把它当作凭据错误，不会进入升级流程。
func IsLegacyPasswordHash(encoded string) bool {
	p, err := parsePasswordHash(encoded)
	if err != nil {
		return false
	}
	return p.memory == 19456 && p.time == 2 && p.threads == 1
}

// VerifyPassword reports whether password matches the encoded hash.
func VerifyPassword(encoded, password string) (bool, error) {
	p, err := parsePasswordHash(encoded)
	if err != nil {
		return false, err
	}
	got := argon2.IDKey([]byte(password), p.salt, p.time, p.memory, p.threads, uint32(len(p.key)))
	return subtle.ConstantTimeCompare(got, p.key) == 1, nil
}

// newToken returns 32 random bytes as URL-safe base64; tokens are opaque.
func newToken() string {
	b := make([]byte, 32)
	_, _ = rand.Read(b)
	return base64.RawURLEncoding.EncodeToString(b)
}

// hashToken is what the store keeps; the raw token only lives on the client.
func hashToken(token string) string {
	sum := sha256.Sum256([]byte(token))
	return hex.EncodeToString(sum[:])
}
