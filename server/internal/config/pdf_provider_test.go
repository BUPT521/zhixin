package config

import (
	"strings"
	"testing"
)

func TestLoadPDFParserProvider(t *testing.T) {
	cases := []struct {
		name         string
		values       map[string]string
		wantProvider string
		wantToken    string
		wantErr      string
	}{
		{
			name:         "explicit hosted provider",
			values:       map[string]string{"ZHIXIN_PDF_PARSER_PROVIDER": "paddleocr", "ZHIXIN_PADDLEOCR_ACCESS_TOKEN": "  token-1  "},
			wantProvider: "paddleocr", wantToken: "token-1",
		},
		{
			name:         "token implies hosted provider",
			values:       map[string]string{"ZHIXIN_PADDLEOCR_ACCESS_TOKEN": "token-2"},
			wantProvider: "paddleocr", wantToken: "token-2",
		},
		{
			name:         "url implies http provider",
			values:       map[string]string{"ZHIXIN_PDF_PARSER_URL": "https://pdf.example.test/parse"},
			wantProvider: "http",
		},
		{
			name:    "hosted provider needs token",
			values:  map[string]string{"ZHIXIN_PDF_PARSER_PROVIDER": "paddleocr"},
			wantErr: "ZHIXIN_PADDLEOCR_ACCESS_TOKEN",
		},
		{
			name: "hosted provider rejects http url",
			values: map[string]string{
				"ZHIXIN_PDF_PARSER_PROVIDER": "paddleocr", "ZHIXIN_PADDLEOCR_ACCESS_TOKEN": "token",
				"ZHIXIN_PDF_PARSER_URL": "https://pdf.example.test/parse",
			},
			wantErr: "ZHIXIN_PDF_PARSER_URL",
		},
		{
			name:    "http provider needs url",
			values:  map[string]string{"ZHIXIN_PDF_PARSER_PROVIDER": "http"},
			wantErr: "ZHIXIN_PDF_PARSER_URL",
		},
		{
			name:    "unknown provider",
			values:  map[string]string{"ZHIXIN_PDF_PARSER_PROVIDER": "paddle"},
			wantErr: "ZHIXIN_PDF_PARSER_PROVIDER",
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			cfg, err := Load(env(tc.values))
			if tc.wantErr != "" {
				if err == nil || !strings.Contains(err.Error(), tc.wantErr) {
					t.Fatalf("Load() error = %v, want substring %q", err, tc.wantErr)
				}
				return
			}
			if err != nil {
				t.Fatalf("Load: %v", err)
			}
			if cfg.LLM.PDFParserProvider != tc.wantProvider || cfg.LLM.PaddleOCRToken != tc.wantToken {
				t.Fatalf("provider=%q token=%q, want %q/%q", cfg.LLM.PDFParserProvider, cfg.LLM.PaddleOCRToken, tc.wantProvider, tc.wantToken)
			}
		})
	}
}
