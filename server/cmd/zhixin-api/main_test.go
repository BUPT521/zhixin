package main

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"log/slog"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"golang.org/x/crypto/argon2"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/testutil/pgtest"
)

// 本文件用真实 PostgreSQL 覆盖 legacy-report 与 reencrypt-provider-keys 的统计、
// 条件更新与写后核对。未设置 ZHIXIN_TEST_DATABASE_URL 时 pgtest 跳过。

// testKey 生成一把确定的 32 字节主密钥，避免测试随机值难以复现。
func testKey(fill byte) []byte {
	key := make([]byte, 32)
	for i := range key {
		key[i] = fill + byte(i)
	}
	return key
}

// legacyHash 用旧参数生成真实的 Argon2id 摘要。
func legacyHash(t *testing.T, password string) string {
	t.Helper()
	salt := make([]byte, 16)
	if _, err := rand.Read(salt); err != nil {
		t.Fatalf("salt: %v", err)
	}
	key := argon2.IDKey([]byte(password), salt, 2, 19456, 1, 32)
	return "$argon2id$v=19$m=19456,t=2,p=1$" +
		base64.RawStdEncoding.EncodeToString(salt) + "$" +
		base64.RawStdEncoding.EncodeToString(key)
}

// legacyV1Seal 按 v1 格式（AES-256-GCM，显式 nonce，主密钥不派生）封装密文，
// 与 config/secretbox.go 的读取格式一致；测试从外部构造旧密文只能按这个格式来。
func legacyV1Seal(t *testing.T, key []byte, plaintext, aad string) string {
	t.Helper()
	block, err := aes.NewCipher(key)
	if err != nil {
		t.Fatalf("aes: %v", err)
	}
	aead, err := cipher.NewGCM(block)
	if err != nil {
		t.Fatalf("gcm: %v", err)
	}
	nonce := make([]byte, aead.NonceSize())
	if _, err := rand.Read(nonce); err != nil {
		t.Fatalf("nonce: %v", err)
	}
	return "v1:" + base64.StdEncoding.EncodeToString(aead.Seal(nonce, nonce, []byte(plaintext), []byte(aad)))
}

// putProvider 写入一个来源，返回它所在行的 id 与附加数据。
func putProvider(t *testing.T, f pgtest.Fixture, id, baseURL, sealed string) {
	t.Helper()
	if _, err := f.SQL.Exec(t.Context(),
		`INSERT INTO llm_provider (id, base_url, api_key_sealed, key_hint) VALUES ($1, $2, $3, '0000')`,
		id, baseURL, sealed); err != nil {
		t.Fatalf("insert provider %s: %v", id, err)
	}
}

// sealedOf 读回来源当前的密文。
func sealedOf(t *testing.T, f pgtest.Fixture, id string) string {
	t.Helper()
	var sealed string
	if err := f.SQL.QueryRow(t.Context(),
		`SELECT api_key_sealed FROM llm_provider WHERE id = $1`, id).Scan(&sealed); err != nil {
		t.Fatalf("read provider %s: %v", id, err)
	}
	return sealed
}

// TestLegacyReportCounts 核对统计口径：密码摘要按旧/新参数计数，来源密钥按 v1、
// v2、无法识别与空串计数，截止时间与上一把密钥配置一并输出。
func TestLegacyReportCounts(t *testing.T) {
	f := pgtest.New(t)
	if _, err := f.SQL.Exec(t.Context(),
		`INSERT INTO app_user (id, password_hash) VALUES ('u1', $1), ('u2', $2), ('u3', $3)`,
		legacyHash(t, "password1"), legacyHash(t, "password2"), mustHash(t, "password3")); err != nil {
		t.Fatalf("seed users: %v", err)
	}
	putProvider(t, f, "p-v1", "https://a.test", "v1:AAAA")
	putProvider(t, f, "p-v2", "https://b.test", "v2:BBBB")
	putProvider(t, f, "p-odd", "https://c.test", "legacy-unprefixed")
	putProvider(t, f, "p-empty", "https://d.test", "")

	deadline := time.Date(2027, 1, 1, 0, 0, 0, 0, time.UTC)
	cfg := config.Config{
		SecretKey:              testKey(1),
		SecretKeyPrevious:      testKey(2),
		LegacyPasswordDeadline: deadline,
	}
	var buf bytes.Buffer
	if err := reportLegacy(t.Context(), f.DB, cfg, &buf); err != nil {
		t.Fatalf("reportLegacy: %v", err)
	}
	var report legacyReport
	if err := json.Unmarshal(buf.Bytes(), &report); err != nil {
		t.Fatalf("decode report: %v (%s)", err, buf.String())
	}
	if report.PasswordHashes != (passwordHashReport{Legacy: 2, Current: 1, Total: 3}) {
		t.Fatalf("密码摘要统计不对：%+v", report.PasswordHashes)
	}
	if report.ProviderKeys != (providerKeyReport{V1: 1, V2: 1, Other: 1, Empty: 1, Total: 4}) {
		t.Fatalf("来源密钥统计不对：%+v", report.ProviderKeys)
	}
	if report.LegacyPasswordDeadline == nil || *report.LegacyPasswordDeadline != "2027-01-01T00:00:00Z" {
		t.Fatalf("截止时间输出不对：%+v", report.LegacyPasswordDeadline)
	}
	if !report.PreviousSecretKeyConfigured {
		t.Fatal("配置了上一把密钥时应输出 true")
	}

	// 不设截止时间、没有上一把密钥时输出 null 与 false。
	cfg.LegacyPasswordDeadline = time.Time{}
	cfg.SecretKeyPrevious = nil
	buf.Reset()
	if err := reportLegacy(t.Context(), f.DB, cfg, &buf); err != nil {
		t.Fatalf("reportLegacy: %v", err)
	}
	if err := json.Unmarshal(buf.Bytes(), &report); err != nil {
		t.Fatalf("decode report: %v", err)
	}
	if report.LegacyPasswordDeadline != nil || report.PreviousSecretKeyConfigured {
		t.Fatalf("未配置时应输出 null 与 false：%+v %v", report.LegacyPasswordDeadline, report.PreviousSecretKeyConfigured)
	}
}

func mustHash(t *testing.T, password string) string {
	t.Helper()
	hash, err := auth.HashPassword(password)
	if err != nil {
		t.Fatalf("hash: %v", err)
	}
	return hash
}

// TestReencryptProviderKeys 核对重加密：v1 与上一把密钥写出的 v2 都用当前密钥
// 重写为 v2，当前密钥的 v2 与空 key 保持不动，写后能用当前密钥解开同一份明文。
func TestReencryptProviderKeys(t *testing.T) {
	f := pgtest.New(t)
	oldKey, newKey := testKey(1), testKey(2)
	oldBox, err := config.New(oldKey)
	if err != nil {
		t.Fatalf("old box: %v", err)
	}
	newBox, err := config.New(newKey)
	if err != nil {
		t.Fatalf("new box: %v", err)
	}

	const (
		baseV1    = "https://v1.test"
		baseOldV2 = "https://old-v2.test"
		baseNew   = "https://new.test"
		baseEmpty = "https://empty.test"
	)
	oldV2, err := oldBox.Seal("sk-old-v2", llmproxy.KeyAAD("p-old-v2", baseOldV2))
	if err != nil {
		t.Fatalf("seal old v2: %v", err)
	}
	currentV2, err := newBox.Seal("sk-current", llmproxy.KeyAAD("p-new", baseNew))
	if err != nil {
		t.Fatalf("seal current v2: %v", err)
	}
	putProvider(t, f, "p-v1", baseV1, legacyV1Seal(t, oldKey, "sk-v1", llmproxy.KeyAAD("p-v1", baseV1)))
	putProvider(t, f, "p-old-v2", baseOldV2, oldV2)
	putProvider(t, f, "p-new", baseNew, currentV2)
	putProvider(t, f, "p-empty", baseEmpty, "")
	const setting = "service_overrides_v1"
	oldSettings, err := oldBox.Seal("{}", setting)
	if err != nil {
		t.Fatal(err)
	}
	if err = f.DB.SetSetting(t.Context(), setting, oldSettings); err != nil {
		t.Fatal(err)
	}

	cfg := config.Config{SecretKey: newKey, SecretKeyPrevious: oldKey}
	var buf bytes.Buffer
	if err := reencryptProviderKeys(t.Context(), f.DB, cfg, &buf); err != nil {
		t.Fatalf("reencryptProviderKeys: %v", err)
	}
	raw, ok, err := f.DB.GetSetting(t.Context(), setting)
	if err != nil || !ok {
		t.Fatal("missing settings", err)
	}
	if plain, err := newBox.Open(raw, setting); err != nil || plain != "{}" {
		t.Fatal("service settings rotation failed", err)
	}
	var report reencryptReport
	if err := json.Unmarshal(buf.Bytes(), &report); err != nil {
		t.Fatalf("decode report: %v (%s)", err, buf.String())
	}
	want := reencryptReport{Scanned: 4, Reencrypted: 2, AlreadyCurrent: 1, Empty: 1}
	if report.Failed != 0 || report.Scanned != want.Scanned || report.Reencrypted != want.Reencrypted ||
		report.AlreadyCurrent != want.AlreadyCurrent || report.Empty != want.Empty {
		t.Fatalf("重加密统计不对：%+v", report)
	}

	for _, c := range []struct {
		id, base, want string
	}{
		{"p-v1", baseV1, "sk-v1"},
		{"p-old-v2", baseOldV2, "sk-old-v2"},
		{"p-new", baseNew, "sk-current"},
	} {
		sealed := sealedOf(t, f, c.id)
		if !strings.HasPrefix(sealed, "v2:") {
			t.Fatalf("%s 应保存为 v2 密文：%q", c.id, sealed)
		}
		got, err := newBox.Open(sealed, llmproxy.KeyAAD(c.id, c.base))
		if err != nil || got != c.want {
			t.Fatalf("%s 用当前密钥应能解开原明文：%q %v", c.id, got, err)
		}
	}
	if got := sealedOf(t, f, "p-new"); got != currentV2 {
		t.Fatalf("已经是当前密钥的 v2 密文不应被重写")
	}
	if got := sealedOf(t, f, "p-empty"); got != "" {
		t.Fatalf("没有 key 的来源应保持空：%q", got)
	}

	// 再跑一次：不再有需要重加密的行，全部是当前密文或空。
	buf.Reset()
	if err := reencryptProviderKeys(t.Context(), f.DB, cfg, &buf); err != nil {
		t.Fatalf("second run: %v", err)
	}
	if err := json.Unmarshal(buf.Bytes(), &report); err != nil {
		t.Fatalf("decode report: %v", err)
	}
	if report.Reencrypted != 0 || report.AlreadyCurrent != 3 || report.Empty != 1 || report.Failed != 0 {
		t.Fatalf("第二次运行统计不对：%+v", report)
	}
}

// TestReencryptProviderKeysFailsWithoutCurrentKey 核对未配置当前主密钥时拒绝执行，
// 不改写任何行。
func TestReencryptProviderKeysFailsWithoutCurrentKey(t *testing.T) {
	f := pgtest.New(t)
	var buf bytes.Buffer
	err := reencryptProviderKeys(t.Context(), f.DB, config.Config{}, &buf)
	if err == nil || !strings.Contains(err.Error(), "ZHIXIN_SECRET_KEY") {
		t.Fatalf("缺少当前密钥应报错，得到 %v", err)
	}
}

// TestReencryptProviderKeysReportsUndecryptable 核对解不开的来源：继续处理其余
// 来源并把失败写进统计，最后返回错误；失败的密文不被替换。
func TestReencryptProviderKeysReportsUndecryptable(t *testing.T) {
	f := pgtest.New(t)
	oldKey, newKey := testKey(1), testKey(2)
	strangerBox, err := config.New(testKey(9))
	if err != nil {
		t.Fatalf("stranger box: %v", err)
	}
	const baseBad = "https://bad.test"
	badSealed, err := strangerBox.Seal("sk-unknown", llmproxy.KeyAAD("p-bad", baseBad))
	if err != nil {
		t.Fatalf("seal bad: %v", err)
	}
	putProvider(t, f, "p-bad", baseBad, badSealed)
	const baseGood = "https://good.test"
	putProvider(t, f, "p-good", baseGood, legacyV1Seal(t, oldKey, "sk-good", llmproxy.KeyAAD("p-good", baseGood)))

	cfg := config.Config{SecretKey: newKey, SecretKeyPrevious: oldKey}
	var buf bytes.Buffer
	err = reencryptProviderKeys(t.Context(), f.DB, cfg, &buf)
	if err == nil || !strings.Contains(err.Error(), "1 of 2") {
		t.Fatalf("有失败来源时应返回错误，得到 %v", err)
	}
	var report reencryptReport
	if err := json.Unmarshal(buf.Bytes(), &report); err != nil {
		t.Fatalf("decode report: %v (%s)", err, buf.String())
	}
	if report.Scanned != 2 || report.Reencrypted != 1 || report.Failed != 1 ||
		len(report.Failures) != 1 || !strings.Contains(report.Failures[0], "p-bad") {
		t.Fatalf("失败统计不对：%+v", report)
	}
	if strings.Contains(buf.String(), "sk-unknown") || strings.Contains(buf.String(), "sk-good") {
		t.Fatalf("统计里不应出现明文：%s", buf.String())
	}
	if got := sealedOf(t, f, "p-bad"); got != badSealed {
		t.Fatalf("解不开的密文不应被改写")
	}
	newBox, _ := config.New(newKey)
	got, err := newBox.Open(sealedOf(t, f, "p-good"), llmproxy.KeyAAD("p-good", baseGood))
	if err != nil || got != "sk-good" {
		t.Fatalf("其余来源应已完成重加密：%q %v", got, err)
	}
}

// TestCommandsRequireDatabase 核对所有子命令在缺数据库连接串时都直接报错，未知
// 子命令报用法，不会进入配置加载或连接数据库。
func TestCommandsRequireDatabase(t *testing.T) {
	t.Setenv("ZHIXIN_DATABASE_URL", "")
	for _, args := range [][]string{
		nil, {"configure-models"}, {"migrate"}, {"legacy-report"}, {"reencrypt-provider-keys"},
	} {
		if err := run(slog.Default(), args); err == nil || err.Error() != "ZHIXIN_DATABASE_URL is required" {
			t.Fatalf("run(%v): %v", args, err)
		}
	}
	if err := run(slog.Default(), []string{"unknown"}); err == nil || !strings.Contains(err.Error(), "usage:") {
		t.Fatalf("未知子命令应报用法：%v", err)
	}
}

func TestWaitShutdownWaitsForAuxGoroutines(t *testing.T) {
	var finished atomic.Bool
	var auxWG sync.WaitGroup
	auxWG.Add(1)
	go func() {
		defer auxWG.Done()
		time.Sleep(30 * time.Millisecond)
		finished.Store(true)
	}()
	waitShutdown(nil, &auxWG, time.Second, slog.Default())
	if !finished.Load() {
		t.Fatal("waitShutdown returned before auxiliary goroutine exited")
	}
}
