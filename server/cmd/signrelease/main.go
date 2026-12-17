// Command signrelease 用 Ed25519 与 ML-DSA-65 为 Android 发版签名，并生成带
// manifest 外层签名的发布清单。
package main

import (
	"crypto/ed25519"
	"crypto/mldsa"
	"crypto/rand"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"log"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/BUPT521/zhixin/server/internal/release"
)

func main() {
	if err := run(os.Args[1:], os.Getenv, time.Now(), os.Stdout); err != nil {
		log.Fatal(err)
	}
}

// run 是发版工具的全部逻辑，参数由 main 传入，便于单元测试直接调用。
func run(args []string, getenv func(string) string, now time.Time, stdout io.Writer) error {
	mldsaKey, err := mldsaSigningKey(getenv)
	if err != nil {
		return err
	}
	public := base64.StdEncoding.EncodeToString(mldsaKey.PublicKey().Bytes())
	if len(args) == 1 && args[0] == "public" {
		fmt.Fprintln(stdout, public)
		return nil
	}
	if public != strings.TrimSpace(getenv("RELEASE_MLDSA_PUBLIC_KEY")) {
		return errors.New("ML-DSA public key mismatch")
	}
	signingKey, err := ed25519SigningKey(getenv("RELEASE_SIGNING_KEY_BASE64"))
	if err != nil {
		return err
	}
	if len(args) != 6 {
		return errors.New("usage: signrelease version build sha256 signature size output")
	}
	build, err := strconv.ParseInt(args[1], 10, 64)
	if err != nil || build <= 0 {
		return fmt.Errorf("build 必须是正整数: %q", args[1])
	}
	size, err := strconv.ParseInt(args[4], 10, 64)
	if err != nil || size < 0 {
		return fmt.Errorf("size 必须是非负整数: %q", args[4])
	}
	keyID := strings.TrimSpace(getenv("RELEASE_KEY_ID"))
	if keyID == "" {
		return errors.New("RELEASE_KEY_ID is required")
	}
	sequence, err := strconv.ParseInt(strings.TrimSpace(getenv("RELEASE_SEQUENCE")), 10, 64)
	if err != nil || sequence <= 0 {
		return errors.New("RELEASE_SEQUENCE 必须是正整数")
	}
	validUntil, err := release.ParseValidUntil(getenv("RELEASE_VALID_UNTIL"))
	if err != nil {
		return fmt.Errorf("RELEASE_VALID_UNTIL: %w", err)
	}
	if !validUntil.After(now.UTC()) {
		return fmt.Errorf("RELEASE_VALID_UNTIL 必须晚于当前时间: %s", validUntil.Format(time.RFC3339))
	}

	sha := strings.TrimSpace(args[2])
	entrySignature := strings.TrimSpace(args[3])
	edSig, err := base64.StdEncoding.Strict().DecodeString(entrySignature)
	if err != nil || len(edSig) != ed25519.SignatureSize {
		return errors.New("传入的条目签名必须是 64 字节 Ed25519 签名的标准 base64")
	}
	// 私钥与传入的条目签名配对，保证清单里的 Ed25519 签名确实由这把密钥签发。
	if !ed25519.Verify(signingKey.Public().(ed25519.PublicKey), []byte(sha), edSig) {
		return errors.New("RELEASE_SIGNING_KEY_BASE64 与传入的条目签名不匹配")
	}

	e := release.Entry{
		Platform:    "android",
		Version:     args[0],
		Build:       build,
		PublishedAt: now.UTC().Format(time.DateOnly),
		URL:         strings.TrimSpace(getenv("RELEASE_URL")),
		SHA256:      sha,
		Signature:   entrySignature,
		Size:        size,
		MinVersion:  strings.TrimSpace(getenv("RELEASE_MIN_VERSION")),
		Notes:       strings.TrimSpace(getenv("RELEASE_NOTES")),
		KeyID:       keyID,
	}
	mldsaSig, err := mldsaKey.Sign(rand.Reader, release.Payload(e), nil)
	if err != nil {
		return fmt.Errorf("sign entry with ML-DSA-65: %w", err)
	}
	e.MLDSASignature = base64.StdEncoding.EncodeToString(mldsaSig)

	manifest := release.Manifest{
		KeyID:      keyID,
		Sequence:   sequence,
		ValidUntil: validUntil.UTC().Format(time.RFC3339),
	}
	manifestPayload, err := release.ManifestPayload(manifest, []release.Entry{e})
	if err != nil {
		return err
	}
	manifestEdSig := ed25519.Sign(signingKey, manifestPayload)
	manifestMLDSASig, err := mldsaKey.Sign(rand.Reader, manifestPayload, nil)
	if err != nil {
		return fmt.Errorf("sign manifest with ML-DSA-65: %w", err)
	}
	manifest.Signature = base64.StdEncoding.EncodeToString(manifestEdSig)
	manifest.MLDSASignature = base64.StdEncoding.EncodeToString(manifestMLDSASig)

	doc := release.Document{Manifest: &manifest, Releases: []release.Entry{e}}
	data, err := json.Marshal(doc)
	if err != nil {
		return err
	}
	output := args[5]
	if err := os.WriteFile(output, append(data, '\n'), 0o644); err != nil {
		return err
	}
	return selfCheck(output, now, e, manifestPayload, manifestEdSig, manifestMLDSASig, signingKey.Public().(ed25519.PublicKey), mldsaKey.PublicKey(), strings.TrimSpace(getenv("RELEASE_TRUST_FILE")))
}

// selfCheck 回读刚写出的清单：核对内容与签名，并在配置了 RELEASE_TRUST_FILE
// 时用可信密钥文件完整走一遍服务端的验证流程。
func selfCheck(path string, now time.Time, want release.Entry, manifestPayload, manifestEdSig, manifestMLDSASig []byte,
	edPub ed25519.PublicKey, mldsaPub *mldsa.PublicKey, trustPath string) error {
	doc, err := release.ParseFile(path)
	if err != nil {
		return err
	}
	if doc == nil || doc.Manifest == nil || len(doc.Releases) != 1 || doc.Releases[0] != want {
		return errors.New("写出的发布清单与签名内容不一致")
	}
	if !ed25519.Verify(edPub, manifestPayload, manifestEdSig) {
		return errors.New("manifest 的 Ed25519 签名自检失败")
	}
	if err := mldsa.Verify(mldsaPub, manifestPayload, manifestMLDSASig, nil); err != nil {
		return fmt.Errorf("manifest 的 ML-DSA-65 签名自检失败: %w", err)
	}
	if trustPath == "" {
		return nil
	}
	trust, err := release.ParseTrustFile(trustPath)
	if err != nil {
		return err
	}
	return release.VerifyDocument(now, doc, trust)
}

// mldsaSigningKey 从 RELEASE_MLDSA_SEED 还原 ML-DSA-65 私钥。
func mldsaSigningKey(getenv func(string) string) (*mldsa.PrivateKey, error) {
	seed, err := base64.StdEncoding.DecodeString(strings.TrimSpace(getenv("RELEASE_MLDSA_SEED")))
	if err != nil || len(seed) != mldsa.PrivateKeySize {
		return nil, errors.New("expected a base64 ML-DSA seed of 32 bytes")
	}
	key, err := mldsa.NewPrivateKey(mldsa.MLDSA65(), seed)
	if err != nil {
		return nil, fmt.Errorf("load ML-DSA-65 key: %w", err)
	}
	return key, nil
}

// ed25519SigningKey 解析 RELEASE_SIGNING_KEY_BASE64：内容是 PKCS8 编码的
// Ed25519 私钥，PEM 文本或 DER 字节先各自 base64 再放入环境变量。
func ed25519SigningKey(raw string) (ed25519.PrivateKey, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return nil, errors.New("RELEASE_SIGNING_KEY_BASE64 is required")
	}
	der, err := base64.StdEncoding.DecodeString(raw)
	if err != nil {
		return nil, fmt.Errorf("RELEASE_SIGNING_KEY_BASE64 不是合法的 base64: %w", err)
	}
	if block, _ := pem.Decode(der); block != nil {
		der = block.Bytes
	}
	parsed, err := x509.ParsePKCS8PrivateKey(der)
	if err != nil {
		return nil, fmt.Errorf("RELEASE_SIGNING_KEY_BASE64 不是 PKCS8 私钥: %w", err)
	}
	key, ok := parsed.(ed25519.PrivateKey)
	if !ok {
		return nil, errors.New("RELEASE_SIGNING_KEY_BASE64 不是 Ed25519 私钥")
	}
	return key, nil
}
