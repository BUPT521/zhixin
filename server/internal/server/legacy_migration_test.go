package server

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"golang.org/x/crypto/argon2"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/testutil/pgtest"
)

// 本文件用真实 PostgreSQL 覆盖存量密码摘要的升级与截止行为，以及并发重设密码
// 时登录事务不覆盖新摘要。未设置 ZHIXIN_TEST_DATABASE_URL 时 pgtest 跳过。

// legacyArgon2idHash 按旧参数（m=19456,t=2,p=1）生成真实的 Argon2id 摘要，不用
// 占位字符串，确保升级路径真的校验并重算密码。
func legacyArgon2idHash(t *testing.T, password string) string {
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

// legacyHarness 是只为存量迁移用例搭的最小装配：真实 PostgreSQL、真实的认证
// 服务与处理器，发信走 harnessMailer 以便取回重设密码的验证码。
type legacyHarness struct {
	t    *testing.T
	srv  *httptest.Server
	sql  *pgtest.Fixture
	mail *harnessMailer
}

// newLegacyHarness 按环境变量装配处理器。env 里没给的限流默认关闭，用例之间互不
// 干扰；需要截止时间的用例自己传 ZHIXIN_LEGACY_PASSWORD_DEADLINE。
func newLegacyHarness(t *testing.T, env map[string]string) *legacyHarness {
	t.Helper()
	merged := map[string]string{
		"ZHIXIN_AUTH_RATE":              "0",
		"ZHIXIN_REFRESH_RATE":           "0",
		"ZHIXIN_UPLOAD_RATE":            "0",
		"ZHIXIN_CODE_RATE":              "0",
		"ZHIXIN_FEEDBACK_RATE":          "0",
		"ZHIXIN_TELEMETRY_RATE":         "0",
		"ZHIXIN_REGISTER_EMAIL_DOMAINS": "*",
	}
	for k, v := range env {
		merged[k] = v
	}
	cfg, err := config.Load(func(k string) string { return merged[k] })
	if err != nil {
		t.Fatalf("config.Load: %v", err)
	}
	f := pgtest.New(t)
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	stores, err := ProductionStores(t.Context(), cfg, f.DB, f.Objects, nil, log)
	if err != nil {
		t.Fatalf("ProductionStores: %v", err)
	}
	mail := &harnessMailer{}
	ctx, cancel := context.WithCancel(t.Context())
	handler, err := buildWithMailer(ctx, cfg, stores, log, false, mail)
	if err != nil {
		cancel()
		t.Fatalf("buildWithMailer: %v", err)
	}
	srv := httptest.NewServer(handler)
	t.Cleanup(func() {
		cancel()
		srv.Close()
	})
	return &legacyHarness{t: t, srv: srv, sql: &f, mail: mail}
}

// post 发一次 JSON 请求，失败时结束当前用例，返回状态码与解析后的响应体；204
// 等空响应返回 nil。
func (h *legacyHarness) post(path string, body any) (int, map[string]any) {
	h.t.Helper()
	status, out, err := h.postE(path, body)
	if err != nil {
		h.t.Fatalf("POST %s: %v", path, err)
	}
	return status, out
}

// postE 与 post 相同，但把错误返回给调用方；从 goroutine 里发请求时用它，避免在
// 非测试主协程调用 t.Fatalf。
func (h *legacyHarness) postE(path string, body any) (int, map[string]any, error) {
	data, err := json.Marshal(body)
	if err != nil {
		return 0, nil, err
	}
	resp, err := http.Post(h.srv.URL+path, "application/json", bytes.NewReader(data))
	if err != nil {
		return 0, nil, err
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(resp.Body)
	if err != nil {
		return 0, nil, err
	}
	var out map[string]any
	if len(bytes.TrimSpace(raw)) > 0 {
		if err := json.Unmarshal(raw, &out); err != nil {
			return 0, nil, err
		}
	}
	return resp.StatusCode, out, nil
}

// seedAccount 直接写入一条账号与已确认的邮箱登录方式，摘要用调用方给出的哈希。
func (h *legacyHarness) seedAccount(id, email, passwordHash string) {
	h.t.Helper()
	ctx := h.t.Context()
	if _, err := h.sql.SQL.Exec(ctx,
		`INSERT INTO app_user (id, password_hash) VALUES ($1, $2)`, id, passwordHash); err != nil {
		h.t.Fatalf("seed app_user: %v", err)
	}
	if _, err := h.sql.SQL.Exec(ctx,
		`INSERT INTO user_identity (id, user_id, kind, identifier, verified_at) VALUES ($1, $2, 'email', $3, now())`,
		id+"-email", id, email); err != nil {
		h.t.Fatalf("seed user_identity: %v", err)
	}
}

// passwordHash 读回账号当前的密码摘要。
func (h *legacyHarness) passwordHash(id string) string {
	h.t.Helper()
	var hash string
	if err := h.sql.SQL.QueryRow(h.t.Context(),
		`SELECT password_hash FROM app_user WHERE id = $1`, id).Scan(&hash); err != nil {
		h.t.Fatalf("read password_hash: %v", err)
	}
	return hash
}

// isCurrentParams 报告摘要是否使用现行 Argon2id 参数（64 MiB、三轮、四路并行）。
func isCurrentParams(hash string) bool {
	return strings.HasPrefix(hash, "$argon2id$v=19$m=65536,t=3,p=4$")
}

// TestLegacyPasswordLoginUpgrades 种子旧参数摘要，密码登录成功后摘要应升级为现行
// 参数、密码仍能校验通过，并且当前会话可用。
func TestLegacyPasswordLoginUpgrades(t *testing.T) {
	h := newLegacyHarness(t, nil)
	const (
		userID   = "u-legacy"
		email    = "legacy@example.com"
		password = "old-password-1"
	)
	h.seedAccount(userID, email, legacyArgon2idHash(t, password))

	code, body := h.post("/v1/auth/login", map[string]string{
		"identifier": email, "password": password, "device_name": "测试机",
	})
	if code != http.StatusOK {
		t.Fatalf("旧摘要登录应成功升级：%d %+v", code, body)
	}
	if _, ok := body["access_token"].(string); !ok {
		t.Fatalf("登录响应缺少访问令牌：%+v", body)
	}
	hash := h.passwordHash(userID)
	if auth.IsLegacyPasswordHash(hash) || !isCurrentParams(hash) {
		t.Fatalf("登录后摘要应升级为现行参数，得到 %q", hash)
	}
	if ok, err := auth.VerifyPassword(hash, password); err != nil || !ok {
		t.Fatalf("升级后的摘要应仍能校验原密码：ok=%v err=%v", ok, err)
	}
}

// TestLegacyPasswordDeadline 核对升级截止：过了截止时间，旧摘要的密码登录在密码
// 校验通过后返回 403 password_upgrade_required，摘要不变、不发会话；新参数摘要
// 的账号不受影响；截止时间未到时旧摘要照常升级。
func TestLegacyPasswordDeadline(t *testing.T) {
	deadline := time.Now().Add(-time.Hour).UTC().Format(time.RFC3339)
	h := newLegacyHarness(t, map[string]string{"ZHIXIN_LEGACY_PASSWORD_DEADLINE": deadline})

	const (
		userID   = "u-legacy"
		email    = "legacy@example.com"
		password = "old-password-1"
	)
	legacyHash := legacyArgon2idHash(t, password)
	h.seedAccount(userID, email, legacyHash)
	// 再种一个本来就用现行参数的账号，过截止时间之后它仍应能密码登录。
	freshHash, err := auth.HashPassword(password)
	if err != nil {
		t.Fatalf("hash: %v", err)
	}
	h.seedAccount("u-fresh", "fresh@example.com", freshHash)

	code, body := h.post("/v1/auth/login", map[string]string{
		"identifier": email, "password": password, "device_name": "测试机",
	})
	if code != http.StatusForbidden || body["code"] != "password_upgrade_required" {
		t.Fatalf("过截止时间后旧摘要登录应回 403 password_upgrade_required：%d %+v", code, body)
	}
	if _, ok := body["access_token"]; ok {
		t.Fatalf("过截止时间后不应发放会话：%+v", body)
	}
	if got := h.passwordHash(userID); got != legacyHash {
		t.Fatalf("过截止时间后不应改写摘要：%q", got)
	}
	// 密码错误仍按凭据错误处理，不暴露摘要是否过期。
	code, body = h.post("/v1/auth/login", map[string]string{
		"identifier": email, "password": "wrong-password-1",
	})
	if code != http.StatusUnauthorized || body["code"] != "invalid_credentials" {
		t.Fatalf("错密码应回 401 invalid_credentials：%d %+v", code, body)
	}
	// 现行参数的账号不受截止时间影响。
	code, body = h.post("/v1/auth/login", map[string]string{
		"identifier": "fresh@example.com", "password": password,
	})
	if code != http.StatusOK {
		t.Fatalf("现行参数的账号应能登录：%d %+v", code, body)
	}
}

// TestLegacyPasswordBeforeDeadlineUpgrades 核对截止时间未到时旧摘要仍按原流程
// 升级并发放会话。
func TestLegacyPasswordBeforeDeadlineUpgrades(t *testing.T) {
	deadline := time.Now().Add(time.Hour).UTC().Format(time.RFC3339)
	h := newLegacyHarness(t, map[string]string{"ZHIXIN_LEGACY_PASSWORD_DEADLINE": deadline})

	const (
		userID   = "u-legacy"
		email    = "legacy@example.com"
		password = "old-password-1"
	)
	h.seedAccount(userID, email, legacyArgon2idHash(t, password))
	code, body := h.post("/v1/auth/login", map[string]string{
		"identifier": email, "password": password,
	})
	if code != http.StatusOK {
		t.Fatalf("截止时间未到时应正常登录并升级：%d %+v", code, body)
	}
	if got := h.passwordHash(userID); !isCurrentParams(got) {
		t.Fatalf("截止时间未到时登录应升级摘要，得到 %q", got)
	}
}

// waitForLockedStatement 等到库里出现至少 n 条正在等待锁、且文本匹配 pattern 的
// 语句。并发的重设与登录各自会停在 app_user 的行锁上，等它们都到齐再放锁，才能
// 确定地复现“重设先提交、登录后核对旧摘要”的顺序。
func waitForLockedStatement(t *testing.T, h *legacyHarness, n int, pattern string) {
	t.Helper()
	deadline := time.Now().Add(20 * time.Second)
	for {
		var waiting int
		err := h.sql.SQL.QueryRow(t.Context(), `
SELECT count(*) FROM pg_stat_activity
WHERE datname = current_database()
  AND state = 'active'
  AND wait_event_type = 'Lock'
  AND query ILIKE $1`, pattern).Scan(&waiting)
		if err != nil {
			t.Fatalf("查询等待锁的语句失败：%v", err)
		}
		if waiting >= n {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("等待 %d 条匹配 %q 的语句停在行锁上超时，当前 %d 条", n, pattern, waiting)
		}
		time.Sleep(25 * time.Millisecond)
	}
}

// TestConcurrentPasswordResetKeepsNewHash 复现登录升级与重设密码并发：先让重设密码
// 的更新停在账号行锁上，再让旧摘要登录停在同一个行锁上，放锁之后重设先提交、登录
// 随后发现摘要已变而按凭据错误结束，绝不能把新摘要覆盖回旧密码的升级结果。
func TestConcurrentPasswordResetKeepsNewHash(t *testing.T) {
	h := newLegacyHarness(t, nil)
	const (
		userID  = "u-legacy"
		email   = "legacy@example.com"
		oldPass = "old-password-1"
		newPass = "new-password-2"
	)
	h.seedAccount(userID, email, legacyArgon2idHash(t, oldPass))

	// 先走找回密码发一枚验证码，再从 harnessMailer 取回。
	code, body := h.post("/v1/auth/password/forgot", map[string]string{"identifier": email})
	if code != http.StatusNoContent {
		t.Fatalf("发送重设验证码：%d %+v", code, body)
	}
	resetCode := h.mail.codeFor(t, email)

	// 用一条独立事务锁住账号行，让重设与登录都排在它后面。
	tx, err := h.sql.SQL.Begin(t.Context())
	if err != nil {
		t.Fatalf("begin lock tx: %v", err)
	}
	defer func() { _ = tx.Rollback(context.Background()) }()
	var held string
	if err := tx.QueryRow(t.Context(),
		`SELECT password_hash FROM app_user WHERE id = $1 FOR UPDATE`, userID).Scan(&held); err != nil {
		t.Fatalf("lock app_user: %v", err)
	}

	type result struct {
		status int
		body   map[string]any
	}
	resetDone := make(chan result, 1)
	go func() {
		status, body, err := h.postE("/v1/auth/password/reset", map[string]string{
			"identifier": email, "code": resetCode, "new_password": newPass,
		})
		if err != nil {
			t.Errorf("并发重设密码请求失败：%v", err)
		}
		resetDone <- result{status: status, body: body}
	}()
	// 重设密码的事务阻塞在 UPDATE app_user 上。
	waitForLockedStatement(t, h, 1, "%UPDATE app_user%")

	loginDone := make(chan result, 1)
	go func() {
		status, body, err := h.postE("/v1/auth/login", map[string]string{
			"identifier": email, "password": oldPass, "device_name": "测试机",
		})
		if err != nil {
			t.Errorf("并发登录请求失败：%v", err)
		}
		loginDone <- result{status: status, body: body}
	}()
	// 密码登录的事务阻塞在锁定账号行、核对摘要的步骤上。
	waitForLockedStatement(t, h, 1, "%app_user%FOR NO KEY UPDATE%")

	// 放锁：按等待顺序，重设先提交，登录的摘要核对随后看到新摘要。
	if err := tx.Rollback(t.Context()); err != nil {
		t.Fatalf("release lock: %v", err)
	}
	reset := <-resetDone
	login := <-loginDone
	if reset.status != http.StatusNoContent {
		t.Fatalf("并发重设密码应成功：%d %+v", reset.status, reset.body)
	}
	if login.status != http.StatusUnauthorized || login.body["code"] != "invalid_credentials" {
		t.Fatalf("摘要已被重设时这一次登录应按凭据错误结束：%d %+v", login.status, login.body)
	}

	final := h.passwordHash(userID)
	if auth.IsLegacyPasswordHash(final) || !isCurrentParams(final) {
		t.Fatalf("最终摘要应为现行参数：%q", final)
	}
	if ok, err := auth.VerifyPassword(final, newPass); err != nil || !ok {
		t.Fatalf("最终摘要应校验新密码：ok=%v err=%v", ok, err)
	}
	if ok, err := auth.VerifyPassword(final, oldPass); err != nil || ok {
		t.Fatalf("新摘要不应还能校验旧密码：ok=%v err=%v", ok, err)
	}
}
