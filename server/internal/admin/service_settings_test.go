package admin

import (
	"errors"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/config"
)

func TestServiceSettingsVersionsAndHiddenValues(t *testing.T) {
	lookup := func(k string) string {
		switch k {
		case "ZHIXIN_SPEECH_API_KEY":
			return "example-initial"
		case "ZHIXIN_PDF_PARSER_URL":
			return "https://old.example.test"
		}
		return ""
	}
	base, err := config.Load(lookup)
	if err != nil {
		t.Fatal(err)
	}
	base.SecretKey = make([]byte, 32)
	store := &stubSettingStore{}
	start := func() *ServiceSettings {
		t.Helper()
		_, settings, err := LoadServiceSettings(t.Context(), base, store, lookup, discardLog())
		if err != nil {
			t.Fatal(err)
		}
		settings.ApplyPDF = func(config.LLMConfig) {}
		return settings
	}
	s := start()
	call := func(tag, body string, status int) string {
		t.Helper()
		method := "GET"
		if body != "" {
			method = "PUT"
		}
		req := httptest.NewRequest(method, "/admin/v1/settings/service", strings.NewReader(body))
		req.Header.Set("If-Match", tag)
		rec := httptest.NewRecorder()
		s.ServeHTTP(settingsWriter{rec, &s.mu, t}, req)
		if rec.Code != status {
			t.Fatalf("%s: got %d, want %d", method, rec.Code, status)
		}
		result := rec.Body.String() + rec.Header().Get("ETag") + store.saved
		if strings.Contains(result, "example-initial") || strings.Contains(result, "example-next") {
			t.Fatal("凭据未脱敏")
		}
		return rec.Header().Get("ETag")
	}
	check := func(pending bool) {
		t.Helper()
		for _, f := range s.fields {
			if f.Key == "SPEECH_API_KEY" {
				if f.PendingRestart != pending || f.Value != "已配置" || f.Active != "已配置" {
					t.Fatalf("凭据轮换后的生效状态不符，待重启应为 %v", pending)
				}
				return
			}
		}
		t.Fatal("缺少语音输入配置")
	}
	first := call("", "", 200)
	check(false)
	next := call(first, `{"values":{"SPEECH_API_KEY":"example-next"},"reset":[]}`, 200)
	check(true)
	if first == "" || first == next || next != call("", "", 200) {
		t.Fatal("凭据轮换后版本未更新")
	}
	key := store.saved
	call(first, `{"values":{"PDF_PARSER_KEY":"example-next"},"reset":[]}`, 412)
	if key != store.saved || next != call("", "", 200) {
		t.Fatal("旧页面覆盖了当前配置")
	}
	store.setErr = errors.New("unavailable")
	const reset = `{"values":{},"reset":["SPEECH_API_KEY"]}`
	call(next, reset, 500)
	check(true)
	store.setErr = nil
	newTag := call(next, reset, 200)
	check(false)
	call(newTag, `{"values":{"SPEECH_API_KEY":"example-next"},"reset":[]}`, 200)
	check(true)
	store.raw, store.ok = store.saved, true
	s = start()
	check(false)
}

func TestServiceSettings(t *testing.T) {
	env := map[string]string{"ZHIXIN_PDF_PARSER_URL": "https://old.example.test/parse", "ZHIXIN_PDF_PARSER_KEY": "original-credential", "ZHIXIN_DATABASE_URL": "postgres://private-db", "ZHIXIN_CODE_SECRET": "private-code-fixture-only-0123456789abcdef01234567", "ZHIXIN_TELEMETRY_SECRET": "private-telemetry-fixture-only-0123456789abcdef01234567"}
	lookup := func(k string) string { return env[k] }
	base, err := config.Load(lookup)
	if err != nil {
		t.Fatal(err)
	}
	base.SecretKey = make([]byte, 32)
	store := &stubSettingStore{}
	_, s, err := LoadServiceSettings(t.Context(), base, store, lookup, discardLog())
	if err != nil {
		t.Fatal(err)
	}
	var applied config.LLMConfig
	s.ApplyPDF = func(c config.LLMConfig) { applied = c }
	call := func(body string, status int) string {
		t.Helper()
		method := "PUT"
		if body == "" {
			method = "GET"
		}
		rec := httptest.NewRecorder()
		s.ServeHTTP(settingsWriter{rec, &s.mu, t}, httptest.NewRequest(method, "/admin/v1/settings/service", strings.NewReader(body)))
		result := rec.Body.String()
		if rec.Code != status {
			t.Fatalf("status %d, want %d", rec.Code, status)
		}
		for _, v := range []string{"original-credential", "private-", "test-ocr-token", "test-speech-key"} {
			if strings.Contains(result, v) || strings.Contains(store.saved, v) {
				t.Fatal("credential disclosed")
			}
		}
		return result
	}
	call("", 200)
	call(`{"values":{"SPEECH_RESOURCE_ID":"volc.bigasr.sauc.duration"},"reset":[]}`, 400)
	for _, bad := range []string{`"PDF_PARSER_URL":"http://private.test"`, `"PDF_PARSER_URL":"https://user:pass@example.test"`, `"ADMIN_TOKEN":"foo"`, `"PDF_PARSER_PAGE_MICRO_YUAN":"-1"`, `"PDF_PARSER_TIMEOUT":"2h"`, `"ACCESS_TTL":"800h"`, `"PDF_PARSER_PROVIDER":"paddleocr"`} {
		call(`{"values":{`+bad+`},"reset":[]}`, 400)
	}
	if store.saved != "" || applied.PDFParserURL != "" {
		t.Fatal("invalid changes applied")
	}
	call(`{"values":{"PDF_PARSER_URL":"https://new.example.test"},"reset":[]}`, 200)
	if applied.PDFParserKey != "" || applied.PDFParserURL != "https://new.example.test" {
		t.Fatal("address change must drop the key")
	}
	store.setErr = errors.New("unavailable")
	const change = `{"values":{"PDF_PARSER_PROVIDER":"paddleocr","PADDLEOCR_ACCESS_TOKEN":"test-ocr-token","LLM_DAILY_FREE_POINTS":"76"},"reset":[]}`
	call(change, 500)
	if applied.PDFParserProvider != "http" {
		t.Fatal("write failure applied")
	}
	store.setErr = nil
	call(change, 200)
	if applied.PDFParserProvider != "paddleocr" || applied.PaddleOCRToken != "test-ocr-token" || applied.PDFParserURL != "" {
		t.Fatal("wrong parser")
	}
	for _, f := range s.fields {
		if f.Key == "LLM_DAILY_FREE_POINTS" && (f.Active != "40" || f.Value != "76") {
			t.Fatal("wrong pending value")
		}
	}
	store.raw, store.ok = store.saved, true
	next, _, err := LoadServiceSettings(t.Context(), base, store, lookup, discardLog())
	if err != nil || next.LLM.DailyFreePoints != 76 || next.LLM.PaddleOCRToken != "test-ocr-token" {
		t.Fatal("restart", err)
	}
	call(`{"values":{"PDF_PARSER_PROVIDER":""},"reset":[]}`, 200)
	if applied.PDFParserProvider != "" {
		t.Fatal("parser still enabled")
	}
	call(`{"values":{},"reset":["PDF_PARSER_PROVIDER","PDF_PARSER_KEY","PDF_PARSER_URL","PADDLEOCR_ACCESS_TOKEN"]}`, 200)
	if applied.PDFParserKey != "original-credential" {
		t.Fatal("reset failed")
	}
	call(`{"values":{"SPEECH_API_KEY":"test-speech-key","SPEECH_RESOURCE_ID":"volc.seedasr.sauc.concurrent"},"reset":[]}`, 200)
	store.raw = store.saved
	next, _, err = LoadServiceSettings(t.Context(), base, store, lookup, discardLog())
	if err != nil || next.SpeechAPIKey != "test-speech-key" || next.SpeechResourceID != "volc.seedasr.sauc.concurrent" {
		t.Fatal("speech settings not restored on restart", err)
	}
	call(`{"values":{"SPEECH_API_KEY":""},"reset":[]}`, 200)
	store.raw = store.saved
	next, _, err = LoadServiceSettings(t.Context(), base, store, lookup, discardLog())
	if err != nil || next.SpeechAPIKey != "" {
		t.Fatal("speech still enabled after clearing the key", err)
	}
}

func TestServiceOptionsCoverConfig(t *testing.T) {
	keys := map[string]bool{"ZHIXIN_REGISTER_EMAIL_DOMAINS": true}
	for _, o := range serviceOptions {
		k := "ZHIXIN_" + o.key
		if keys[k] {
			t.Fatal("duplicate option", k)
		}
		keys[k] = true
	}
	_, err := config.Load(func(k string) string {
		if !keys[k] {
			t.Error("missing option", k)
		}

		return ""
	})
	if err != nil {
		t.Fatal(err)
	}
}

func TestDirectTransferSettingsAreDeploymentOnly(t *testing.T) {
	env := map[string]string{
		"ZHIXIN_S3_ENDPOINT":        "internal.example.test",
		"ZHIXIN_S3_PUBLIC_ENDPOINT": "public.example.test",
		"ZHIXIN_S3_REGION":          "local",
		"ZHIXIN_S3_ACCESS_KEY":      "fixture",
		"ZHIXIN_S3_SECRET_KEY":      "fixture",
		"ZHIXIN_S3_DIRECT_UPLOAD":   "1",
	}
	s := &ServiceSettings{getenv: func(k string) string { return env[k] }}
	_, fields, err := s.preview(nil)
	if err != nil {
		t.Fatal(err)
	}
	want := map[string]string{
		"S3_PUBLIC_ENDPOINT": "已配置",
		"S3_PUBLIC_USE_SSL":  "1",
		"S3_PRESIGN_TTL":     "5m",
		"S3_DIRECT_UPLOAD":   "1",
	}
	for _, f := range fields {
		if value, ok := want[f.Key]; ok {
			if f.Mode != "deployment" || f.Value != value || f.Active != value {
				t.Fatalf("%s expected read-only value %q", f.Key, value)
			}
			if _, editable := option(f.Key); editable {
				t.Fatalf("%s must be deployment-only", f.Key)
			}
			delete(want, f.Key)
		}
	}
	if len(want) != 0 {
		t.Fatalf("missing direct transfer options: %v", want)
	}
}
