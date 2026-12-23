package main

import (
	"encoding/base64"
	"encoding/json"
	"io"
	"os"
	"testing"
)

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

func TestMainWritesRotationReportToStdout(t *testing.T) {
	origArgs := os.Args
	defer func() { os.Args = origArgs }()
	dsn, _ := newSchemaDSN(t, true)
	setProductionEnv(t, dsn)
	t.Setenv("ZHIXIN_SECRET_KEY", base64.StdEncoding.EncodeToString(testKey(22)))
	os.Args = []string{"zhixin-api", "reencrypt-provider-keys"}
	stdout, stderr := captureStdio(t, main)
	var report reencryptReport
	if err := json.Unmarshal(stdout, &report); err != nil {
		t.Fatalf("密钥轮换的 stdout 应是纯 JSON：%v (%q, stderr=%q)", err, stdout, stderr)
	}
	if report.Scanned != 0 || report.Failed != 0 {
		t.Fatalf("空库统计应全为零：%+v", report)
	}
}
