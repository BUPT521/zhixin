package server

import (
	"context"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/admin"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// fixedSettings 让用例直接给出运行时设置表的读取结果，覆盖启动时读设置的三条
// 分支：有效值、无法解析与读取失败。
type fixedSettings struct {
	raw    string
	ok     bool
	getErr error
}

func (s fixedSettings) GetSetting(context.Context, string) (string, bool, error) {
	return s.raw, s.ok, s.getErr
}

func (fixedSettings) SetSetting(context.Context, string, string) error { return nil }

// TestBuildPrefersSettingsAndFallsBackToEnv 核对注册邮箱域名清单的启动优先级
// （ADR-0122）：设置表里有合法值时覆盖环境变量；值解析不了或读取失败时记警告并
// 回退环境变量，不能因为一条运行时配置写坏就让注册整段失效。
func TestBuildPrefersSettingsAndFallsBackToEnv(t *testing.T) {
	tests := []struct {
		name        string
		settings    fixedSettings
		allowed     string
		denied      string
		allowedList []string
	}{
		{
			name:     "合法设置覆盖环境变量",
			settings: fixedSettings{raw: "example.com", ok: true},
			allowed:  "outsider@example.com",
			denied:   "student@bupt.cn",
		},
		{
			name:     "设置无法解析时用环境变量",
			settings: fixedSettings{raw: "not a domain", ok: true},
			allowed:  "student@bupt.cn",
			denied:   "outsider@example.com",
		},
		{
			name:     "读取设置失败时用环境变量",
			settings: fixedSettings{getErr: errors.New("settings table unavailable")},
			allowed:  "student@bupt.cn",
			denied:   "outsider@example.com",
		},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			h := newHarnessWithStores(t, map[string]string{"ZHIXIN_REGISTER_EMAIL_DOMAINS": "bupt.cn"},
				func(stores *Stores) { stores.Settings = tc.settings })

			if code := h.json(http.MethodPost, "/v1/auth/register/verification", "",
				map[string]string{"identifier": tc.allowed}, nil); code != http.StatusNoContent {
				t.Fatalf("%s 应允许发注册验证码，得到 %d", tc.allowed, code)
			}
			var p problem
			if code := h.json(http.MethodPost, "/v1/auth/register/verification", "",
				map[string]string{"identifier": tc.denied}, &p); code != http.StatusBadRequest ||
				p.Code != string(httpx.CodeEmailDomainNotAllowed) {
				t.Fatalf("%s 应被域名清单拒绝，得到 %d %+v", tc.denied, code, p)
			}
		})
	}
}

// TestBuildRejectsUnusableGlitchTipURL 守住装配层自己的检查：即使调用方绕过了
// 配置加载，错误上报页签的地址不可用时也拒绝启动，而不是带着一个永远失败的
// 客户端对外服务。
func TestBuildRejectsUnusableGlitchTipURL(t *testing.T) {
	cfg := quietConfig(t, map[string]string{
		"ZHIXIN_GLITCHTIP_URL":   "https://glitchtip.example/base",
		"ZHIXIN_GLITCHTIP_TOKEN": "test-token",
	})
	log := quietLogger()
	stores := testStores(t, cfg, log)
	stores.ServiceSettings = &admin.ServiceSettings{}

	// 上传恢复会清理由上次中断留下的临时记录。配置检查失败时不应触碰这个目录，
	// 也不应让服务设置的更新指向一个未能启动的代理。
	cfg.UploadSessionDir = t.TempDir()
	checkpoint := filepath.Join(cfg.UploadSessionDir, "zhixin-upload-test.json.new")
	if err := os.WriteFile(checkpoint, []byte("pending"), 0600); err != nil {
		t.Fatal(err)
	}

	cfg.GlitchTipURL = "ftp://glitchtip.example"
	handler, wait, err := BuildManaged(t.Context(), cfg, stores, log)
	if handler != nil || wait != nil || err == nil || !strings.Contains(err.Error(), "glitchtip") {
		t.Fatalf("不可用的错误上报地址应拒绝装配，得到 %v", err)
	}
	if data, err := os.ReadFile(checkpoint); err != nil || string(data) != "pending" {
		t.Errorf("配置检查失败改变了上传记录，得到 %q, %v", data, err)
	}
	if stores.ServiceSettings.ApplyPDF != nil {
		t.Error("配置检查失败后不应安装解析配置的更新回调")
	}
}
