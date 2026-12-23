package config

import (
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/base64"
	"fmt"
	"strings"
	"testing"
)

func testAlipayEnv(t *testing.T) map[string]string {
	t.Helper()
	merchantKey, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	alipayKey, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	return map[string]string{
		"ZHIXIN_ALIPAY_APP_ID":      "2026000000000001",
		"ZHIXIN_ALIPAY_PRIVATE_KEY": base64.StdEncoding.EncodeToString(x509.MarshalPKCS1PrivateKey(merchantKey)),
		"ZHIXIN_ALIPAY_PUBLIC_KEY":  base64.StdEncoding.EncodeToString(x509.MarshalPKCS1PublicKey(&alipayKey.PublicKey)),
	}
}

func TestLoadBoundaryAndValidationErrors(t *testing.T) {
	cases := []struct {
		name    string
		values  map[string]string
		wantErr string
	}{
		{"invalid timezone", map[string]string{"ZHIXIN_TIMEZONE": "Mars/Olympus"}, "ZHIXIN_TIMEZONE"},
		{"daily free points above max", map[string]string{"ZHIXIN_LLM_DAILY_FREE_POINTS": "1000001"}, "ZHIXIN_LLM_DAILY_FREE_POINTS"},
		{"pdf page micro yuan above max", map[string]string{"ZHIXIN_PDF_PARSER_PAGE_MICRO_YUAN": "100000001"}, "ZHIXIN_PDF_PARSER_PAGE_MICRO_YUAN"},
		{"pdf timeout too short", map[string]string{"ZHIXIN_PDF_PARSER_TIMEOUT": "500ms"}, "ZHIXIN_PDF_PARSER_TIMEOUT"},
		{"pdf timeout too long", map[string]string{"ZHIXIN_PDF_PARSER_TIMEOUT": "61m"}, "ZHIXIN_PDF_PARSER_TIMEOUT"},
		{"http pdf parser rejected with database URL", map[string]string{
			"ZHIXIN_DATABASE_URL":     "postgres://example/zhixin",
			"ZHIXIN_CODE_SECRET":      "cs-fixture-only-0123456789abcdef01234567",
			"ZHIXIN_TELEMETRY_SECRET": "ts-fixture-only-0123456789abcdef01234567",
			"ZHIXIN_PDF_PARSER_URL":   "http://pdf.example.test/parse",
		}, "ZHIXIN_PDF_PARSER_URL"},
		{"smtp missing from", map[string]string{"ZHIXIN_SMTP_ADDR": "smtp.example.test:587"}, "ZHIXIN_SMTP_FROM"},
		{"smtp invalid from", map[string]string{"ZHIXIN_SMTP_ADDR": "smtp.example.test:587", "ZHIXIN_SMTP_FROM": "not-an-email"}, "ZHIXIN_SMTP_FROM"},
		{"smtp invalid tls mode", map[string]string{"ZHIXIN_SMTP_ADDR": "smtp.example.test:587", "ZHIXIN_SMTP_FROM": "a@example.test", "ZHIXIN_SMTP_TLS": "ssl"}, "ZHIXIN_SMTP_TLS"},
		{"smtp username without password", map[string]string{"ZHIXIN_SMTP_ADDR": "smtp.example.test:587", "ZHIXIN_SMTP_FROM": "a@example.test", "ZHIXIN_SMTP_USERNAME": "u"}, "ZHIXIN_SMTP_PASSWORD"},
		{"invalid alipay credentials", map[string]string{"ZHIXIN_ALIPAY_APP_ID": "bad"}, "ZHIXIN_ALIPAY_APP_ID"},
		{"invalid nowpay product id", map[string]string{"ZHIXIN_NOWPAY_PRODUCT_ID": "bad id!"}, "ZHIXIN_NOWPAY_PRODUCT_ID"},
		{"nowpay without alipay credentials", map[string]string{"ZHIXIN_NOWPAY_PRODUCT_ID": "np_valid_1"}, "ZHIXIN_ALIPAY_"},
		{"invalid trusted proxy CIDR", map[string]string{"ZHIXIN_TRUSTED_PROXIES": "10.0.0.0/99"}, "ZHIXIN_TRUSTED_PROXIES"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			_, err := Load(env(tc.values))
			if err == nil || !strings.Contains(err.Error(), tc.wantErr) {
				t.Fatalf("Load() err = %v, want substring %q", err, tc.wantErr)
			}
		})
	}

	t.Run("accepts exact upper bounds and localhost plain SMTP", func(t *testing.T) {
		cfg, err := Load(env(map[string]string{
			"ZHIXIN_LLM_DAILY_FREE_POINTS":      "1000000",
			"ZHIXIN_PDF_PARSER_PAGE_MICRO_YUAN": "100000000",
			"ZHIXIN_PDF_PARSER_TIMEOUT":         "1h",
			"ZHIXIN_SMTP_ADDR":                  "localhost:2525",
			"ZHIXIN_SMTP_FROM":                  "dev@example.test",
			"ZHIXIN_SMTP_TLS":                   "none",
		}))
		if err != nil {
			t.Fatalf("Load() unexpected error: %v", err)
		}
		if cfg.LLM.DailyFreePoints != MaxDailyFreePoints || cfg.LLM.PDFParserPageMicroYuan != 100_000_000 {
			t.Fatalf("unexpected bounds: %+v", cfg.LLM)
		}
	})

	t.Run("nowpay requires database URL and loads when complete", func(t *testing.T) {
		values := testAlipayEnv(t)
		values["ZHIXIN_NOWPAY_PRODUCT_ID"] = "np_valid_1"
		values["ZHIXIN_NOWPAY_CALLBACK_URL"] = "https://app.example.test/return"
		if _, err := Load(env(values)); err == nil || !strings.Contains(err.Error(), "ZHIXIN_DATABASE_URL") {
			t.Fatalf("nowpay without DB err = %v", err)
		}

		values["ZHIXIN_DATABASE_URL"] = "postgres://example/zhixin"
		values["ZHIXIN_CODE_SECRET"] = "code-secret-fixture-only-0123456789abcdef01234567"
		values["ZHIXIN_TELEMETRY_SECRET"] = "telemetry-secret-fixture-only-0123456789abcdef01234567"
		cfg, err := Load(env(values))
		if err != nil {
			t.Fatalf("complete nowpay config failed: %v", err)
		}
		if cfg.Alipay == nil || cfg.NowPay == nil || cfg.NowPay.ProductID != "np_valid_1" ||
			cfg.NowPay.CallbackURL != "https://app.example.test/return" {
			t.Fatalf("unexpected nowpay config: alipay=%v nowpay=%+v", cfg.Alipay != nil, cfg.NowPay)
		}
	})

	t.Run("endpointHost returns raw address without port", func(t *testing.T) {
		if got := endpointHost("smtp.example.test"); got != "smtp.example.test" {
			t.Fatalf("endpointHost = %q", got)
		}
	})
}

func TestValidateEmailDomainList(t *testing.T) {
	got, err := ValidateEmailDomainList(nil)
	if err != nil || len(got) != 0 {
		t.Fatalf("empty list: got=%v err=%v", got, err)
	}
	got, err = ValidateEmailDomainList([]string{" * "})
	if err != nil || len(got) != 0 {
		t.Fatalf("wildcard list: got=%v err=%v", got, err)
	}
	got, err = ValidateEmailDomainList([]string{" @BUPT.cn ", "example.com", "bupt.cn"})
	if err != nil || len(got) != 2 || got[0] != "bupt.cn" || got[1] != "example.com" {
		t.Fatalf("normalized list: got=%v err=%v", got, err)
	}

	tooMany := make([]string, 201)
	for i := range tooMany {
		tooMany[i] = fmt.Sprintf("d%d.example.com", i)
	}
	if _, err := ValidateEmailDomainList(tooMany); err == nil || !strings.Contains(err.Error(), "200") {
		t.Fatalf("too many domains err = %v", err)
	}
	for _, bad := range []string{"bupt", "*.example.com", "@", strings.Repeat("a", 250) + ".com"} {
		if _, err := ValidateEmailDomainList([]string{bad}); err == nil {
			t.Fatalf("expected invalid domain %q to fail", bad)
		}
	}
}
