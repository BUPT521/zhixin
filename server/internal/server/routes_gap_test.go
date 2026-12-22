package server

import (
	"bytes"
	"context"
	"errors"
	"net/http"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// TestAPIKeyListShowsOnlyCurrentAccount 核对密钥列表这条路由：签发之后列出来，
// 前缀与名字可辨认、明文不再出现；别的账号看不到这把密钥；撤销之后仍然列出但
// 标记为已撤销（ADR-0063）。
func TestAPIKeyListShowsOnlyCurrentAccount(t *testing.T) {
	h := newHarness(t, nil)
	token := h.signUp("keylist@b.cn")
	keyID, plain := issueKey(t, h, token, "脚本")

	var list api.ApiKeyList
	if code := h.json("GET", "/v1/me/api-keys", token, nil, &list); code != http.StatusOK {
		t.Fatalf("list keys: %d", code)
	}
	if len(list.Keys) != 1 {
		t.Fatalf("列表应只有刚签发的一把，得到 %+v", list.Keys)
	}
	item := list.Keys[0]
	if item.Id != keyID || item.Name != "脚本" || item.Revoked || item.LastUsedAt != nil {
		t.Fatalf("列表字段不对：%+v", item)
	}
	if item.Prefix == "" || !strings.HasPrefix(plain, item.Prefix) {
		t.Fatalf("列表应只给前缀且与明文一致：%+v / %q", item, plain)
	}
	if strings.Contains(string(mustJSON(t, list)), plain) {
		t.Fatal("列表不能包含密钥明文")
	}

	other := h.signUp("keylist-other@b.cn")
	var otherList api.ApiKeyList
	if code := h.json("GET", "/v1/me/api-keys", other, nil, &otherList); code != http.StatusOK || len(otherList.Keys) != 0 {
		t.Fatalf("另一个账号不应看到这把密钥：%d %+v", code, otherList.Keys)
	}

	if code := h.json("DELETE", "/v1/me/api-keys/"+keyID, token, nil, nil); code != http.StatusNoContent {
		t.Fatalf("revoke: %d", code)
	}
	if code := h.json("GET", "/v1/me/api-keys", token, nil, &list); code != http.StatusOK ||
		len(list.Keys) != 1 || !list.Keys[0].Revoked {
		t.Fatalf("撤销之后应仍列出并标记已撤销：%d %+v", code, list.Keys)
	}
}

// TestIdentityVerificationConfirm 核对确认登录方式的完整链路：发码、用邮件里的
// 验证码确认、账号从此视为已验证；同一枚码不能再用第二次，别的账号的登录方式
// 编号按不存在处理。
func TestIdentityVerificationConfirm(t *testing.T) {
	h := newHarness(t, nil)
	token, _ := h.seedAccount("confirm@b.cn", false)
	identityID := h.identityID(t, token, false)

	if code := h.json("POST", "/v1/me/identities/"+identityID+"/verification", token, nil, nil); code != http.StatusNoContent {
		t.Fatalf("request verification code: %d", code)
	}
	code := h.mail.codeFor(t, "confirm@b.cn")
	if got := h.json("POST", "/v1/me/identities/"+identityID+"/verification/confirm", token,
		map[string]string{"code": code}, nil); got != http.StatusNoContent {
		t.Fatalf("confirm with mailed code: %d", got)
	}
	h.identityID(t, token, true)

	// 验证码只能消费一次。
	var p problem
	if got := h.json("POST", "/v1/me/identities/"+identityID+"/verification/confirm", token,
		map[string]string{"code": code}, &p); got != http.StatusBadRequest || p.Code != string(httpx.CodeInvalidCode) {
		t.Fatalf("重复确认应回 400 invalid_code，得到 %d %+v", got, p)
	}

	// 别的账号拿不到这个登录方式。
	other := h.signUp("confirm-other@b.cn")
	if got := h.json("POST", "/v1/me/identities/"+identityID+"/verification/confirm", other,
		map[string]string{"code": "123456"}, nil); got != http.StatusNotFound {
		t.Fatalf("别的账号确认应回 404，得到 %d", got)
	}
}

// identityID 返回账号的第一个登录方式编号，并核对当前确认状态。
func (h *harness) identityID(t *testing.T, token string, wantVerified bool) string {
	t.Helper()
	var me struct {
		Identities []struct {
			Id       string `json:"id"`
			Verified bool   `json:"verified"`
		} `json:"identities"`
	}
	if code := h.json("GET", "/v1/me", token, nil, &me); code != http.StatusOK || len(me.Identities) != 1 {
		t.Fatalf("me: %d %+v", code, me)
	}
	if me.Identities[0].Verified != wantVerified {
		t.Fatalf("登录方式确认状态应为 %v：%+v", wantVerified, me.Identities[0])
	}
	return me.Identities[0].Id
}

// TestBlobExistsBatchRoute 核对批量查询附件是否已上传：只返回当前账号已存在的
// 哈希，未上传的与别的账号的不算；空数组、非法哈希与多余字段在 400 停下。
func TestBlobExistsBatchRoute(t *testing.T) {
	h := newHarness(t, nil)
	owner := h.signUp("exists@b.cn")
	data := []byte("attachment bytes for exists check")
	sha := blobSHA(data)
	if resp := h.do(http.MethodPut, "/v1/blobs/"+sha, owner, bytes.NewReader(data), nil); resp.StatusCode != http.StatusCreated {
		t.Fatalf("upload blob: %d", resp.StatusCode)
	}

	var result api.BlobExistsResult
	if code := h.json("POST", "/v1/blobs/exists", owner,
		map[string]any{"hashes": []string{sha, strings.Repeat("0", 64)}}, &result); code != http.StatusOK {
		t.Fatalf("exists: %d", code)
	}
	if len(result.Existing) != 1 || result.Existing[0] != sha {
		t.Fatalf("应只返回已存在的那个哈希：%+v", result.Existing)
	}

	// 账号隔离：别的账号没有上传过这个附件。
	other := h.signUp("exists-other@b.cn")
	if code := h.json("POST", "/v1/blobs/exists", other,
		map[string]any{"hashes": []string{sha}}, &result); code != http.StatusOK || len(result.Existing) != 0 {
		t.Fatalf("别的账号不应看到这个附件：%d %+v", code, result.Existing)
	}

	for name, body := range map[string]any{
		"空数组":   map[string]any{"hashes": []string{}},
		"大写哈希":  map[string]any{"hashes": []string{strings.ToUpper(sha)}},
		"过短哈希":  map[string]any{"hashes": []string{"abc"}},
		"未知字段":  map[string]any{"hashes": []string{sha}, "extra": true},
		"哈希类型错": map[string]any{"hashes": "not-an-array"},
	} {
		var p problem
		if code := h.json("POST", "/v1/blobs/exists", owner, body, &p); code != http.StatusBadRequest {
			t.Fatalf("%s 应回 400，得到 %d %+v", name, code, p)
		}
	}
}

// TestQuotaPurchaseRoutesWithoutProduct 核对没有配置即刻收商品时的购买入口：
// 概览返回空对象而不是 503，购买请求回 503 unavailable，客户端据此隐藏入口。
func TestQuotaPurchaseRoutesWithoutProduct(t *testing.T) {
	h := newHarness(t, nil)
	token, _ := h.seedAccount("purchase@b.cn", true)

	var overview api.QuotaPurchaseOverview
	if code := h.json("GET", "/v1/me/model-quota-purchases", token, nil, &overview); code != http.StatusOK {
		t.Fatalf("overview: %d", code)
	}
	if overview.Product != nil || overview.BalancePoints != 0 || overview.BalanceUnavailable != nil {
		t.Fatalf("没有商品时概览不应带商品或余额，得到 %+v", overview)
	}

	p := readProblem(t, h.do("POST", "/v1/me/model-quota-purchases", token,
		strings.NewReader("{}"), map[string]string{"Content-Type": "application/json"}))
	if p.Status != http.StatusServiceUnavailable || p.Code != string(httpx.CodeUnavailable) {
		t.Fatalf("没有商品时购买应回 503 unavailable，得到 %+v", p)
	}
}

// TestReadyzReportsDependencyFailure 核对依赖不可达时的就绪检查：回 503
// unavailable 的 problem 体而不是 500，负载均衡与部署脚本按状态码判断。
func TestReadyzReportsDependencyFailure(t *testing.T) {
	h := newHarnessWithStores(t, nil, func(stores *Stores) {
		stores.Ready = func(context.Context) error { return errors.New("database unreachable") }
	})
	p := readProblem(t, h.do("GET", "/readyz", "", nil, nil))
	if p.Status != http.StatusServiceUnavailable || p.Code != string(httpx.CodeUnavailable) {
		t.Fatalf("依赖失败应回 503 unavailable，得到 %+v", p)
	}
}

// TestAdminBindingErrorsKeepAdminGuard 核对管理路由的绑定错误也经过管理鉴权：
// 没有令牌时即使参数非法也先回 401，不能借参数错误探出路由存在；带令牌时按
// 400 invalid_request 返回，页面据此提示参数问题。
func TestAdminBindingErrorsKeepAdminGuard(t *testing.T) {
	h := newHarness(t, map[string]string{"ZHIXIN_ADMIN_TOKEN": testAdminToken})

	var p problem
	if code := h.json("GET", "/admin/v1/retention?days=abc", "", nil, &p); code != http.StatusUnauthorized ||
		p.Code != string(httpx.CodeUnauthorized) {
		t.Fatalf("没有管理令牌时应先回 401，得到 %d %+v", code, p)
	}
	p = problem{}
	if code := h.json("GET", "/admin/v1/retention?days=abc", testAdminToken, nil, &p); code != http.StatusBadRequest ||
		p.Code != string(httpx.CodeInvalidRequest) {
		t.Fatalf("参数绑定失败应回 400 invalid_request，得到 %d %+v", code, p)
	}
}
