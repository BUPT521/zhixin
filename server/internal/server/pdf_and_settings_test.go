package server

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
)

func TestCloudPDFParseAndSharedPointsQuota(t *testing.T) {
	pdfBytes := []byte("%PDF-1.4\nfake-content")
	sum := sha256.Sum256(pdfBytes)
	pdfSHA := hex.EncodeToString(sum[:])

	// 1. 未配置解析后端时返回 503，不扣减积分。
	hDisabled := newHarness(t, map[string]string{
		"ZHIXIN_ADMIN_TOKEN":           testAdminToken,
		"ZHIXIN_LLM_DAILY_FREE_POINTS": "40",
	})
	tokDisabled := hDisabled.signUp("pdf-disabled@b.cn")
	if resp := hDisabled.do("PUT", "/v1/blobs/"+pdfSHA, tokDisabled, bytes.NewReader(pdfBytes), nil); resp.StatusCode != http.StatusCreated {
		t.Fatalf("upload pdf blob: %d", resp.StatusCode)
	}
	var p problem
	if code := hDisabled.json("POST", "/v1/materials/pdf/parse", tokDisabled, map[string]any{
		"sha256": pdfSHA, "title": "线代讲义", "estimated_pages": 2,
	}, &p); code != http.StatusServiceUnavailable || p.Code != "unavailable" {
		t.Fatalf("unconfigured pdf parser should return 503 unavailable, got %d %+v", code, p)
	}
	var q0 api.LLMQuota
	hDisabled.json("GET", "/v1/llm/quota", tokDisabled, nil, &q0)
	if q0.UsedPoints != 0 || q0.PdfUsedPoints != 0 {
		t.Fatalf("503 should not consume points: %+v", q0)
	}

	// 2. 配置上游解析服务，扣减积分并在 GET /v1/llm/quota 与 /admin/v1/accounts/{id} 中展示分项用量。
	failUpstream := false
	imageBytes := []byte("page-image-bytes")
	imageSum := sha256.Sum256(imageBytes)
	imageSHA := hex.EncodeToString(imageSum[:])
	orphanImageSHA := strings.Repeat("d", 64)
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("X-Content-SHA256") != pdfSHA || r.Header.Get("Authorization") != "Bearer pdf-secret" {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		if failUpstream {
			http.Error(w, "parser error", http.StatusInternalServerError)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprintf(w, `{
			"title":"线性代数讲义",
			"outline_json":"[{\"title\":\"第一章\",\"page\":1}]",
			"page_count":3,
			"pages":[
				{"page_no":1,"content":"第1页"},
				{"page_no":2,"content":"第2页","label":"第一节","image_hash":"%s"},
				{"page_no":3,"content":"第3页","image_hash":"%s"}
			],
			"images":{"%s":"%s"},
			"cost_micro_yuan":6000
		}`, imageSHA, orphanImageSHA, imageSHA, base64.StdEncoding.EncodeToString(imageBytes))
	}))
	defer upstream.Close()

	h := newHarness(t, map[string]string{
		"ZHIXIN_ADMIN_TOKEN":                testAdminToken,
		"ZHIXIN_LLM_DAILY_FREE_POINTS":      "5",
		"ZHIXIN_MICRO_YUAN_PER_POINT":       "2000",
		"ZHIXIN_PDF_PARSER_URL":             upstream.URL,
		"ZHIXIN_PDF_PARSER_KEY":             "pdf-secret",
		"ZHIXIN_PDF_PARSER_PAGE_MICRO_YUAN": "2000",
	})
	tok, userID := h.register("pdf-user@b.cn")
	h.markContactVerified(userID)

	// 缺文件返回 404。
	if code := h.json("POST", "/v1/materials/pdf/parse", tok, map[string]any{"sha256": pdfSHA}, &p); code != http.StatusNotFound {
		t.Fatalf("missing pdf blob should be 404, got %d %+v", code, p)
	}

	if resp := h.do("PUT", "/v1/blobs/"+pdfSHA, tok, bytes.NewReader(pdfBytes), nil); resp.StatusCode != http.StatusCreated {
		t.Fatalf("upload pdf blob: %d", resp.StatusCode)
	}

	// 上游失败返回 502 且记 0 消耗。
	failUpstream = true
	if code := h.json("POST", "/v1/materials/pdf/parse", tok, map[string]any{
		"sha256": pdfSHA, "estimated_pages": 2,
	}, &p); code != http.StatusBadGateway || p.Code != "upstream_failed" {
		t.Fatalf("upstream failure should be 502, got %d %+v", code, p)
	}
	h.json("GET", "/v1/llm/quota", tok, nil, &q0)
	if q0.UsedPoints != 0 || q0.PdfUsedPoints != 0 {
		t.Fatalf("upstream failure must settle 0 points: %+v", q0)
	}

	// 解析成功，实际成本 6000 微元 = 3 积分。
	failUpstream = false
	var res api.PdfParseResult
	if code := h.json("POST", "/v1/materials/pdf/parse", tok, map[string]any{
		"sha256": pdfSHA, "estimated_pages": 2,
	}, &res); code != http.StatusOK || res.PageCount != 3 || res.CostPoints != 3 {
		t.Fatalf("POST /v1/materials/pdf/parse: %d %+v", code, res)
	}
	// 解析后端返回的页图写入账号附件，客户端可按哈希下载；没有字节的页图
	// 哈希被清空，避免客户端下载 404 导致整次导入失败。
	if len(res.Pages) != 3 || res.Pages[1].ImageHash == nil || *res.Pages[1].ImageHash != imageSHA ||
		res.Pages[1].Label == nil || *res.Pages[1].Label != "第一节" {
		t.Fatalf("parsed page image/label: %+v", res.Pages)
	}
	if res.Pages[2].ImageHash != nil {
		t.Fatalf("不可下载的 image_hash 应被清空: %+v", res.Pages[2])
	}
	if resp := h.do(http.MethodGet, "/v1/blobs/"+imageSHA, tok, nil, nil); resp.StatusCode != http.StatusOK {
		t.Fatalf("页图应可下载，得到 %d", resp.StatusCode)
	}
	// 标题超过契约的 200 个字符时拒绝。
	if code := h.json("POST", "/v1/materials/pdf/parse", tok, map[string]any{
		"sha256": pdfSHA, "title": strings.Repeat("题", 201),
	}, &p); code != http.StatusBadRequest || p.Code != "invalid_request" {
		t.Fatalf("标题超长应返回 400: %d %+v", code, p)
	}
	var quota api.LLMQuota
	h.json("GET", "/v1/llm/quota", tok, nil, &quota)
	if quota.UsedPoints != 3 || quota.PdfUsedPoints != 3 || quota.FreePoints != 5 {
		t.Fatalf("quota after pdf parse: %+v", quota)
	}
	var detail api.AdminAccount
	h.json("GET", "/admin/v1/accounts/"+userID, testAdminToken, nil, &detail)
	if detail.Usage == nil || detail.Usage.PdfMicroYuan != 6000 {
		t.Fatalf("admin account usage missing pdf_micro_yuan=6000: %+v", detail.Usage)
	}

	// 剩余免费积分只剩 2，预估 4 页 (8000 微元 > 4000) 应被额度拦截返回 429 quota_exceeded。
	if code := h.json("POST", "/v1/materials/pdf/parse", tok, map[string]any{
		"sha256": pdfSHA, "estimated_pages": 4,
	}, &p); code != http.StatusTooManyRequests || p.Code != "quota_exceeded" {
		t.Fatalf("over-quota pdf parse should return 429, got %d %+v", code, p)
	}
}

func TestAdminSettingsDynamicEmailDomains(t *testing.T) {
	h := newHarness(t, map[string]string{
		"ZHIXIN_ADMIN_TOKEN":            testAdminToken,
		"ZHIXIN_REGISTER_EMAIL_DOMAINS": "bupt.cn",
	})

	var got api.AdminSettings
	if code := h.json("GET", "/admin/v1/settings", testAdminToken, nil, &got); code != http.StatusOK ||
		len(got.RegisterEmailDomains) != 1 || got.RegisterEmailDomains[0] != "bupt.cn" {
		t.Fatalf("initial settings: %d %+v", code, got)
	}

	// 外部域名最初被拒。
	var p problem
	if code := h.json("POST", "/v1/auth/register/verification", "", map[string]string{
		"identifier": "new@tsinghua.edu.cn",
	}, &p); code != http.StatusBadRequest || p.Code != "email_domain_not_allowed" {
		t.Fatalf("expected domain rejection before update: %d %+v", code, p)
	}

	// 管理员热更新域名白名单，无需重启生效。
	if code := h.json("PUT", "/admin/v1/settings", testAdminToken, map[string]any{
		"register_email_domains": []string{"bupt.cn", "@Tsinghua.EDU.CN"},
	}, &got); code != http.StatusOK || len(got.RegisterEmailDomains) != 2 || got.RegisterEmailDomains[1] != "tsinghua.edu.cn" {
		t.Fatalf("update settings: %d %+v", code, got)
	}

	if code := h.json("POST", "/v1/auth/register/verification", "", map[string]string{
		"identifier": "new@tsinghua.edu.cn",
	}, nil); code != http.StatusNoContent {
		t.Fatalf("domain should be allowed live after PUT /admin/v1/settings: %d", code)
	}

	// 非法域名被 400 拒绝。
	if code := h.json("PUT", "/admin/v1/settings", testAdminToken, map[string]any{
		"register_email_domains": []string{"invalid_domain"},
	}, &p); code != http.StatusBadRequest {
		t.Fatalf("invalid domain should return 400, got %d %+v", code, p)
	}

	for _, body := range []map[string]any{{}, {"register_email_domains": nil}} {
		if code := h.json("PUT", "/admin/v1/settings", testAdminToken, body, &p); code != http.StatusBadRequest || p.Code != "invalid_request" {
			t.Fatalf("missing or null list should be rejected: %d %+v", code, p)
		}
	}
	if code := h.json("GET", "/admin/v1/settings", testAdminToken, nil, &got); code != http.StatusOK || len(got.RegisterEmailDomains) != 2 {
		t.Fatalf("invalid updates changed settings: %d %+v", code, got)
	}

	// 传入 * 清空限制。
	if code := h.json("PUT", "/admin/v1/settings", testAdminToken, map[string]any{
		"register_email_domains": []string{"*"},
	}, &got); code != http.StatusOK || len(got.RegisterEmailDomains) != 0 {
		t.Fatalf("wildcard clear should return empty slice: %d %+v", code, got)
	}

	// 条数超过契约的 200 条上限时拒绝。
	many := make([]string, 201)
	for i := range many {
		many[i] = fmt.Sprintf("d%d.cn", i)
	}
	if code := h.json("PUT", "/admin/v1/settings", testAdminToken, map[string]any{
		"register_email_domains": many,
	}, &p); code != http.StatusBadRequest || p.Code != "invalid_request" {
		t.Fatalf("域名条数超限应返回 400: %d %+v", code, p)
	}
}

// TestCloudPDFParseTimeout 守住解析后端卡住的边界：总超时到期后按上游失败返回
// 502，不扣减积分，也不让请求长期占着账号并发名额。
func TestCloudPDFParseTimeout(t *testing.T) {
	pdfBytes := []byte("%PDF-1.4\ntimeout")
	sum := sha256.Sum256(pdfBytes)
	pdfSHA := hex.EncodeToString(sum[:])

	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		time.Sleep(1500 * time.Millisecond)
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"title":"慢解析","outline_json":"[]","page_count":0,"pages":[],"cost_micro_yuan":0}`)
	}))
	defer upstream.Close()

	h := newHarness(t, map[string]string{
		"ZHIXIN_ADMIN_TOKEN":           testAdminToken,
		"ZHIXIN_LLM_DAILY_FREE_POINTS": "40",
		"ZHIXIN_PDF_PARSER_URL":        upstream.URL,
		"ZHIXIN_PDF_PARSER_TIMEOUT":    "1s",
	})
	tok, userID := h.register("pdf-timeout@b.cn")
	h.markContactVerified(userID)
	if resp := h.do(http.MethodPut, "/v1/blobs/"+pdfSHA, tok, bytes.NewReader(pdfBytes), nil); resp.StatusCode != http.StatusCreated {
		t.Fatalf("upload pdf blob: %d", resp.StatusCode)
	}

	var p problem
	start := time.Now()
	if code := h.json(http.MethodPost, "/v1/materials/pdf/parse", tok, map[string]any{
		"sha256": pdfSHA,
	}, &p); code != http.StatusBadGateway || p.Code != "upstream_failed" {
		t.Fatalf("解析超时应返回 502 upstream_failed: %d %+v", code, p)
	}
	if elapsed := time.Since(start); elapsed > 3*time.Second {
		t.Fatalf("超时未按配置生效，耗时 %v", elapsed)
	}
	var quota api.LLMQuota
	h.json(http.MethodGet, "/v1/llm/quota", tok, nil, &quota)
	if quota.UsedPoints != 0 || quota.PdfUsedPoints != 0 {
		t.Fatalf("超时应按失败结算 0: %+v", quota)
	}
}
