package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/BUPT521/zhixin/server/internal/llmproxy"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/store/pg"
)

// newSchemaDSN 在 ZHIXIN_TEST_DATABASE_URL 指向的库里创建独立 schema，返回带
// search_path 的连接串与直连池，结束时删除整个 schema。
func newSchemaDSN(t *testing.T, applySchema bool) (string, *pgxpool.Pool) {
	t.Helper()
	raw := strings.TrimSpace(os.Getenv("ZHIXIN_TEST_DATABASE_URL"))
	if raw == "" {
		t.Skip("未设置 ZHIXIN_TEST_DATABASE_URL，跳过 PostgreSQL 业务测试")
	}
	u, err := url.Parse(raw)
	if err != nil || (u.Scheme != "postgres" && u.Scheme != "postgresql") {
		t.Fatal("ZHIXIN_TEST_DATABASE_URL 必须是 PostgreSQL URL")
	}
	schema := "test_" + strings.ToLower(rand.Text())
	q := u.Query()
	q.Set("search_path", schema)
	u.RawQuery = q.Encode()
	dsn := u.String()

	pool, err := pgxpool.New(t.Context(), dsn)
	if err != nil {
		t.Fatalf("connect test db: %v", err)
	}
	t.Cleanup(pool.Close)
	if _, err := pool.Exec(t.Context(), "CREATE SCHEMA "+schema); err != nil {
		t.Fatalf("create schema: %v", err)
	}
	t.Cleanup(func() {
		if _, err := pool.Exec(context.Background(), "DROP SCHEMA "+schema+" CASCADE"); err != nil {
			t.Error(err)
		}
	})
	if applySchema {
		store, err := pg.Open(t.Context(), dsn, pg.Options{Objects: objectstore.NewMemory(), MaxConns: 4})
		if err != nil {
			t.Fatalf("pg.Open: %v", err)
		}
		if err := store.ApplySchema(t.Context()); err != nil {
			store.Close()
			t.Fatalf("ApplySchema: %v", err)
		}
		store.Close()
	}
	return dsn, pool
}

// busyAddr 占住一个回环端口并在用例结束时释放，使 srv.ListenAndServe 立即失败。
func busyAddr(t *testing.T) string {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen busy port: %v", err)
	}
	t.Cleanup(func() { _ = ln.Close() })
	return ln.Addr().String()
}

// captureStdout 临时替换 os.Stdout，返回调用 fn 期间写出的全部字节。
func captureStdout(t *testing.T, fn func() error) ([]byte, error) {
	t.Helper()
	orig := os.Stdout
	r, w, err := os.Pipe()
	if err != nil {
		t.Fatalf("os.Pipe: %v", err)
	}
	os.Stdout = w
	defer func() { os.Stdout = orig }()

	fnErr := fn()
	if err := w.Close(); err != nil {
		t.Fatalf("close pipe writer: %v", err)
	}
	data, err := io.ReadAll(r)
	if err != nil {
		t.Fatalf("read pipe: %v", err)
	}
	if err := r.Close(); err != nil {
		t.Fatalf("close pipe reader: %v", err)
	}
	return data, fnErr
}

// TestRunConfigAndObjectStoreFailures 覆盖 run 在配置校验与打开对象存储时的早退路径。
func TestRunConfigAndObjectStoreFailures(t *testing.T) {
	t.Run("配置校验失败", func(t *testing.T) {
		setProductionEnv(t, "not-a-url")
		t.Setenv("ZHIXIN_RELEASE_FILE", filepath.Join(t.TempDir(), "release.json"))
		t.Setenv("ZHIXIN_RELEASE_TRUST_FILE", "")
		t.Setenv("ZHIXIN_RELEASE_STATE_FILE", "")
		err := run(quietLog(), nil)
		if err == nil || !strings.Contains(err.Error(), "ZHIXIN_RELEASE_TRUST_FILE") {
			t.Fatalf("主服务缺少发布清单信任文件时应报错，得到 %v", err)
		}
	})

	t.Run("对象存储打开失败", func(t *testing.T) {
		setProductionEnv(t, "not-a-url")
		notDir := filepath.Join(t.TempDir(), "blob-file")
		if err := os.WriteFile(notDir, []byte("x"), 0o600); err != nil {
			t.Fatalf("write file: %v", err)
		}
		t.Setenv("ZHIXIN_BLOB_DIR", notDir)
		err := run(quietLog(), nil)
		if err == nil {
			t.Fatal("ZHIXIN_BLOB_DIR 指向普通文件时应报错")
		}
	})
}

// TestRunMigrationAndLegacyCommands 覆盖 migrate、legacy-report 与
// reencrypt-provider-keys 三个子命令连接真实 PostgreSQL 后的主要分支。
func TestRunMigrationAndLegacyCommands(t *testing.T) {
	oldKey, newKey := testKey(11), testKey(12)
	oldKeyB64 := base64.StdEncoding.EncodeToString(oldKey)
	newKeyB64 := base64.StdEncoding.EncodeToString(newKey)

	t.Run("migrate空库拒绝", func(t *testing.T) {
		dsn, _ := newSchemaDSN(t, false)
		setProductionEnv(t, dsn)
		err := run(quietLog(), []string{"migrate"})
		if err == nil {
			t.Fatal("空库执行 migrate 应拒绝")
		}
	})

	t.Run("migrate已建表通过", func(t *testing.T) {
		dsn, _ := newSchemaDSN(t, true)
		setProductionEnv(t, dsn)
		var logBuf bytes.Buffer
		log := newJSONLogger(&logBuf)
		if err := run(log, []string{"migrate"}); err != nil {
			t.Fatalf("migrate 应通过：%v", err)
		}
		if !strings.Contains(logBuf.String(), "database migration check passed") {
			t.Fatalf("migrate 成功后应输出通过日志，得到 %s", logBuf.String())
		}
	})

	t.Run("migrate结构核对失败", func(t *testing.T) {
		dsn, pool := newSchemaDSN(t, true)
		if _, err := pool.Exec(t.Context(), `ALTER TABLE app_user DROP COLUMN password_hash`); err != nil {
			t.Fatalf("drop column: %v", err)
		}
		setProductionEnv(t, dsn)
		err := run(quietLog(), []string{"migrate"})
		if err == nil {
			t.Fatal("结构不一致时 migrate 核对应报错")
		}
	})

	t.Run("legacy-report输出统计JSON", func(t *testing.T) {
		dsn, pool := newSchemaDSN(t, true)
		if _, err := pool.Exec(t.Context(),
			`INSERT INTO app_user (id, password_hash) VALUES ('u1', $1)`, legacyHash(t, "pw")); err != nil {
			t.Fatalf("seed user: %v", err)
		}
		if _, err := pool.Exec(t.Context(),
			`INSERT INTO llm_provider (id, base_url, api_key_sealed, key_hint) VALUES ('p1', 'https://a.test', 'v1:AAAA', '0000')`); err != nil {
			t.Fatalf("seed provider: %v", err)
		}
		setProductionEnv(t, dsn)
		out, err := captureStdout(t, func() error {
			return run(quietLog(), []string{"legacy-report"})
		})
		if err != nil {
			t.Fatalf("legacy-report 失败：%v", err)
		}
		var report legacyReport
		if err := json.Unmarshal(out, &report); err != nil {
			t.Fatalf("decode legacy-report: %v (%s)", err, out)
		}
		if report.PasswordHashes.Legacy != 1 || report.ProviderKeys.V1 != 1 {
			t.Fatalf("统计结果不对：%+v", report)
		}
	})

	t.Run("reencrypt-provider-keys缺少主密钥", func(t *testing.T) {
		dsn, _ := newSchemaDSN(t, true)
		setProductionEnv(t, dsn)
		t.Setenv("ZHIXIN_SECRET_KEY", "")
		err := run(quietLog(), []string{"reencrypt-provider-keys"})
		if err == nil || !strings.Contains(err.Error(), "ZHIXIN_SECRET_KEY") {
			t.Fatalf("缺少主密钥应报错，得到 %v", err)
		}
	})

	t.Run("reencrypt-provider-keys重加密成功", func(t *testing.T) {
		dsn, pool := newSchemaDSN(t, true)
		const baseURL = "https://reenc.test"
		sealed := legacyV1Seal(t, oldKey, "sk-old", llmproxy.KeyAAD("p1", baseURL))
		if _, err := pool.Exec(t.Context(),
			`INSERT INTO llm_provider (id, base_url, api_key_sealed, key_hint) VALUES ('p1', $1, $2, '0000')`,
			baseURL, sealed); err != nil {
			t.Fatalf("seed provider: %v", err)
		}
		setProductionEnv(t, dsn)
		t.Setenv("ZHIXIN_SECRET_KEY", newKeyB64)
		t.Setenv("ZHIXIN_SECRET_KEY_PREVIOUS", oldKeyB64)
		out, err := captureStdout(t, func() error {
			return run(quietLog(), []string{"reencrypt-provider-keys"})
		})
		if err != nil {
			t.Fatalf("reencrypt-provider-keys 失败：%v", err)
		}
		var report reencryptReport
		if err := json.Unmarshal(out, &report); err != nil {
			t.Fatalf("decode reencrypt report: %v (%s)", err, out)
		}
		if report.Scanned != 1 || report.Reencrypted != 1 || report.Failed != 0 {
			t.Fatalf("重加密统计不对：%+v", report)
		}
	})
}

// seedUsableModel 写入一个可用的聊天模型、来源与路由，使 BuildManaged 通过目录检查。
func seedUsableModel(t *testing.T, pool *pgxpool.Pool) {
	t.Helper()
	if _, err := pool.Exec(t.Context(), `
		INSERT INTO llm_provider (id, base_url, api_key_sealed, key_hint, enabled)
		VALUES ('p1', 'https://llm.example.test/v1', '', '', true);
		INSERT INTO llm_model (name, kind, enabled) VALUES ('chat-default', 'chat', true);
		INSERT INTO llm_route (model, provider_id, upstream_model, position, input_price, cached_input_price, output_price)
		VALUES ('chat-default', 'p1', 'gpt-test', 0, 0, 0, 0);
	`); err != nil {
		t.Fatalf("seed model catalog: %v", err)
	}
}

// setSMTPEnv 设置回环明文 SMTP 占位配置，满足 BuildManaged 启动检查。
func setSMTPEnv(t *testing.T) {
	t.Helper()
	t.Setenv("ZHIXIN_SMTP_ADDR", "127.0.0.1:25")
	t.Setenv("ZHIXIN_SMTP_FROM", "test@example.test")
	t.Setenv("ZHIXIN_SMTP_TLS", "none")
}

// TestRunServerAndSetupStartup 覆盖 configure-models 与主服务在连接数据库之后的
// 建库、迁移、结构核对、内部监听与端口占用失败路径。
func TestRunServerAndSetupStartup(t *testing.T) {
	secretKey := base64.StdEncoding.EncodeToString(testKey(21))

	t.Run("主服务空库未开启ApplySchema拒绝启动", func(t *testing.T) {
		dsn, _ := newSchemaDSN(t, false)
		setProductionEnv(t, dsn)
		t.Setenv("ZHIXIN_APPLY_SCHEMA", "0")
		err := run(quietLog(), nil)
		if err == nil {
			t.Fatal("空库未开启 ApplySchema 时主服务应拒绝启动")
		}
	})

	t.Run("主服务结构核对失败拒绝启动", func(t *testing.T) {
		dsn, pool := newSchemaDSN(t, true)
		if _, err := pool.Exec(t.Context(), `ALTER TABLE app_user DROP COLUMN password_hash`); err != nil {
			t.Fatalf("drop column: %v", err)
		}
		setProductionEnv(t, dsn)
		t.Setenv("ZHIXIN_APPLY_SCHEMA", "0")
		err := run(quietLog(), nil)
		if err == nil {
			t.Fatal("结构不一致时主服务应拒绝启动")
		}
	})

	t.Run("后台装配ApplySchema建库并命中监听失败", func(t *testing.T) {
		dsn, _ := newSchemaDSN(t, false)
		setProductionEnv(t, dsn)
		t.Setenv("ZHIXIN_APPLY_SCHEMA", "1")
		t.Setenv("ZHIXIN_ADMIN_TOKEN", "admin-token-0123456789abcdef0123456789")
		t.Setenv("ZHIXIN_SECRET_KEY", secretKey)
		t.Setenv("ZHIXIN_ADDR", busyAddr(t))
		err := run(quietLog(), []string{"configure-models"})
		var opErr *net.OpError
		if !errors.As(err, &opErr) || opErr.Op != "listen" {
			t.Fatalf("端口被占用时 configure-models 应返回监听错误，得到 %v", err)
		}
	})

	t.Run("主服务无可用模型拒绝启动", func(t *testing.T) {
		dsn, _ := newSchemaDSN(t, true)
		setProductionEnv(t, dsn)
		setSMTPEnv(t)
		t.Setenv("ZHIXIN_APPLY_SCHEMA", "0")
		t.Setenv("ZHIXIN_ADMIN_TOKEN", "admin-token-0123456789abcdef0123456789")
		t.Setenv("ZHIXIN_SECRET_KEY", secretKey)
		err := run(quietLog(), nil)
		if err == nil || !strings.Contains(err.Error(), "no usable model") {
			t.Fatalf("无可用模型时主服务应拒绝启动，得到 %v", err)
		}
	})

	t.Run("主服务内部监听端口冲突", func(t *testing.T) {
		dsn, pool := newSchemaDSN(t, true)
		seedUsableModel(t, pool)
		setProductionEnv(t, dsn)
		setSMTPEnv(t)
		t.Setenv("ZHIXIN_APPLY_SCHEMA", "0")
		t.Setenv("ZHIXIN_ADMIN_TOKEN", "admin-token-0123456789abcdef0123456789")
		t.Setenv("ZHIXIN_SECRET_KEY", secretKey)
		t.Setenv("ZHIXIN_METRICS_ADDR", busyAddr(t))
		t.Setenv("ZHIXIN_ADDR", freeAddr(t))
		err := run(quietLog(), nil)
		if err == nil || !strings.Contains(err.Error(), "listen metrics") {
			t.Fatalf("内部端口被占用时应返回监听错误，得到 %v", err)
		}
	})

	t.Run("主服务启动内部监听并命中主端口占用", func(t *testing.T) {
		dsn, pool := newSchemaDSN(t, true)
		seedUsableModel(t, pool)
		setProductionEnv(t, dsn)
		setSMTPEnv(t)
		t.Setenv("ZHIXIN_APPLY_SCHEMA", "0")
		t.Setenv("ZHIXIN_ADMIN_TOKEN", "")
		t.Setenv("ZHIXIN_SECRET_KEY", "")
		t.Setenv("ZHIXIN_METRICS_ADDR", freeAddr(t))
		t.Setenv("ZHIXIN_ADDR", busyAddr(t))
		err := run(quietLog(), nil)
		var opErr *net.OpError
		if !errors.As(err, &opErr) || opErr.Op != "listen" {
			t.Fatalf("主端口被占用时 run 应返回监听错误，得到 %v", err)
		}
	})
}
