package main

import (
	"encoding/json"
	"io"
	"log/slog"
	"os"
	"strings"
	"testing"
)

func newJSONLogger(w io.Writer) *slog.Logger {
	return slog.New(slog.NewJSONHandler(w, nil))
}

// captureStdio 临时替换 os.Stdout 与 os.Stderr，返回 fn 运行期间两者的输出。
func captureStdio(t *testing.T, fn func()) (stdout, stderr []byte) {
	t.Helper()
	origOut, origErr := os.Stdout, os.Stderr
	outR, outW, err := os.Pipe()
	if err != nil {
		t.Fatalf("stdout pipe: %v", err)
	}
	errR, errW, err := os.Pipe()
	if err != nil {
		_ = outR.Close()
		_ = outW.Close()
		t.Fatalf("stderr pipe: %v", err)
	}
	os.Stdout, os.Stderr = outW, errW
	defer func() {
		os.Stdout, os.Stderr = origOut, origErr
	}()

	fn()

	_ = outW.Close()
	_ = errW.Close()
	stdout, _ = io.ReadAll(outR)
	stderr, _ = io.ReadAll(errR)
	_ = outR.Close()
	_ = errR.Close()
	return stdout, stderr
}

// TestMainRoutesLogsByCommand 核对 main 在成功退出时按子命令分流日志：
// migrate 把 JSON 日志写到标准输出；legacy-report 把 JSON 统计写到标准输出，
// 避免混入日志行。
func TestMainRoutesLogsByCommand(t *testing.T) {
	origArgs := os.Args
	defer func() { os.Args = origArgs }()

	t.Run("migrate日志写stdout", func(t *testing.T) {
		dsn, _ := newSchemaDSN(t, true)
		setProductionEnv(t, dsn)
		os.Args = []string{"zhixin-api", "migrate"}
		stdout, stderr := captureStdio(t, main)
		if !strings.Contains(string(stdout), "database migration check passed") {
			t.Fatalf("migrate 日志应写到 stdout，得到 stdout=%q stderr=%q", stdout, stderr)
		}
		if len(stderr) != 0 {
			t.Fatalf("migrate 成功时不应写 stderr，得到 %q", stderr)
		}
	})

	t.Run("legacy-report统计写stdout", func(t *testing.T) {
		dsn, _ := newSchemaDSN(t, true)
		setProductionEnv(t, dsn)
		os.Args = []string{"zhixin-api", "legacy-report"}
		stdout, stderr := captureStdio(t, main)
		var report legacyReport
		if err := json.Unmarshal(stdout, &report); err != nil {
			t.Fatalf("legacy-report stdout 应是纯 JSON：%v (%q, stderr=%q)", err, stdout, stderr)
		}
		if report.PasswordHashes.Total != 0 || report.ProviderKeys.Total != 0 {
			t.Fatalf("空库统计应全为零：%+v", report)
		}
	})
}
