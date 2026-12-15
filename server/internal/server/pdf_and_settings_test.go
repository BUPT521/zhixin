package server

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"net/http"
	"net/http/httptest"
	"testing"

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
		fmt.Fprint(w, `{
			"title":"线性代数讲义",
			"outline_json":"[{\"title\":\"第一章\",\"page\":1}]",
			"page_count":3,
			"pages":[
				{"page_no":1,"content":"第1页"},
				{"page_no":2,"content":"第2页"},
				{"page_no":3,"content":"第3页"}
			],
			"cost_micro_yuan":6000
		}`)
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

	// 传入 * 清空限制。
	if code := h.json("PUT", "/admin/v1/settings", testAdminToken, map[string]any{
		"register_email_domains": []string{"*"},
	}, &got); code != http.StatusOK || len(got.RegisterEmailDomains) != 0 {
		t.Fatalf("wildcard clear should return empty slice: %d %+v", code, got)
	}
}
