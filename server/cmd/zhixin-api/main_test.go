package main

import (
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"log/slog"
	"strings"
	"testing"
	"time"

	"golang.org/x/crypto/argon2"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/testutil/pgtest"
)

// 本文件用真实 PostgreSQL 覆盖 legacy-report 的统计口径。未设置
// ZHIXIN_TEST_DATABASE_URL 时 pgtest 跳过。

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

// mustHash 用现行参数生成一个密码摘要。
func mustHash(t *testing.T, password string) string {
	t.Helper()
	hash, err := auth.HashPassword(password)
	if err != nil {
		t.Fatalf("hash: %v", err)
	}
	return hash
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

// TestLegacyReportCounts 核对统计口径：密码摘要按旧/新参数计数，来源密钥按 v1、
// v2、无法识别与空串计数，截止时间一并输出。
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

	cfg := config.Config{LegacyPasswordDeadline: time.Date(2027, 1, 1, 0, 0, 0, 0, time.UTC)}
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

	// 不设截止时间时输出 null。
	cfg.LegacyPasswordDeadline = time.Time{}
	buf.Reset()
	if err := reportLegacy(t.Context(), f.DB, cfg, &buf); err != nil {
		t.Fatalf("reportLegacy: %v", err)
	}
	if err := json.Unmarshal(buf.Bytes(), &report); err != nil {
		t.Fatalf("decode report: %v", err)
	}
	if report.LegacyPasswordDeadline != nil {
		t.Fatalf("未配置截止时间时应输出 null：%+v", report.LegacyPasswordDeadline)
	}
}

// TestCommandsRequireDatabase 核对所有子命令在缺数据库连接串时都直接报错，未知
// 子命令报用法，不会进入配置加载或连接数据库。
func TestCommandsRequireDatabase(t *testing.T) {
	t.Setenv("ZHIXIN_DATABASE_URL", "")
	for _, args := range [][]string{
		nil, {"configure-models"}, {"migrate"}, {"legacy-report"},
	} {
		if err := run(slog.Default(), args); err == nil || err.Error() != "ZHIXIN_DATABASE_URL is required" {
			t.Fatalf("run(%v): %v", args, err)
		}
	}
	if err := run(slog.Default(), []string{"unknown"}); err == nil || !strings.Contains(err.Error(), "usage:") {
		t.Fatalf("未知子命令应报用法：%v", err)
	}
}
