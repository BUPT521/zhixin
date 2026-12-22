package main

import (
	"bytes"
	"errors"
	"io"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/testutil/pgtest"
)

// failWriter 是个总在写第一个字节时失败的输出，用来覆盖统计写成 JSON 时的
// 输出错误。
type failWriter struct{}

func (failWriter) Write([]byte) (int, error) { return 0, errors.New("broken writer") }

// TestReportLegacyReportsCountAndWriteFailures 核对存量统计的两处失败：查询统计
// 失败与结果写不出去都返回错误，不把半截 JSON 当成成功。
func TestReportLegacyReportsCountAndWriteFailures(t *testing.T) {
	f := pgtest.New(t)
	if err := reportLegacy(t.Context(), f.DB, config.Config{}, failWriter{}); err == nil ||
		!strings.Contains(err.Error(), "broken writer") {
		t.Fatalf("结果写不出去时应返回错误，得到 %v", err)
	}

	// 连接池关闭之后统计查询失败。
	f.DB.Close()
	err := reportLegacy(t.Context(), f.DB, config.Config{}, io.Discard)
	if err == nil || !strings.Contains(err.Error(), "count password hashes") {
		t.Fatalf("统计查询失败时应返回错误，得到 %v", err)
	}
}

// TestReencryptProviderKeysRejectsUnusableKeys 核对当前密钥与上一把密钥不可用时
// 在连库之前拒绝执行，也不输出任何统计。
func TestReencryptProviderKeysRejectsUnusableKeys(t *testing.T) {
	cases := []struct {
		name string
		cfg  config.Config
		want string
	}{
		{"当前密钥长度不对", config.Config{SecretKey: []byte("short")}, "ZHIXIN_SECRET_KEY is unusable"},
		{"上一把密钥长度不对", config.Config{SecretKey: testKey(2), SecretKeyPrevious: []byte("short")},
			"configured secret keys are unusable"},
	}
	for _, tc := range cases {
		var buf bytes.Buffer
		err := reencryptProviderKeys(t.Context(), nil, tc.cfg, &buf)
		if err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Fatalf("%s：应报密钥不可用，得到 %v", tc.name, err)
		}
		if buf.Len() != 0 {
			t.Fatalf("%s：失败时不应输出统计：%s", tc.name, buf.String())
		}
	}
}

// TestReencryptProviderKeysReportsListFailure 核对读不到来源清单时返回错误且
// 不输出统计。
func TestReencryptProviderKeysReportsListFailure(t *testing.T) {
	f := pgtest.New(t)
	f.DB.Close()
	var buf bytes.Buffer
	err := reencryptProviderKeys(t.Context(), f.DB, config.Config{SecretKey: testKey(1)}, &buf)
	if err == nil || !strings.Contains(err.Error(), "list providers") {
		t.Fatalf("读取来源失败时应返回错误，得到 %v", err)
	}
	if buf.Len() != 0 {
		t.Fatalf("失败时不应输出统计：%s", buf.String())
	}
}
