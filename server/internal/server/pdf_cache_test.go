package server

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
)

func TestPDFCacheAcrossAccounts(t *testing.T) {
	stub := &pdfUpstreamStub{}
	upstream := httptest.NewServer(http.HandlerFunc(stub.handle))
	defer upstream.Close()
	h := newHarness(t, map[string]string{"ZHIXIN_PDF_PARSER_URL": upstream.URL, "ZHIXIN_LLM_DAILY_FREE_POINTS": "5"})
	a, aid := h.register("pdf-owner@example.com")
	b, bid := h.register("pdf-reader@example.com")
	h.markContactVerified(aid)
	h.markContactVerified(bid)
	pdf := []byte("%PDF-1.4 identical")
	sha := fmt.Sprintf("%x", sha256.Sum256(pdf))
	image := []byte("verified scan")
	hash := fmt.Sprintf("%x", sha256.Sum256(image))
	stub.set(false, 0, []api.PdfParsePage{{PageNo: 1, Content: "页一", ImageHash: &hash}, {PageNo: 2, Content: "页二"}}, map[string]string{hash: base64.StdEncoding.EncodeToString(image)})
	upload := func(token string) {
		t.Helper()
		if resp := h.do(http.MethodPut, "/v1/blobs/"+sha, token, bytes.NewReader(pdf), nil); resp.StatusCode != 201 {
			t.Fatalf("upload: %d", resp.StatusCode)
		}
	}
	parse := func(token string, first, last, status int) api.PdfParseResult {
		t.Helper()
		var out api.PdfParseResult
		body, _ := json.Marshal(map[string]any{"sha256": sha, "page_from": first, "page_to": last})
		resp := h.do(http.MethodPost, "/v1/materials/pdf/parse", token, bytes.NewReader(body), map[string]string{"Content-Type": "application/json", "X-Zhixin-PDF-Reuse": "1"})
		defer resp.Body.Close()
		code := resp.StatusCode
		if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
			t.Fatal(err)
		}
		if code != status {
			t.Fatalf("parse %d-%d: got %d want %d", first, last, code, status)
		}
		return out
	}
	upload(a)
	if out := parse(a, 1, 1, 200); out.CostPoints != 5 || len(out.Pages) != 1 {
		t.Fatalf("miss: %+v", out)
	}
	if code := h.json(http.MethodPost, "/v1/materials/pdf/parse", a, map[string]any{"sha256": sha, "page_from": 1, "page_to": 1}, nil); code != 429 {
		t.Fatalf("cache used without explicit reuse header: %d", code)
	}
	parse(b, 1, 1, 404)
	if _, err := h.stores.Blobs.Stat(t.Context(), bid, hash); err == nil {
		t.Fatal("page image leaked before reuse")
	}
	// 来源账号注销时，另一账号尚未上传原件或取得页图。注销不能清除共享解析结果。
	if code := h.json(http.MethodDelete, "/v1/me", a, map[string]string{"password": "password1"}, nil); code != http.StatusNoContent {
		t.Fatalf("delete source account: %d", code)
	}
	if code := h.json(http.MethodGet, "/v1/me", a, nil, nil); code != http.StatusUnauthorized {
		t.Fatalf("deleted account session: %d", code)
	}
	parse(b, 1, 1, 404)
	upload(b)
	// Only five points (1 page) remain, so reserving both pages would fail.
	out := parse(b, 1, 2, 200)
	if len(out.Pages) != 2 || out.Pages[0].Content != "页一" || out.Pages[1].Content != "页二" || out.CostPoints != 5 || stub.callCount() != 2 || stub.lastRequest().pageFrom != "2" || stub.lastRequest().pageTo != "2" {
		t.Fatalf("partial: %+v calls=%d", out, stub.callCount())
	}
	if out.Pages[0].ImageHash == nil || *out.Pages[0].ImageHash != hash {
		t.Fatal("missing image on cache hit")
	}
	stub.set(true, 0, nil, nil)
	if got := parse(b, 1, 2, 200); got.CostPoints != 0 || len(got.Pages) != 2 || stub.callCount() != 2 {
		t.Fatalf("free hit at quota limit: %+v", got)
	}
	if got := parse(b, 1, 1, 200); got.CostPoints != 0 || len(got.Pages) != 1 || got.Pages[0].Content != "页一" {
		t.Fatalf("shared result deleted with owner: %+v", got)
	}
	if got := parse(b, 2, 2, 200); got.CostPoints != 0 || len(got.Pages) != 1 {
		t.Fatal(got)
	}
	resp := h.do(http.MethodGet, "/v1/blobs/"+hash, b, nil, nil)
	raw, err := io.ReadAll(resp.Body)
	if err != nil || resp.StatusCode != 200 || !bytes.Equal(raw, image) {
		t.Fatalf("receiver image: status=%d err=%v", resp.StatusCode, err)
	}
	if stub.callCount() != 2 {
		t.Fatal("unexpected upstream request")
	}
}
