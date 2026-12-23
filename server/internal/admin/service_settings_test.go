package admin

import (
	"errors"
	"github.com/BUPT521/zhixin/server/internal/config"
	"net/http/httptest"
	"strings"
	"testing"
)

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
		s.ServeHTTP(rec, httptest.NewRequest(method, "/admin/v1/settings/service", strings.NewReader(body)))
		result := rec.Body.String()
		if rec.Code != status {
			t.Fatalf("status %d, want %d", rec.Code, status)
		}
		for _, v := range []string{"original-credential", "private-", "test-ocr-token"} {
			if strings.Contains(result, v) || strings.Contains(store.saved, v) {
				t.Fatal("credential disclosed")
			}
		}
		return result
	}
	call("", 200)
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
