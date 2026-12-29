package llmproxy

import (
	"bytes"
	"encoding/json"
	"errors"
	"image"
	"image/png"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
)

func TestImageAsSingleDocumentPage(t *testing.T) {
	var picture bytes.Buffer
	if err := png.Encode(&picture, image.NewRGBA(image.Rect(0, 0, 256, 100))); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name string
		data []byte
		text string
		err  error
		code int
	}{
		{"text", picture.Bytes(), "题目", nil, 200},
		{"blank", picture.Bytes(), "   ", nil, 200},
		{"failure", picture.Bytes(), "", errors.New("offline"), 502},
		{"invalid", []byte("not an image"), "", nil, 400},
	} {
		t.Run(tc.name, func(t *testing.T) {
			quota := &pdfFakeQuota{limit: 1000000}
			cache := &pdfCancelCacheBlobs{}
			parser := &pdfFakeParser{out: PdfParsedOutput{Pages: []api.PdfParsePage{{PageNo: 1, Content: tc.text}, {PageNo: 2, Content: "无关页"}}}, err: tc.err}
			proxy := newPDFTestProxy(config.LLMConfig{DailyMicroYuan: 1000000, MicroYuanPerPoint: 10000, PDFParserPageMicroYuan: 2000}, quota, cache, nil, parser)
			call := func() api.PdfParseResult {
				payload, _ := json.Marshal(api.PostV1MaterialsImageParseJSONBody{Image: tc.data})
				req := httptest.NewRequest(http.MethodPost, "/v1/materials/image/parse", bytes.NewReader(payload))
				req = req.WithContext(auth.WithPrincipal(req.Context(), auth.Principal{UserID: "image-user", ContactVerified: true}))
				rec := httptest.NewRecorder()
				proxy.ParseImage(rec, req)
				if rec.Code != tc.code {
					t.Fatalf("%d %s", rec.Code, rec.Body.String())
				}
				var result api.PdfParseResult
				if rec.Code == 200 {
					if err := json.Unmarshal(rec.Body.Bytes(), &result); err != nil {
						t.Fatal(err)
					}
				}
				return result
			}
			first := call()
			if tc.code == 400 {
				if parser.calls != 0 || len(quota.reserves) != 0 {
					t.Fatal("invalid image submitted")
				}
				return
			}
			if parser.pageFrom != 1 || parser.pageTo != 1 || !bytes.HasPrefix(parser.bytes, []byte("%PDF-")) {
				t.Fatal("expected one PDF page")
			}
			if tc.name == "text" {
				if first.CostPoints != 5 || len(first.Pages) != 1 || first.Pages[0].Content != tc.text {
					t.Fatalf("%+v", first)
				}
				second := call()
				if second.CostPoints != 0 || len(second.Pages) != 1 || parser.calls != 1 || len(quota.reserves) != 1 {
					t.Fatalf("repeated charge: %+v", second)
				}
			} else if quota.used != 0 || len(first.Pages) > 0 {
				t.Fatal("empty or failed OCR charged")
			}
		})
	}
}
