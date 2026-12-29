package server

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
)

// pdfUpstreamStub 模拟按页精细解析上游，记录收到的请求头与原始字节。
type pdfUpstreamStub struct {
	mu            sync.Mutex
	fail          bool
	costMicroYuan int64
	pages         []api.PdfParsePage
	images        map[string]string
	calls         int
	pageFrom      string
	pageTo        string
	sha256        string
	authorization string
	documentTitle string
	body          []byte
}

func (s *pdfUpstreamStub) set(fail bool, costMicroYuan int64, pages []api.PdfParsePage, images map[string]string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.fail = fail
	s.costMicroYuan = costMicroYuan
	s.pages = pages
	s.images = images
}

func (s *pdfUpstreamStub) handle(w http.ResponseWriter, r *http.Request) {
	body, _ := io.ReadAll(r.Body)
	s.mu.Lock()
	s.calls++
	s.pageFrom = r.Header.Get("X-Page-From")
	s.pageTo = r.Header.Get("X-Page-To")
	s.sha256 = r.Header.Get("X-Content-SHA256")
	s.authorization = r.Header.Get("Authorization")
	s.documentTitle = r.Header.Get("X-Document-Title")
	s.body = body
	fail := s.fail
	cost := s.costMicroYuan
	pages := append([]api.PdfParsePage(nil), s.pages...)
	images := s.images
	s.mu.Unlock()

	if fail {
		http.Error(w, "parser error", http.StatusInternalServerError)
		return
	}
	payload := map[string]any{
		// 上游仍可能带有旧字段，服务端只读取 pages、images 与 cost_micro_yuan。
		"title":           "上游标题不应出现在响应中",
		"outline_json":    `[{"title":"旧目录","page":1}]`,
		"page_count":      999,
		"pages":           pages,
		"cost_micro_yuan": cost,
	}
	if images != nil {
		payload["images"] = images
	}
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(payload)
}

func (s *pdfUpstreamStub) callCount() int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.calls
}

type pdfUpstreamRequest struct {
	pageFrom      string
	pageTo        string
	sha256        string
	authorization string
	documentTitle string
	body          []byte
}

func (s *pdfUpstreamStub) lastRequest() pdfUpstreamRequest {
	s.mu.Lock()
	defer s.mu.Unlock()
	return pdfUpstreamRequest{
		pageFrom:      s.pageFrom,
		pageTo:        s.pageTo,
		sha256:        s.sha256,
		authorization: s.authorization,
		documentTitle: s.documentTitle,
		body:          append([]byte(nil), s.body...),
	}
}

func TestPDFFineParseAndSharedPointsQuota(t *testing.T) {
	pdfBytes := []byte("%PDF-1.4\nfake-content")
	sum := sha256.Sum256(pdfBytes)
	pdfSHA := hex.EncodeToString(sum[:])

	// 1. 未配置解析后端时，合法请求返回 503，不扣减积分。
	hDisabled := newHarness(t, map[string]string{
		"ZHIXIN_ADMIN_TOKEN":           testAdminToken,
		"ZHIXIN_LLM_DAILY_FREE_POINTS": "40",
	})
	tokDisabled := hDisabled.signUp("pdf-disabled@b.cn")
	if resp := hDisabled.do(http.MethodPut, "/v1/blobs/"+pdfSHA, tokDisabled, bytes.NewReader(pdfBytes), nil); resp.StatusCode != http.StatusCreated {
		t.Fatalf("upload pdf blob: %d", resp.StatusCode)
	}
	var p problem
	if code := hDisabled.json(http.MethodPost, "/v1/materials/pdf/parse", tokDisabled, map[string]any{
		"sha256": pdfSHA, "page_from": 2, "page_to": 3,
	}, &p); code != http.StatusServiceUnavailable || p.Code != "unavailable" {
		t.Fatalf("unconfigured pdf parser should return 503 unavailable, got %d %+v", code, p)
	}
	var q0 api.LLMQuota
	hDisabled.json(http.MethodGet, "/v1/llm/quota", tokDisabled, nil, &q0)
	if q0.UsedPoints != 0 || q0.PdfUsedPoints != 0 {
		t.Fatalf("503 should not consume points: %+v", q0)
	}

	// 请求只接受 sha256、page_from、page_to；旧字段、缺失页范围与非法页码都返回 400，
	// 且这些校验发生在解析后端配置检查之前，同样不扣分。
	badRequests := map[string]map[string]any{
		"missing page_from":       {"sha256": pdfSHA, "page_to": 2},
		"missing page_to":         {"sha256": pdfSHA, "page_from": 1},
		"page_from zero":          {"sha256": pdfSHA, "page_from": 0, "page_to": 2},
		"page_to over 5000":       {"sha256": pdfSHA, "page_from": 4999, "page_to": 5001},
		"page_from over page_to":  {"sha256": pdfSHA, "page_from": 3, "page_to": 2},
		"invalid sha256":          {"sha256": strings.Repeat("A", 64), "page_from": 1, "page_to": 1},
		"removed title":           {"sha256": pdfSHA, "page_from": 1, "page_to": 1, "title": "旧标题字段"},
		"removed estimated_pages": {"sha256": pdfSHA, "page_from": 1, "page_to": 1, "estimated_pages": 1},
	}
	for name, body := range badRequests {
		if code := hDisabled.json(http.MethodPost, "/v1/materials/pdf/parse", tokDisabled, body, &p); code != http.StatusBadRequest || p.Code != "invalid_request" {
			t.Fatalf("%s should return 400 invalid_request, got %d %+v", name, code, p)
		}
	}
	hDisabled.json(http.MethodGet, "/v1/llm/quota", tokDisabled, nil, &q0)
	if q0.UsedPoints != 0 || q0.PdfUsedPoints != 0 {
		t.Fatalf("400 responses should not consume points: %+v", q0)
	}

	// 2. 配置上游解析服务，核对按页精细解析、额度预留与结算口径。
	imageBytes := []byte("page-image-bytes")
	imageSum := sha256.Sum256(imageBytes)
	imageSHA := hex.EncodeToString(imageSum[:])
	orphanImageSHA := strings.Repeat("d", 64)
	label := "第二节"
	stub := &pdfUpstreamStub{}
	upstream := httptest.NewServer(http.HandlerFunc(stub.handle))
	defer upstream.Close()

	h := newHarness(t, map[string]string{
		"ZHIXIN_ADMIN_TOKEN":                testAdminToken,
		"ZHIXIN_LLM_DAILY_FREE_POINTS":      "30",
		"ZHIXIN_PDF_PARSER_PROFILE":         "off",
		"ZHIXIN_PDF_PARSER_URL":             upstream.URL,
		"ZHIXIN_PDF_PARSER_KEY":             "pdf-secret",
		"ZHIXIN_PDF_PARSER_PAGE_MICRO_YUAN": "2000",
	})
	tok, userID := h.register("pdf-user@b.cn")
	h.markContactVerified(userID)

	quotaOf := func() api.LLMQuota {
		t.Helper()
		var q api.LLMQuota
		h.json(http.MethodGet, "/v1/llm/quota", tok, nil, &q)
		return q
	}

	// 请求格式合法但附件尚未上传时返回 404，不调用上游，也不扣分。
	if code := h.json(http.MethodPost, "/v1/materials/pdf/parse", tok, map[string]any{
		"sha256": pdfSHA, "page_from": 2, "page_to": 3,
	}, &p); code != http.StatusNotFound || p.Code != "not_found" {
		t.Fatalf("missing pdf blob should return 404, got %d %+v", code, p)
	}
	if q := quotaOf(); q.UsedPoints != 0 || q.PdfUsedPoints != 0 || stub.callCount() != 0 {
		t.Fatalf("404 should not consume points or call upstream: %+v calls=%d", q, stub.callCount())
	}

	if resp := h.do(http.MethodPut, "/v1/blobs/"+pdfSHA, tok, bytes.NewReader(pdfBytes), nil); resp.StatusCode != http.StatusCreated {
		t.Fatalf("upload pdf blob: %d", resp.StatusCode)
	}
	var preview struct {
		New    int     `json:"new_pages"`
		Reused int     `json:"reused_pages"`
		Points float64 `json:"max_points"`
	}
	if code := h.json("POST", "/v1/materials/pdf/estimate", tok, map[string]any{"sha256": pdfSHA, "page_from": 2, "page_to": 3}, &preview); code != 200 || preview.New != 2 || preview.Reused != 0 || preview.Points != 10 || stub.callCount() != 0 || quotaOf().UsedPoints != 0 {
		t.Fatalf("preview should only verify the original and count misses: %d %+v", code, preview)
	}

	// 上游失败返回 502，释放预留并按失败结算 0。
	stub.set(true, 0, nil, nil)
	if code := h.json(http.MethodPost, "/v1/materials/pdf/parse", tok, map[string]any{
		"sha256": pdfSHA, "page_from": 2, "page_to": 4,
	}, &p); code != http.StatusBadGateway || p.Code != "upstream_failed" {
		t.Fatalf("upstream failure should return 502 upstream_failed, got %d %+v", code, p)
	}
	if q := quotaOf(); q.UsedPoints != 0 || q.PdfUsedPoints != 0 {
		t.Fatalf("upstream failure must settle 0 points: %+v", q)
	}

	// 成功：请求 2..4，上游乱序返回重复页与范围外页，并带旧字段。响应只含 pages
	// 与 cost_points，pages 仅保留 2..4、按页码去重升序，成功三页结算为 15 积分。
	stub.set(false, 99000, []api.PdfParsePage{
		{PageNo: 1, Content: "范围外前页"},
		{PageNo: 4, Content: "第4页", ImageHash: &orphanImageSHA},
		{PageNo: 2, Content: "第2页", Label: &label, ImageHash: &imageSHA},
		{PageNo: 3, Content: "第3页"},
		{PageNo: 2, Content: "重复的第2页"},
		{PageNo: 5, Content: "范围外后页"},
	}, map[string]string{
		imageSHA: base64.StdEncoding.EncodeToString(imageBytes),
	})
	reqBody, _ := json.Marshal(map[string]any{"sha256": pdfSHA, "page_from": 2, "page_to": 4})
	resp := h.do(http.MethodPost, "/v1/materials/pdf/parse", tok, bytes.NewReader(reqBody), map[string]string{"Content-Type": "application/json"})
	raw, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatalf("read parse response: %v", err)
	}
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("POST /v1/materials/pdf/parse: %d %s", resp.StatusCode, raw)
	}
	var keys map[string]json.RawMessage
	if err := json.Unmarshal(raw, &keys); err != nil {
		t.Fatalf("decode parse response keys: %v (%s)", err, raw)
	}
	if len(keys) != 2 {
		t.Fatalf("response should contain only pages and cost_points, got %s", raw)
	}
	if _, ok := keys["pages"]; !ok {
		t.Fatalf("response missing pages: %s", raw)
	}
	if _, ok := keys["cost_points"]; !ok {
		t.Fatalf("response missing cost_points: %s", raw)
	}
	var res api.PdfParseResult
	if err := json.Unmarshal(raw, &res); err != nil {
		t.Fatalf("decode parse response: %v (%s)", err, raw)
	}
	if res.CostPoints != 15 {
		t.Fatalf("3 pages at 5 points/page should settle 15 points, got %+v", res)
	}
	if len(res.Pages) != 3 {
		t.Fatalf("only requested pages should be returned, got %+v", res.Pages)
	}
	for i, wantPage := range []int{2, 3, 4} {
		if res.Pages[i].PageNo != wantPage {
			t.Fatalf("pages should be sorted and de-duplicated, got %+v", res.Pages)
		}
	}
	if res.Pages[0].Content != "第2页" || res.Pages[0].Label == nil || *res.Pages[0].Label != label ||
		res.Pages[0].ImageHash == nil || *res.Pages[0].ImageHash != imageSHA {
		t.Fatalf("in-range page fields: %+v", res.Pages[0])
	}
	if res.Pages[1].Content != "第3页" || res.Pages[1].ImageHash != nil {
		t.Fatalf("page 3 should have no image: %+v", res.Pages[1])
	}
	if res.Pages[2].Content != "第4页" || res.Pages[2].ImageHash != nil {
		t.Fatalf("不可下载的 image_hash 应被清空: %+v", res.Pages[2])
	}

	// 上游收到请求页范围、原 PDF 字节与鉴权头，不再收到 X-Document-Title。
	gotReq := stub.lastRequest()
	if gotReq.pageFrom != "2" || gotReq.pageTo != "4" || gotReq.sha256 != pdfSHA ||
		gotReq.authorization != "Bearer pdf-secret" || gotReq.documentTitle != "" {
		t.Fatalf("upstream headers: %+v", gotReq)
	}
	if !bytes.Equal(gotReq.body, pdfBytes) {
		t.Fatalf("upstream should receive raw pdf bytes, got %q", gotReq.body)
	}
	if stub.callCount() != 2 {
		t.Fatalf("expected one failed and one successful upstream call, got %d", stub.callCount())
	}
	if resp := h.do(http.MethodGet, "/v1/blobs/"+imageSHA, tok, nil, nil); resp.StatusCode != http.StatusOK {
		t.Fatalf("页图应可下载，得到 %d", resp.StatusCode)
	}

	if q := quotaOf(); q.UsedPoints != 15 || q.PdfUsedPoints != 15 || q.FreePoints != 30 {
		t.Fatalf("quota after upstream-cost parse: %+v", q)
	}
	var detail api.AdminAccount
	h.json(http.MethodGet, "/admin/v1/accounts/"+userID, testAdminToken, nil, &detail)
	if detail.Usage == nil || detail.Usage.PdfMicroYuan != 150000 {
		t.Fatalf("admin account usage missing pdf_micro_yuan=150000: %+v", detail.Usage)
	}

	// 上游未报成本时，按过滤后的返回页数 * 每页单价结算：请求 3..4 返回 2 页，
	// 100000 单位 = 10 积分；上游响应里的越界页被过滤。
	stub.set(false, 0, []api.PdfParsePage{
		{PageNo: 5, Content: "越界第5页"},
		{PageNo: 4, Content: "第4页精细结果"},
		{PageNo: 3, Content: "第3页精细结果"},
		{PageNo: 1, Content: "越界第1页"},
	}, nil)
	var fallback api.PdfParseResult
	if code := h.json(http.MethodPost, "/v1/materials/pdf/parse", tok, map[string]any{
		"sha256": pdfSHA, "page_from": 3, "page_to": 4,
	}, &fallback); code != http.StatusOK || fallback.CostPoints != 10 || len(fallback.Pages) != 2 ||
		fallback.Pages[0].PageNo != 3 || fallback.Pages[1].PageNo != 4 {
		t.Fatalf("fallback cost should use filtered page count: %d %+v", code, fallback)
	}
	gotReq = stub.lastRequest()
	if gotReq.pageFrom != "3" || gotReq.pageTo != "4" {
		t.Fatalf("upstream should receive X-Page-From=3 X-Page-To=4, got %+v", gotReq)
	}
	if q := quotaOf(); q.UsedPoints != 25 || q.PdfUsedPoints != 25 {
		t.Fatalf("quota after per-page fallback parse: %+v", q)
	}

	// 过滤后没有页且上游无成本时结算 0；pages 以空数组返回而不是 null。
	stub.set(false, 0, []api.PdfParsePage{
		{PageNo: 2, Content: "范围外页"},
	}, nil)
	reqBody, _ = json.Marshal(map[string]any{"sha256": pdfSHA, "page_from": 1, "page_to": 1})
	resp = h.do(http.MethodPost, "/v1/materials/pdf/parse", tok, bytes.NewReader(reqBody), map[string]string{"Content-Type": "application/json"})
	raw, err = io.ReadAll(resp.Body)
	if err != nil {
		t.Fatalf("read empty parse response: %v", err)
	}
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("empty-range parse: %d %s", resp.StatusCode, raw)
	}
	var emptyKeys map[string]json.RawMessage
	if err := json.Unmarshal(raw, &emptyKeys); err != nil {
		t.Fatalf("decode empty parse response: %v", err)
	}
	if strings.TrimSpace(string(emptyKeys["pages"])) != "[]" {
		t.Fatalf("empty result pages should be [], got %s", emptyKeys["pages"])
	}
	var empty api.PdfParseResult
	if err := json.Unmarshal(raw, &empty); err != nil {
		t.Fatalf("decode empty parse result: %v", err)
	}
	if empty.CostPoints != 0 || len(empty.Pages) != 0 {
		t.Fatalf("empty pages with no upstream cost should settle 0: %+v", empty)
	}
	if q := quotaOf(); q.UsedPoints != 25 || q.PdfUsedPoints != 25 {
		t.Fatalf("empty result should not consume points: %+v", q)
	}

	// 额度拦截按请求页数预留：剩余 5 积分，请求 1..2 需要预留 10 积分（100000 单位），
	// 返回 429 且不调用上游、不扣分。
	callsBeforeBlocked := stub.callCount()
	if code := h.json(http.MethodPost, "/v1/materials/pdf/parse", tok, map[string]any{
		"sha256": pdfSHA, "page_from": 1, "page_to": 2,
	}, &p); code != http.StatusTooManyRequests || p.Code != "quota_exceeded" {
		t.Fatalf("over-quota pdf parse should return 429 quota_exceeded, got %d %+v", code, p)
	}
	if q := quotaOf(); q.UsedPoints != 25 || q.PdfUsedPoints != 25 || stub.callCount() != callsBeforeBlocked {
		t.Fatalf("quota interception must not call upstream or consume points: %+v calls=%d", q, stub.callCount())
	}

	// 恰好剩余 5 积分时，请求单页 2..2 可以成功并按 50000 单位结算 5 积分。
	stub.set(false, 0, []api.PdfParsePage{{PageNo: 2, Content: "第2页单页精细结果"}}, nil)
	var single api.PdfParseResult
	if code := h.json(http.MethodPost, "/v1/materials/pdf/parse", tok, map[string]any{
		"sha256": pdfSHA, "page_from": 2, "page_to": 2,
	}, &single); code != http.StatusOK || single.CostPoints != 5 || len(single.Pages) != 1 || single.Pages[0].PageNo != 2 {
		t.Fatalf("single-page parse at quota boundary: %d %+v", code, single)
	}
	if q := quotaOf(); q.UsedPoints != 30 || q.PdfUsedPoints != 30 {
		t.Fatalf("quota after single-page parse: %+v", q)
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

// TestPDFFineParseTimeout 守住精细解析上游卡住的边界：总超时到期后按上游失败返回
// 502，不扣减积分，也不让请求长期占着账号并发名额。
func TestPDFFineParseTimeout(t *testing.T) {
	pdfBytes := []byte("%PDF-1.4\ntimeout")
	sum := sha256.Sum256(pdfBytes)
	pdfSHA := hex.EncodeToString(sum[:])

	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("X-Page-From") != "1" || r.Header.Get("X-Page-To") != "1" {
			http.Error(w, "missing page range", http.StatusBadRequest)
			return
		}
		time.Sleep(1500 * time.Millisecond)
		w.Header().Set("Content-Type", "application/json")
		fmt.Fprint(w, `{"pages":[{"page_no":1,"content":"慢解析"}],"cost_micro_yuan":2000}`)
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
		"sha256": pdfSHA, "page_from": 1, "page_to": 1,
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
