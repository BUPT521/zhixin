// Package config 加密保存在数据库里的少量机密，目前只有模型来源的 key。
//
// 算法是 AES-256-GCM，密钥来自 ZHIXIN_SECRET_KEY（32 字节的 base64）。密文的
// v2 使用 HKDF 派生独立的模型密钥，随机 nonce 与认证标签随密文保存。
// 数据库与它的备份泄露时，没有这把密钥就读不出 key；密钥本身只在服务器的环境
// 变量里，不进仓库、不进数据库。
package config

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/hkdf"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
	"strings"
)

const prefix = "v2:"

// ErrUndecryptable 表示密文损坏，或者不是用当前密钥与上一把密钥加密的。
var ErrUndecryptable = errors.New("secretbox: cannot decrypt with the current key")

// Box 用一把固定密钥加解密。零值不可用，用 New、NewWithPrevious 或 Random
// 创建。配置了上一把主密钥时，Open 在当前密钥解不开之后再用上一把试一次，Seal
// 始终只写当前密钥的 v2 密文。
type Box struct {
	aead       cipher.AEAD
	legacy     cipher.AEAD
	prevAEAD   cipher.AEAD
	prevLegacy cipher.AEAD
}

// ParseKey 解析 ZHIXIN_SECRET_KEY：标准或 URL 安全的 base64，带不带填充都可以，
// 解出来必须正好 32 字节。
func ParseKey(s string) ([]byte, error) {
	s = strings.TrimSpace(s)
	for _, enc := range []*base64.Encoding{base64.StdEncoding, base64.RawStdEncoding, base64.URLEncoding, base64.RawURLEncoding} {
		if key, err := enc.DecodeString(s); err == nil {
			if len(key) != 32 {
				return nil, fmt.Errorf("want 32 bytes after base64 decoding, got %d", len(key))
			}
			return key, nil
		}
	}
	return nil, errors.New("not valid base64; generate one with `openssl rand -base64 32`")
}

// New 用 32 字节密钥创建 Box，不配置上一把密钥。
func New(key []byte) (*Box, error) {
	return NewWithPrevious(key, nil)
}

// NewWithPrevious 用当前密钥与上一把主密钥创建 Box：Seal 只写当前密钥的 v2
// 密文，Open 先试当前密钥，解不开再试上一把，供主密钥轮换之后读取旧密文。上一把
// 为空表示没有配置；非空时同样必须是 32 字节。
func NewWithPrevious(current, previous []byte) (*Box, error) {
	b, err := newCiphers(current)
	if err != nil {
		return nil, err
	}
	if len(previous) == 0 {
		return b, nil
	}
	prev, err := newCiphers(previous)
	if err != nil {
		return nil, err
	}
	b.prevAEAD, b.prevLegacy = prev.aead, prev.legacy
	return b, nil
}

// newCiphers 由一把 32 字节主密钥构造两个 AEAD：aead 是 v2 的 HKDF 派生密钥加
// 随机 nonce，legacy 是 v1 直接使用主密钥的显式 nonce 形式。
func newCiphers(key []byte) (*Box, error) {
	if len(key) != 32 {
		return nil, fmt.Errorf("secretbox: want a 32-byte key, got %d", len(key))
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	legacy, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	derived, err := hkdf.Key(sha256.New, key, nil, "zhixin/provider-key/v2", 32)
	if err != nil {
		return nil, err
	}
	v2, err := aes.NewCipher(derived)
	if err != nil {
		return nil, err
	}
	aead, err := cipher.NewGCMWithRandomNonce(v2)
	if err != nil {
		return nil, err
	}
	return &Box{aead: aead, legacy: legacy}, nil
}

// Random 生成一把只在本进程有效的密钥，供测试使用。
func Random() *Box {
	key := make([]byte, 32)
	if _, err := rand.Read(key); err != nil {
		panic(err) // crypto/rand 失败时进程本来也无法继续
	}
	b, _ := New(key)
	return b
}

// Seal 加密 plaintext；空字符串原样返回空字符串，表示“没有设置”。aad 是不加密
// 但参与认证的附加数据：解密时必须给出相同的 aad，密文因此不能被挪到别的
// 记录上使用（例如把一把 key 挪给另一个地址）。
func (b *Box) Seal(plaintext, aad string) (string, error) {
	if plaintext == "" {
		return "", nil
	}
	out := b.aead.Seal(nil, nil, []byte(plaintext), []byte(aad))
	return prefix + base64.StdEncoding.EncodeToString(out), nil
}

// Open 解密 Seal 的结果；空字符串返回空字符串。aad 必须与加密时相同。
func (b *Box) Open(sealed, aad string) (string, error) {
	if sealed == "" {
		return "", nil
	}
	aead, previous := b.aead, b.prevAEAD
	body, ok := strings.CutPrefix(sealed, prefix)
	if !ok {
		body, ok = strings.CutPrefix(sealed, "v1:")
		aead, previous = b.legacy, b.prevLegacy
	}
	if !ok {
		return "", ErrUndecryptable
	}
	raw, err := base64.StdEncoding.Strict().DecodeString(body)
	if err != nil || len(raw) < aead.NonceSize()+aead.Overhead() || base64.StdEncoding.EncodeToString(raw) != body {
		return "", ErrUndecryptable
	}
	n := aead.NonceSize()
	plain, err := aead.Open(nil, raw[:n], raw[n:], []byte(aad))
	if err != nil {
		// 当前密钥解不开时再试上一把；上一把为空或同样解不开都按不可解密处理，
		// 不把“是哪一把密钥”泄露给调用方。
		if previous == nil {
			return "", ErrUndecryptable
		}
		plain, err = previous.Open(nil, raw[:n], raw[n:], []byte(aad))
		if err != nil {
			return "", ErrUndecryptable
		}
	}
	return string(plain), nil
}
