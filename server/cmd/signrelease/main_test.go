package main

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/ed25519"
	"crypto/elliptic"
	"crypto/mldsa"
	"crypto/rand"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/release"
)

// signFixture 是一套固定的发版输入：真实 Ed25519 与 ML-DSA-65 密钥、安装包
// 哈希与 Ed25519 签名，以及对应的环境变量。
type signFixture struct {
	now       time.Time
	keyID     string
	edPriv    ed25519.PrivateKey
	mldsaPriv *mldsa.PrivateKey
	seed      []byte
	sha       string
	signature string
	env       map[string]string
}

func newSignFixture(t *testing.T) *signFixture {
	t.Helper()
	now := time.Date(2026, 12, 17, 0, 0, 0, 0, time.UTC)
	_, edPriv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatalf("generate Ed25519 key: %v", err)
	}
	seed := make([]byte, mldsa.PrivateKeySize)
	if _, err := rand.Read(seed); err != nil {
		t.Fatalf("random seed: %v", err)
	}
	mldsaPriv, err := mldsa.NewPrivateKey(mldsa.MLDSA65(), seed)
	if err != nil {
		t.Fatalf("ML-DSA key: %v", err)
	}
	der, err := x509.MarshalPKCS8PrivateKey(edPriv)
	if err != nil {
		t.Fatalf("marshal PKCS8: %v", err)
	}
	pemBytes := pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})
	sha := strings.Repeat("ab", 32)
	sig := ed25519.Sign(edPriv, []byte(sha))
	f := &signFixture{
		now:       now,
		keyID:     "release-2026-12",
		edPriv:    edPriv,
		mldsaPriv: mldsaPriv,
		seed:      seed,
		sha:       sha,
		signature: base64.StdEncoding.EncodeToString(sig),
	}
	f.env = map[string]string{
		"RELEASE_KEY_ID":             f.keyID,
		"RELEASE_SEQUENCE":           "12",
		"RELEASE_VALID_UNTIL":        now.Add(90 * 24 * time.Hour).Format(time.RFC3339),
		"RELEASE_SIGNING_KEY_BASE64": base64.StdEncoding.EncodeToString(pemBytes),
		"RELEASE_MLDSA_SEED":         base64.StdEncoding.EncodeToString(seed),
		"RELEASE_MLDSA_PUBLIC_KEY":   base64.StdEncoding.EncodeToString(mldsaPriv.PublicKey().Bytes()),
		"RELEASE_URL":                "https://example.test/zhixin-0.5.0.apk",
		"RELEASE_MIN_VERSION":        "0.5.0",
		"RELEASE_NOTES":              "说明",
	}
	return f
}

func (f *signFixture) args(output string) []string {
	return []string{"0.5.0", "6", f.sha, f.signature, "0", output}
}

func (f *signFixture) getenv() func(string) string {
	return func(key string) string { return f.env[key] }
}

// writeTrustFile 写出与服务端相同格式的可信密钥文件。
func (f *signFixture) writeTrustFile(t *testing.T) string {
	t.Helper()
	trust := release.TrustFile{Keys: []release.TrustedKey{{
		ID:               f.keyID,
		Ed25519PublicKey: base64.StdEncoding.EncodeToString(f.edPriv.Public().(ed25519.PublicKey)),
		MLDSAPublicKey:   base64.StdEncoding.EncodeToString(f.mldsaPriv.PublicKey().Bytes()),
		NotBefore:        f.now.Add(-24 * time.Hour).Format(time.RFC3339),
		NotAfter:         f.now.Add(2 * 365 * 24 * time.Hour).Format(time.RFC3339),
	}}}
	data, err := json.Marshal(trust)
	if err != nil {
		t.Fatalf("marshal trust: %v", err)
	}
	path := filepath.Join(t.TempDir(), "release-trust.json")
	if err := os.WriteFile(path, data, 0o600); err != nil {
		t.Fatalf("write trust: %v", err)
	}
	return path
}

func TestRunWritesSignedManifestAndTrustFileSelfCheck(t *testing.T) {
	f := newSignFixture(t)
	f.env["RELEASE_TRUST_FILE"] = f.writeTrustFile(t)
	output := filepath.Join(t.TempDir(), "releases.json")
	if err := run(f.args(output), f.getenv(), f.now, &bytes.Buffer{}); err != nil {
		t.Fatalf("run: %v", err)
	}
	doc, err := release.ParseFile(output)
	if err != nil {
		t.Fatalf("parse output: %v", err)
	}
	if doc.Manifest == nil {
		t.Fatal("输出应带 manifest 外层签名")
	}
	if doc.Manifest.KeyID != f.keyID || doc.Manifest.Sequence != 12 || doc.Manifest.ValidUntil != f.env["RELEASE_VALID_UNTIL"] {
		t.Fatalf("manifest 字段不对：%+v", doc.Manifest)
	}
	if len(doc.Releases) != 1 {
		t.Fatalf("应写出 1 条，得到 %d", len(doc.Releases))
	}
	e := doc.Releases[0]
	if e.Platform != "android" || e.Version != "0.5.0" || e.Build != 6 || e.KeyID != f.keyID {
		t.Fatalf("条目字段不对：%+v", e)
	}
	if e.SHA256 != f.sha || e.Signature != f.signature || e.URL != "https://example.test/zhixin-0.5.0.apk" {
		t.Fatalf("条目签名或地址不对：%+v", e)
	}
	if e.PublishedAt != "2026-12-17" {
		t.Fatalf("发布日期应取当前 UTC 日期，得到 %q", e.PublishedAt)
	}
	if !ed25519.Verify(f.edPriv.Public().(ed25519.PublicKey), []byte(e.SHA256), mustBase64(t, e.Signature)) {
		t.Fatal("条目的 Ed25519 签名应覆盖 SHA-256 文本")
	}
	if err := mldsa.Verify(f.mldsaPriv.PublicKey(), release.Payload(e), mustBase64(t, e.MLDSASignature), nil); err != nil {
		t.Fatalf("条目的 ML-DSA-65 签名应覆盖 v2 签名输入: %v", err)
	}
	payload, err := release.ManifestPayload(*doc.Manifest, doc.Releases)
	if err != nil {
		t.Fatalf("manifest payload: %v", err)
	}
	if !ed25519.Verify(f.edPriv.Public().(ed25519.PublicKey), payload, mustBase64(t, doc.Manifest.Signature)) {
		t.Fatal("manifest 的 Ed25519 签名应覆盖 v3 签名输入")
	}
	if err := mldsa.Verify(f.mldsaPriv.PublicKey(), payload, mustBase64(t, doc.Manifest.MLDSASignature), nil); err != nil {
		t.Fatalf("manifest 的 ML-DSA-65 签名应覆盖 v3 签名输入: %v", err)
	}
}

func TestRunRejectsTamperedManifest(t *testing.T) {
	f := newSignFixture(t)
	trust := f.writeTrustFile(t)
	output := filepath.Join(t.TempDir(), "releases.json")
	if err := run(f.args(output), f.getenv(), f.now, &bytes.Buffer{}); err != nil {
		t.Fatalf("run: %v", err)
	}
	doc, err := release.ParseFile(output)
	if err != nil {
		t.Fatalf("parse output: %v", err)
	}
	trustFile, err := release.ParseTrustFile(trust)
	if err != nil {
		t.Fatalf("parse trust: %v", err)
	}
	if err := release.VerifyDocument(f.now, doc, trustFile); err != nil {
		t.Fatalf("原清单应通过验证: %v", err)
	}

	// 改更新说明后再验证：manifest 外层签名覆盖整份内容，必须失败。
	doc.Releases[0].Notes = "被替换的说明"
	tampered := filepath.Join(t.TempDir(), "tampered.json")
	data, err := json.Marshal(doc)
	if err != nil {
		t.Fatalf("marshal: %v", err)
	}
	if err := os.WriteFile(tampered, data, 0o600); err != nil {
		t.Fatalf("write tampered: %v", err)
	}
	if err := release.VerifyDocument(f.now, doc, trustFile); err == nil {
		t.Fatal("篡改后的清单不应通过验证")
	}
}

func TestRunRejectsWrongSigningKey(t *testing.T) {
	f := newSignFixture(t)
	_, otherPriv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatalf("generate key: %v", err)
	}
	f.signature = base64.StdEncoding.EncodeToString(ed25519.Sign(otherPriv, []byte(f.sha)))
	output := filepath.Join(t.TempDir(), "releases.json")
	err = run(f.args(output), f.getenv(), f.now, &bytes.Buffer{})
	if err == nil || !strings.Contains(err.Error(), "不匹配") {
		t.Fatalf("条目签名与私钥不配对时应失败，得到 %v", err)
	}
	if _, statErr := os.Stat(output); !os.IsNotExist(statErr) {
		t.Fatal("失败时不应写出清单")
	}
}

func TestRunRejectsKeyErrors(t *testing.T) {
	cases := []struct {
		name   string
		mutate func(*signFixture)
		want   string
	}{
		{"缺 Ed25519 私钥", func(f *signFixture) { f.env["RELEASE_SIGNING_KEY_BASE64"] = "" }, "RELEASE_SIGNING_KEY_BASE64"},
		{"Ed25519 私钥不是 base64", func(f *signFixture) { f.env["RELEASE_SIGNING_KEY_BASE64"] = "!!!" }, "base64"},
		{"Ed25519 私钥不是 PKCS8", func(f *signFixture) {
			f.env["RELEASE_SIGNING_KEY_BASE64"] = base64.StdEncoding.EncodeToString([]byte("junk"))
		}, "PKCS8"},
		{"私钥不是 Ed25519", func(f *signFixture) {
			key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
			if err != nil {
				t.Fatalf("generate P-256 key: %v", err)
			}
			der, err := x509.MarshalPKCS8PrivateKey(key)
			if err != nil {
				t.Fatalf("marshal P-256 key: %v", err)
			}
			f.env["RELEASE_SIGNING_KEY_BASE64"] = base64.StdEncoding.EncodeToString(der)
		}, "Ed25519"},
		{"ML-DSA 公钥不配对", func(f *signFixture) {
			f.env["RELEASE_MLDSA_PUBLIC_KEY"] = base64.StdEncoding.EncodeToString(make([]byte, mldsa.MLDSA65().PublicKeySize()))
		}, "ML-DSA public key mismatch"},
		{"ML-DSA 种子长度不对", func(f *signFixture) {
			f.env["RELEASE_MLDSA_SEED"] = base64.StdEncoding.EncodeToString(make([]byte, 16))
		}, "32 bytes"},
		{"缺密钥编号", func(f *signFixture) { f.env["RELEASE_KEY_ID"] = "" }, "RELEASE_KEY_ID"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			f := newSignFixture(t)
			tc.mutate(f)
			output := filepath.Join(t.TempDir(), "releases.json")
			err := run(f.args(output), f.getenv(), f.now, &bytes.Buffer{})
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("应报含 %q 的错误，得到 %v", tc.want, err)
			}
			if _, statErr := os.Stat(output); !os.IsNotExist(statErr) {
				t.Fatal("失败时不应写出清单")
			}
		})
	}
}

func TestRunRejectsBadSequenceAndValidUntil(t *testing.T) {
	cases := []struct {
		name  string
		key   string
		value string
		want  string
	}{
		{"序号为空", "RELEASE_SEQUENCE", "", "RELEASE_SEQUENCE"},
		{"序号为零", "RELEASE_SEQUENCE", "0", "RELEASE_SEQUENCE"},
		{"序号为负", "RELEASE_SEQUENCE", "-3", "RELEASE_SEQUENCE"},
		{"序号不是整数", "RELEASE_SEQUENCE", "twelve", "RELEASE_SEQUENCE"},
		{"有效期为空", "RELEASE_VALID_UNTIL", "", "RELEASE_VALID_UNTIL"},
		{"有效期不是 RFC3339", "RELEASE_VALID_UNTIL", "2027-03-17", "RELEASE_VALID_UNTIL"},
		{"有效期已过", "RELEASE_VALID_UNTIL", "2026-12-16T00:00:00Z", "RELEASE_VALID_UNTIL"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			f := newSignFixture(t)
			f.env[tc.key] = tc.value
			output := filepath.Join(t.TempDir(), "releases.json")
			err := run(f.args(output), f.getenv(), f.now, &bytes.Buffer{})
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("应报含 %q 的错误，得到 %v", tc.want, err)
			}
		})
	}
}

func TestRunRejectsBadArguments(t *testing.T) {
	f := newSignFixture(t)
	output := filepath.Join(t.TempDir(), "releases.json")
	if err := run(f.args(output)[:5], f.getenv(), f.now, &bytes.Buffer{}); err == nil {
		t.Fatal("参数个数不对时应失败")
	}
	args := f.args(output)
	args[1] = "0"
	if err := run(args, f.getenv(), f.now, &bytes.Buffer{}); err == nil {
		t.Fatal("build 不是正整数时应失败")
	}
	args = f.args(output)
	args[3] = "not-base64"
	if err := run(args, f.getenv(), f.now, &bytes.Buffer{}); err == nil {
		t.Fatal("条目签名不是 base64 时应失败")
	}
}

func TestPublicSubcommandPrintsMLDSAPublicKey(t *testing.T) {
	f := newSignFixture(t)
	// public 只需要 ML-DSA 种子，不应要求 Ed25519 私钥与清单参数。
	f.env["RELEASE_SIGNING_KEY_BASE64"] = ""
	var out bytes.Buffer
	if err := run([]string{"public"}, f.getenv(), f.now, &out); err != nil {
		t.Fatalf("public: %v", err)
	}
	if strings.TrimSpace(out.String()) != f.env["RELEASE_MLDSA_PUBLIC_KEY"] {
		t.Fatalf("public 输出不对：%q", out.String())
	}
}

// TestPayloadDeterministicAcrossRuns 核对同一份输入两次签名生成的签名输入完全
// 相同：ML-DSA-65 签名带随机性，清单文件会不同，但被签的字节必须稳定。
func TestPayloadDeterministicAcrossRuns(t *testing.T) {
	f := newSignFixture(t)
	payloads := make([][]byte, 0, 3)
	for i := 0; i < 3; i++ {
		output := filepath.Join(t.TempDir(), "releases.json")
		if err := run(f.args(output), f.getenv(), f.now, &bytes.Buffer{}); err != nil {
			t.Fatalf("run %d: %v", i, err)
		}
		doc, err := release.ParseFile(output)
		if err != nil {
			t.Fatalf("parse %d: %v", i, err)
		}
		entryPayload := release.Payload(doc.Releases[0])
		manifestPayload, err := release.ManifestPayload(*doc.Manifest, doc.Releases)
		if err != nil {
			t.Fatalf("manifest payload %d: %v", i, err)
		}
		payloads = append(payloads, append(append([]byte{}, entryPayload...), manifestPayload...))
	}
	for i := 1; i < len(payloads); i++ {
		if !bytes.Equal(payloads[0], payloads[i]) {
			t.Fatalf("第 %d 次生成的签名输入与第一次不同", i+1)
		}
	}
}

func mustBase64(t *testing.T, s string) []byte {
	t.Helper()
	data, err := base64.StdEncoding.DecodeString(s)
	if err != nil {
		t.Fatalf("decode base64: %v", err)
	}
	return data
}
