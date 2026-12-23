package main

import (
	"io"
	"log/slog"
	"strings"
	"testing"
)

// quietLog 是测试用的静默日志，命令行的启动日志不写进测试输出。
func quietLog() *slog.Logger { return slog.New(slog.NewTextHandler(io.Discard, nil)) }

// setProductionEnv 按长期运行实例的最小配置设置环境变量，让 run 走到连接数据库
// 之前：密钥只校验非空，数据库连接串用一个解析不了的占位值。
func setProductionEnv(t *testing.T, databaseURL string) {
	t.Helper()
	t.Setenv("ZHIXIN_DATABASE_URL", databaseURL)
	t.Setenv("ZHIXIN_CODE_SECRET", "test-code-secret-fixture-only-0123456789abcdef01234567")
	t.Setenv("ZHIXIN_TELEMETRY_SECRET", "test-telemetry-secret-fixture-only-0123456789abcdef01234567")
	t.Setenv("ZHIXIN_BLOB_DIR", t.TempDir())
}

// TestIsMigrationCommand 守住只有输出 JSON 统计的存量迁移命令把日志改写到标准
// 错误。
func TestIsMigrationCommand(t *testing.T) {
	for name, want := range map[string]bool{
		"legacy-report":           true,
		"reencrypt-provider-keys": true,
		"migrate":                 false,
		"configure-models":        false,
		"":                        false,
	} {
		if got := isMigrationCommand(name); got != want {
			t.Errorf("isMigrationCommand(%q) = %v，应为 %v", name, got, want)
		}
	}
}

// TestRunRejectsExtraArguments 核对带多余参数或未知子命令时只报用法，不读配置。
func TestRunRejectsExtraArguments(t *testing.T) {
	t.Setenv("ZHIXIN_DATABASE_URL", "")
	for _, args := range [][]string{
		{"migrate", "extra"},
		{"configure-models", "--all"},
		{"legacy-report", "x"},
	} {
		err := run(quietLog(), args)
		if err == nil || !strings.Contains(err.Error(), "usage:") {
			t.Fatalf("run(%v) 应报用法，得到 %v", args, err)
		}
	}
}

// TestRunConfigureModelsValidatesSetup 覆盖后台装配子命令的前置校验：管理令牌、
// 监听地址不合法时都在连接数据库之前拒绝。
func TestRunConfigureModelsValidatesSetup(t *testing.T) {
	const secretKey = "MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY="

	t.Run("缺少管理令牌", func(t *testing.T) {
		setProductionEnv(t, "not-a-url")
		t.Setenv("ZHIXIN_ADMIN_TOKEN", "")
		err := run(quietLog(), []string{"configure-models"})
		if err == nil || err.Error() != "ZHIXIN_ADMIN_TOKEN is required for configure-models" {
			t.Fatalf("应要求管理令牌，得到 %v", err)
		}
	})

	t.Run("监听地址不合法", func(t *testing.T) {
		setProductionEnv(t, "not-a-url")
		t.Setenv("ZHIXIN_ADMIN_TOKEN", "admin-token-0123456789abcdef0123456789")
		t.Setenv("ZHIXIN_SECRET_KEY", secretKey)
		t.Setenv("ZHIXIN_ADDR", "missing-port")
		err := run(quietLog(), []string{"configure-models"})
		if err == nil || !strings.HasPrefix(err.Error(), "ZHIXIN_ADDR:") {
			t.Fatalf("应报监听地址错误，得到 %v", err)
		}
	})

	t.Run("连接到不可解析的连接串", func(t *testing.T) {
		setProductionEnv(t, "not-a-url")
		t.Setenv("ZHIXIN_ADMIN_TOKEN", "admin-token-0123456789abcdef0123456789")
		t.Setenv("ZHIXIN_SECRET_KEY", secretKey)
		t.Setenv("ZHIXIN_ADDR", "127.0.0.1:0")
		err := run(quietLog(), []string{"configure-models"})
		if err == nil || !strings.Contains(err.Error(), "解析连接串失败") {
			t.Fatalf("应在连接数据库时报错，得到 %v", err)
		}
	})
}

// TestRunCommandsStopAtUnparsableDatabaseURL 覆盖各子命令与主服务在连库之前的
// 报错路径：配置能加载、Object 存储能打开，数据库连接串解析失败即返回。
func TestRunCommandsStopAtUnparsableDatabaseURL(t *testing.T) {
	cases := []struct {
		name string
		args []string
	}{
		{"迁移命令", []string{"migrate"}},
		{"存量统计", []string{"legacy-report"}},
		{"来源密钥重加密", []string{"reencrypt-provider-keys"}},
		{"主服务", nil},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			setProductionEnv(t, "not-a-url")
			err := run(quietLog(), tc.args)
			if err == nil || !strings.Contains(err.Error(), "解析连接串失败") {
				t.Fatalf("run(%v) 应在连接数据库时报错，得到 %v", tc.args, err)
			}
		})
	}
}
