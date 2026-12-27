package main

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestCheckSchemaUsesServiceConfiguration(t *testing.T) {
	setProductionEnv(t, "")
	if err := run(quietLog(), []string{"check-schema"}); err == nil || err.Error() != "ZHIXIN_DATABASE_URL is required" {
		t.Fatalf("缺少连接串时应拒绝核对，得到 %v", err)
	}
	t.Setenv("ZHIXIN_DATABASE_URL", "unparsable")
	t.Setenv("ZHIXIN_RELEASE_FILE", "fixture.json")
	t.Setenv("ZHIXIN_RELEASE_TRUST_FILE", "")
	if err := run(quietLog(), []string{"check-schema"}); err == nil || err.Error() != "check-schema: invalid service configuration" {
		t.Fatalf("应在连接数据库前拒绝缺少可信密钥文件路径的服务配置，得到 %v", err)
	}
}

func TestCheckSchemaExitRedactsConnectionDetails(t *testing.T) {
	const marker = "ZHIXIN_TEST_CHECK_SCHEMA_CHILD"
	if os.Getenv(marker) == "1" {
		os.Args = []string{"zhixin-api", "check-schema"}
		main()
		return
	}
	const secret = "fixture-private-value"
	setProductionEnv(t, "postgres://fixture:"+secret+"@localhost:invalid-port/db")
	t.Setenv(marker, "1")
	cmd := exec.CommandContext(t.Context(), os.Args[0], "-test.run=^TestCheckSchemaExitRedactsConnectionDetails$")
	output, err := cmd.CombinedOutput()
	var exit *exec.ExitError
	if !errors.As(err, &exit) || exit.ExitCode() != 1 {
		t.Fatalf("无效连接串的退出码应为 1，得到 %v", err)
	}
	if !strings.Contains(string(output), "check-schema: database connection or schema verification failed") ||
		strings.Contains(string(output), secret) || strings.Contains(string(output), "invalid-port") {
		t.Fatalf("命令行应只报告失败原因，不应输出连接细节，得到 %q", output)
	}
}

func TestCheckSchemaTimeoutIncludesConnection(t *testing.T) {
	// 端口接受 TCP 握手，但不会应答 PostgreSQL 启动请求。
	setProductionEnv(t, "postgres://fixture@"+busyAddr(t)+"/db?sslmode=disable&connect_timeout=60")
	ctx, cancel := context.WithTimeout(t.Context(), 100*time.Millisecond)
	defer cancel()
	if err := checkSchema(ctx, quietLog()); err == nil || err.Error() != "check-schema: timed out" {
		t.Fatalf("核对超时应覆盖建连，得到 %v", err)
	}
}

func TestCheckSchemaDoesNotStartServiceOrInitializeDatabase(t *testing.T) {
	for _, tc := range []struct {
		name        string
		initialized bool
	}{
		{"空库", false},
		{"已初始化", true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dsn, pool := newSchemaDSN(t, tc.initialized)
			setProductionEnv(t, dsn)
			t.Setenv("ZHIXIN_APPLY_SCHEMA", "1")
			t.Setenv("ZHIXIN_ADDR", busyAddr(t))
			dir := t.TempDir()
			t.Setenv("ZHIXIN_BLOB_DIR", filepath.Join(dir, "blobs"))
			t.Setenv("ZHIXIN_RELEASE_FILE", filepath.Join(dir, "release.json"))
			t.Setenv("ZHIXIN_RELEASE_TRUST_FILE", filepath.Join(dir, "trust.json"))
			t.Setenv("ZHIXIN_RELEASE_STATE_FILE", filepath.Join(dir, "state.json"))

			err := run(quietLog(), []string{"check-schema"})
			if tc.initialized {
				if err != nil {
					t.Fatalf("已初始化的库在端口被占用、无发布清单时仍应通过核对，得到 %v", err)
				}
			} else {
				if err == nil || !strings.Contains(err.Error(), "schema verification failed") {
					t.Fatalf("空库应报告核对失败，得到 %v", err)
				}
				var count int
				if err := pool.QueryRow(t.Context(), "SELECT count(*) FROM pg_class WHERE relnamespace = current_schema()::regnamespace").Scan(&count); err != nil || count != 0 {
					t.Fatalf("启用自动建表后预检仍应保留空库，数据库对象数 %d，错误 %v", count, err)
				}
			}
			if entries, err := os.ReadDir(dir); err != nil || len(entries) != 0 {
				t.Fatalf("预检不应创建对象目录或发布状态文件，得到 %v，错误 %v", entries, err)
			}
		})
	}
}
