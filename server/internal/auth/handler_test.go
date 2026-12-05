package auth

import (
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"strings"
	"testing"
	"time"

	"golang.org/x/time/rate"

	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/ratelimit"
	"github.com/BUPT521/zhixin/server/internal/testutil"
)

// testMaxJSON 是契约里普通 JSON 请求体的上限，够本包用例使用。
const testMaxJSON = 1 << 20

// api 只接本包的路由；其余路由没有覆盖，被调用时会 panic。
type testAPI struct {
	testutil.Base
	h *Handler
}

func (a testAPI) PostV1AuthRegister(w http.ResponseWriter, r *http.Request) { a.h.Register(w, r) }
func (a testAPI) PostV1AuthRegisterVerification(w http.ResponseWriter, r *http.Request) {
	a.h.RequestRegisterVerification(w, r)
}
func (a testAPI) PostV1AuthLogin(w http.ResponseWriter, r *http.Request)   { a.h.Login(w, r) }
func (a testAPI) PostV1AuthRefresh(w http.ResponseWriter, r *http.Request) { a.h.Refresh(w, r) }
func (a testAPI) PostV1AuthLogout(w http.ResponseWriter, r *http.Request)  { a.h.Logout(w, r) }
func (a testAPI) PostV1MeIdentitiesIdVerification(w http.ResponseWriter, r *http.Request, id string) {
	a.h.RequestIdentityVerification(w, r, id)
}
func (a testAPI) PostV1MeIdentitiesIdVerificationConfirm(w http.ResponseWriter, r *http.Request, id string) {
	a.h.ConfirmIdentityVerification(w, r, id)
}
func (a testAPI) PostV1AuthPasswordForgot(w http.ResponseWriter, r *http.Request) {
	a.h.ForgotPassword(w, r)
}
func (a testAPI) PostV1AuthPasswordReset(w http.ResponseWriter, r *http.Request) {
	a.h.ResetPassword(w, r)
}
func (a testAPI) GetV1Me(w http.ResponseWriter, r *http.Request)    { a.h.Me(w, r) }
func (a testAPI) DeleteV1Me(w http.ResponseWriter, r *http.Request) { a.h.DeleteMe(w, r) }
func (a testAPI) GetV1MeApiKeys(w http.ResponseWriter, r *http.Request) {
	a.h.ListAPIKeys(w, r)
}
func (a testAPI) PostV1MeApiKeys(w http.ResponseWriter, r *http.Request) {
	a.h.CreateAPIKey(w, r)
}
func (a testAPI) DeleteV1MeApiKeysId(w http.ResponseWriter, r *http.Request, id string) {
	a.h.RevokeAPIKey(w, r, id)
}
func (a testAPI) DeleteV1MeApiKeys(w http.ResponseWriter, r *http.Request) {
	a.h.RevokeAllAPIKeys(w, r)
}

// newTestServer 装配本包处理器与鉴权中间件；限流在这里关掉，由 server 包统一测。
func newTestServer(t *testing.T) *testutil.Client {
	t.Helper()
	c, _, _ := newTestServerWithMail(t)
	return c
}

// handlerMailer 是处理器用例共用的假发信器：注册、确认登录方式与找回密码都往里
// 投递，用例从最后一条取出验证码。每个构造函数开头清空，验证码不会串到下一个用例。
var handlerMailer = &fakeMailer{}

// resetHandlerMailer 清掉上一个用例投递的邮件。
func resetHandlerMailer() *fakeMailer {
	handlerMailer.sent = nil
	handlerMailer.err = nil
	return handlerMailer
}

func newTestServerWithMail(t *testing.T) (*testutil.Client, *fakeMailer, *Service) {
	t.Helper()
	svc := NewService(NewMemoryStore(), time.Hour, 24*time.Hour)
	mail := resetHandlerMailer()
	svc.ConfigureCodes(NewSenders(mail), []byte("test-secret"), 10*time.Minute, time.Minute)
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	return testutil.NewClient(t, testutil.NewServer(
		testAPI{h: NewHandler(svc, log, testMaxJSON, nil, nil, nil, httpx.RemoteHost)},
		Middleware(svc, log),
	)), mail, svc
}

// registerAccount 走完注册的两步：先向邮箱发注册验证码，再用邮件里的验证码注册；
// 返回注册响应里的访问令牌。
func registerAccount(t *testing.T, c *testutil.Client, email, password string) string {
	t.Helper()
	if code := c.JSON(http.MethodPost, "/v1/auth/register/verification", "",
		map[string]string{"identifier": email}, nil); code != http.StatusNoContent {
		t.Fatalf("request register code %s: %d", email, code)
	}
	var tok struct {
		AccessToken string `json:"access_token"`
	}
	if code := c.JSON(http.MethodPost, "/v1/auth/register", "", map[string]string{
		"identifier": email, "password": password, "code": handlerMailer.lastCode(t),
	}, &tok); code != http.StatusCreated {
		t.Fatalf("register %s: %d", email, code)
	}
	return tok.AccessToken
}

// createUnverifiedAccount 直接在存储里写入一个还没有确认邮箱的账号，供用例覆盖
// 旧账号的确认登录方式与找回密码流程：新注册的账号创建时已经确认过邮箱。
func createUnverifiedAccount(t *testing.T, svc *Service, email, password string) {
	t.Helper()
	hash, err := HashPassword(password)
	if err != nil {
		t.Fatalf("hash: %v", err)
	}
	now := time.Now()
	u := User{ID: newID(), PasswordHash: hash, CreatedAt: now}
	ident := Identity{
		ID: newID(), UserID: u.ID, Kind: KindEmail, Identifier: email, CreatedAt: now,
	}
	if err := svc.store.CreateAccount(context.Background(), u, ident); err != nil {
		t.Fatalf("create unverified account: %v", err)
	}
}

func TestHandlerAuthFlow(t *testing.T) {
	c := newTestServer(t)

	var p testutil.Problem
	if code := c.JSON(http.MethodGet, "/v1/me", "", nil, &p); code != http.StatusUnauthorized || p.Code != string(httpx.CodeUnauthorized) {
		t.Fatalf("anonymous /v1/me: %d %+v", code, p)
	}

	// 注册的第一步先向邮箱发码：不存在的邮箱后缀照常受理，格式不对回 400。
	if code := c.JSON(http.MethodPost, "/v1/auth/register/verification", "",
		map[string]string{"identifier": "not-an-email"}, &p); code != http.StatusBadRequest || p.Code != string(httpx.CodeInvalidRequest) {
		t.Fatalf("bad identifier for register code: %d %+v", code, p)
	}
	// 没有验证码的注册在写账号之前就被拒绝。
	if code := c.JSON(http.MethodPost, "/v1/auth/register", "", map[string]string{
		"identifier": "a@b.cn", "password": "password1", "code": "000000",
	}, &p); code != http.StatusBadRequest || p.Code != string(httpx.CodeInvalidCode) {
		t.Fatalf("register without code: %d %+v", code, p)
	}

	token := registerAccount(t, c, "a@b.cn", "password1")
	var me struct {
		Identities []struct {
			Identifier string `json:"identifier"`
			Verified   bool   `json:"verified"`
		} `json:"identities"`
	}
	if code := c.JSON(http.MethodGet, "/v1/me", token, nil, &me); code != http.StatusOK ||
		len(me.Identities) != 1 || me.Identities[0].Identifier != "a@b.cn" || !me.Identities[0].Verified {
		t.Fatalf("me: %d %+v", code, me)
	}
	// 已经注册过的邮箱不再发码，也不接受重复注册。
	if code := c.JSON(http.MethodPost, "/v1/auth/register/verification", "",
		map[string]string{"identifier": "a@b.cn"}, &p); code != http.StatusConflict || p.Code != string(httpx.CodeIdentifierTaken) {
		t.Fatalf("register code for a taken identifier: %d %+v", code, p)
	}
	if code := c.JSON(http.MethodPost, "/v1/auth/register", "", map[string]string{
		"identifier": "a@b.cn", "password": "password1", "code": "000000",
	}, &p); code != http.StatusConflict || p.Code != string(httpx.CodeIdentifierTaken) {
		t.Fatalf("duplicate: %d %+v", code, p)
	}
	if code := c.JSON(http.MethodPost, "/v1/auth/login", "", map[string]string{"identifier": "a@b.cn", "password": "wrong-pass"}, &p); code != http.StatusUnauthorized || p.Code != string(httpx.CodeInvalidCredentials) {
		t.Fatalf("bad login: %d %+v", code, p)
	}
	if code := c.JSON(http.MethodPost, "/v1/auth/login", "", map[string]any{"identifier": "a@b.cn", "password": "password1", "extra": 1}, &p); code != http.StatusBadRequest {
		t.Fatalf("unknown field accepted: %d", code)
	}
	if code := c.JSON(http.MethodPost, "/v1/auth/logout", token, nil, nil); code != http.StatusNoContent {
		t.Fatalf("logout %d", code)
	}
	if code := c.JSON(http.MethodGet, "/v1/me", token, nil, nil); code != http.StatusUnauthorized {
		t.Fatalf("token survived logout: %d", code)
	}
}

// newTestServerWithLoginLimit 装配一个失败预算只有 burst 个令牌的处理器，其他
// 限流照常关闭；令牌不补充，用例不依赖真实时钟。
func newTestServerWithLoginLimit(t *testing.T, burst int) *testutil.Client {
	t.Helper()
	svc := NewService(NewMemoryStore(), time.Hour, 24*time.Hour)
	svc.ConfigureCodes(NewSenders(resetHandlerMailer()), []byte("test-secret"), 10*time.Minute, time.Minute)
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	h := NewHandler(svc, log, testMaxJSON, nil, nil, nil, httpx.RemoteHost)
	h.SetLoginFailLimiter(ratelimit.New(rate.Limit(0), burst, 0))
	return testutil.NewClient(t, testutil.NewServer(
		testAPI{h: h},
		Middleware(svc, log),
	))
}

// TestHandlerDeleteMeRequiresPassword 核对删号要先确认密码：密码错误回 401 且
// 账号仍在，密码正确才回 204 并清空账号。
func TestHandlerDeleteMeRequiresPassword(t *testing.T) {
	c := newTestServer(t)
	var tok struct {
		AccessToken string `json:"access_token"`
	}
	tok.AccessToken = registerAccount(t, c, "a@b.cn", "password1")

	var p testutil.Problem
	if code := c.JSON(http.MethodDelete, "/v1/me", tok.AccessToken, map[string]string{
		"password": "wrong-password",
	}, &p); code != http.StatusUnauthorized || p.Code != string(httpx.CodeInvalidCredentials) {
		t.Fatalf("错密码删号: %d %+v", code, p)
	}
	if code := c.JSON(http.MethodGet, "/v1/me", tok.AccessToken, nil, nil); code != http.StatusOK {
		t.Fatalf("密码错误的删号不应影响账号: %d", code)
	}
	if code := c.JSON(http.MethodDelete, "/v1/me", tok.AccessToken, nil, nil); code != http.StatusBadRequest {
		t.Fatalf("缺请求体应回 400: %d", code)
	}

	if code := c.JSON(http.MethodDelete, "/v1/me", tok.AccessToken, map[string]string{
		"password": "password1",
	}, nil); code != http.StatusNoContent {
		t.Fatalf("对密码删号: %d", code)
	}
	if code := c.JSON(http.MethodGet, "/v1/me", tok.AccessToken, nil, nil); code != http.StatusUnauthorized {
		t.Fatalf("删号之后访问令牌应失效: %d", code)
	}
	if code := c.JSON(http.MethodPost, "/v1/auth/login", "", map[string]string{
		"identifier": "a@b.cn", "password": "password1",
	}, &p); code != http.StatusUnauthorized {
		t.Fatalf("删号之后账号应不存在: %d", code)
	}
}

// TestHandlerLoginFailBudget 核对按账号的登录失败预算：猜错一次扣一个令牌，
// 用完之后在密码校验之前就回 429，正确密码同样被挡。
func TestHandlerLoginFailBudget(t *testing.T) {
	c := newTestServerWithLoginLimit(t, 1)
	registerAccount(t, c, "a@b.cn", "password1")
	var p testutil.Problem
	if code := c.JSON(http.MethodPost, "/v1/auth/login", "", map[string]string{
		"identifier": " A@B.cn ", "password": "wrong-password",
	}, &p); code != http.StatusUnauthorized {
		t.Fatalf("第一次错密码: %d %+v", code, p)
	}
	// 邮箱大小写与两端空白不同也扣同一个桶，超限之后正确密码同样被挡。
	if code := c.JSON(http.MethodPost, "/v1/auth/login", "", map[string]string{
		"identifier": "a@b.cn", "password": "password1",
	}, &p); code != http.StatusTooManyRequests || p.Code != string(httpx.CodeRateLimited) {
		t.Fatalf("预算用尽应回 429: %d %+v", code, p)
	}
}

// TestHandlerDeleteMeFailBudget 核对连续输错删号密码会触发 429，且账号还在。
func TestHandlerDeleteMeFailBudget(t *testing.T) {
	c := newTestServerWithLoginLimit(t, 2)
	var tok struct {
		AccessToken string `json:"access_token"`
	}
	tok.AccessToken = registerAccount(t, c, "a@b.cn", "password1")
	var p testutil.Problem
	for i := 0; i < 2; i++ {
		if code := c.JSON(http.MethodDelete, "/v1/me", tok.AccessToken, map[string]string{
			"password": "wrong-password",
		}, &p); code != http.StatusUnauthorized {
			t.Fatalf("第 %d 次错密码: %d %+v", i+1, code, p)
		}
	}
	if code := c.JSON(http.MethodDelete, "/v1/me", tok.AccessToken, map[string]string{
		"password": "password1",
	}, &p); code != http.StatusTooManyRequests || p.Code != string(httpx.CodeRateLimited) {
		t.Fatalf("预算用尽应回 429: %d %+v", code, p)
	}
	if code := c.JSON(http.MethodGet, "/v1/me", tok.AccessToken, nil, nil); code != http.StatusOK {
		t.Fatalf("限流期间账号应当仍在: %d", code)
	}
}

// TestHandlerCreateAPIKeyFailBudget 核对签发密钥的错误密码也扣按账号的失败预算：
// 连续输错之后即使密码正确也先回 429，期间不签发任何密钥（ADR-0063）。
func TestHandlerCreateAPIKeyFailBudget(t *testing.T) {
	c := newTestServerWithLoginLimit(t, 2)
	var tok struct {
		AccessToken string `json:"access_token"`
	}
	tok.AccessToken = registerAccount(t, c, "a@b.cn", "password1")
	var p testutil.Problem
	for i := 0; i < 2; i++ {
		if code := c.JSON(http.MethodPost, "/v1/me/api-keys", tok.AccessToken, map[string]string{
			"name": "脚本", "password": "wrong-password",
		}, &p); code != http.StatusUnauthorized {
			t.Fatalf("第 %d 次错密码签发: %d %+v", i+1, code, p)
		}
	}
	if code := c.JSON(http.MethodPost, "/v1/me/api-keys", tok.AccessToken, map[string]string{
		"name": "脚本", "password": "password1",
	}, &p); code != http.StatusTooManyRequests || p.Code != string(httpx.CodeRateLimited) {
		t.Fatalf("预算用尽应回 429: %d %+v", code, p)
	}
	var listed struct {
		Keys []map[string]any `json:"keys"`
	}
	if code := c.JSON(http.MethodGet, "/v1/me/api-keys", tok.AccessToken, nil, &listed); code != http.StatusOK || len(listed.Keys) != 0 {
		t.Fatalf("失败与限流期间不应签发密钥：%d %+v", code, listed)
	}
}

// meIdentities 是 /v1/me 的测试视图：只取本文件用得到的字段。
type meIdentities struct {
	UserId     string `json:"user_id"`
	Identities []struct {
		Id         string `json:"id"`
		Kind       string `json:"kind"`
		Identifier string `json:"identifier"`
		Verified   bool   `json:"verified"`
	} `json:"identities"`
}

func TestHandlerIdentityVerificationAndPasswordReset(t *testing.T) {
	c, mail, svc := newTestServerWithMail(t)
	// 注册出来的账号创建时就已经确认过邮箱，这里写一个还没有确认的旧账号，覆盖
	// 确认登录方式与找回密码的流程。
	createUnverifiedAccount(t, svc, "a@b.cn", "password1")
	var tok struct {
		AccessToken string `json:"access_token"`
	}
	if code := c.JSON(http.MethodPost, "/v1/auth/login", "",
		map[string]string{"identifier": "a@b.cn", "password": "password1"}, &tok); code != http.StatusOK {
		t.Fatalf("login unverified account: %d", code)
	}

	var me meIdentities
	if code := c.JSON(http.MethodGet, "/v1/me", tok.AccessToken, nil, &me); code != http.StatusOK ||
		len(me.Identities) != 1 || me.Identities[0].Kind != "email" || me.Identities[0].Verified {
		t.Fatalf("me before verification: %d %+v", code, me)
	}
	identityPath := "/v1/me/identities/" + me.Identities[0].Id + "/verification"
	if code := c.JSON(http.MethodPost, identityPath, tok.AccessToken, nil, nil); code != http.StatusNoContent {
		t.Fatalf("request code: %d", code)
	}
	codeValue := mail.lastCode(t)
	if code := c.JSON(http.MethodPost, identityPath+"/confirm", tok.AccessToken, map[string]string{
		"code": codeValue,
	}, nil); code != http.StatusNoContent {
		t.Fatalf("confirm code: %d", code)
	}
	if code := c.JSON(http.MethodGet, "/v1/me", tok.AccessToken, nil, &me); code != http.StatusOK || !me.Identities[0].Verified {
		t.Fatalf("me after verification: %d %+v", code, me)
	}

	var p testutil.Problem
	if code := c.JSON(http.MethodPost, identityPath+"/confirm", tok.AccessToken, map[string]string{
		"code": "000000",
	}, &p); code != http.StatusBadRequest || p.Code != string(httpx.CodeInvalidCode) {
		t.Fatalf("wrong code: %d %+v", code, p)
	}
	// 别的账号名下的登录方式按不存在处理，不带出别人的联系方式。
	if code := c.JSON(http.MethodPost, "/v1/me/identities/not-mine/verification", tok.AccessToken, nil, &p); code != http.StatusNotFound || p.Code != string(httpx.CodeNotFound) {
		t.Fatalf("foreign identity: %d %+v", code, p)
	}
	if code := c.JSON(http.MethodPost, "/v1/auth/password/forgot", "", map[string]string{
		"identifier": "nobody@example.com",
	}, nil); code != http.StatusNoContent {
		t.Fatalf("forgot for unknown identifier: %d", code)
	}
	if code := c.JSON(http.MethodPost, "/v1/auth/password/forgot", "", map[string]string{
		"identifier": "a@b.cn",
	}, nil); code != http.StatusNoContent {
		t.Fatalf("forgot: %d", code)
	}
	resetCode := mail.lastCode(t)
	if code := c.JSON(http.MethodPost, "/v1/auth/password/reset", "", map[string]string{
		"identifier": "a@b.cn", "code": resetCode, "new_password": "password2",
	}, nil); code != http.StatusNoContent {
		t.Fatalf("reset: %d", code)
	}
	if code := c.JSON(http.MethodGet, "/v1/me", tok.AccessToken, nil, nil); code != http.StatusUnauthorized {
		t.Fatalf("old session survived reset: %d", code)
	}
	if code := c.JSON(http.MethodPost, "/v1/auth/login", "", map[string]string{
		"identifier": "a@b.cn", "password": "password2",
	}, &tok); code != http.StatusOK {
		t.Fatalf("login with new password: %d", code)
	}
}

// TestHandlerAPIKeysFlow 走一遍契约：签发要求当前密码，明文只在签发时返回，列表
// 只给前缀与状态，撤销之后 404，未登录 401，用密钥调用账号接口 403（ADR-0063）。
func TestHandlerAPIKeysFlow(t *testing.T) {
	c := newTestServer(t)
	var tok struct {
		AccessToken string `json:"access_token"`
	}
	tok.AccessToken = registerAccount(t, c, "keys@b.cn", "password1")

	// 短期凭据不能直接换长期凭据：密码错了不签发，也不返回明文。
	var bad testutil.Problem
	if code := c.JSON(http.MethodPost, "/v1/me/api-keys", tok.AccessToken,
		map[string]string{"name": "脚本", "password": "wrong-pass"}, &bad); code != http.StatusUnauthorized ||
		bad.Code != string(httpx.CodeInvalidCredentials) {
		t.Fatalf("密码错误应回 401 invalid_credentials，得到 %d %+v", code, bad)
	}

	var created struct {
		ID        string    `json:"id"`
		Name      string    `json:"name"`
		Prefix    string    `json:"prefix"`
		Key       string    `json:"key"`
		CreatedAt time.Time `json:"created_at"`
	}
	if code := c.JSON(http.MethodPost, "/v1/me/api-keys", tok.AccessToken,
		map[string]string{"name": "脚本", "password": "password1"}, &created); code != http.StatusCreated {
		t.Fatalf("create: %d", code)
	}
	if !strings.HasPrefix(created.Key, APIKeyPrefix) || created.ID == "" || created.Name != "脚本" {
		t.Fatalf("签发结果不对：%+v", created)
	}
	if created.Prefix != created.Key[:apiKeyPrefixLength] {
		t.Fatalf("前缀应取自密钥：%q %q", created.Prefix, created.Key)
	}

	// 列表里只有前缀，没有明文与摘要。
	resp := c.Do(http.MethodGet, "/v1/me/api-keys", tok.AccessToken, nil, nil)
	var listed struct {
		Keys []map[string]any `json:"keys"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&listed); err != nil {
		t.Fatalf("decode list: %v", err)
	}
	resp.Body.Close()
	if len(listed.Keys) != 1 {
		t.Fatalf("列表应有 1 把，得到 %d", len(listed.Keys))
	}
	item := listed.Keys[0]
	if _, ok := item["key"]; ok {
		t.Fatal("列表不应返回明文密钥")
	}
	if item["revoked"] != false || item["prefix"] != created.Prefix {
		t.Fatalf("列表项不对：%+v", item)
	}

	// 密钥不能用来管理密钥。
	if code := c.JSON(http.MethodPost, "/v1/me/api-keys", created.Key,
		map[string]string{"name": "越界", "password": "password1"}, nil); code != http.StatusForbidden {
		t.Fatalf("密钥调用账号接口应回 403，得到 %d", code)
	}

	if code := c.JSON(http.MethodDelete, "/v1/me/api-keys/"+created.ID, tok.AccessToken, nil, nil); code != http.StatusNoContent {
		t.Fatalf("revoke: %d", code)
	}
	if code := c.JSON(http.MethodDelete, "/v1/me/api-keys/"+created.ID, tok.AccessToken, nil, nil); code != http.StatusNotFound {
		t.Fatalf("重复撤销应回 404，得到 %d", code)
	}
	if code := c.JSON(http.MethodGet, "/v1/me/api-keys", "", nil, nil); code != http.StatusUnauthorized {
		t.Fatalf("未登录应回 401，得到 %d", code)
	}
}

// TestHandlerRevokeAllAPIKeys 核对撤销全部的接口：密钥自己不能调用它，登录令牌
// 调用之后列表里每一把都标记为已撤销，重复调用仍然回 204（ADR-0063）。
func TestHandlerRevokeAllAPIKeys(t *testing.T) {
	c := newTestServer(t)
	var tok struct {
		AccessToken string `json:"access_token"`
	}
	tok.AccessToken = registerAccount(t, c, "revoke-all@b.cn", "password1")
	var keys []string
	for _, name := range []string{"甲", "乙"} {
		var created struct {
			Key string `json:"key"`
		}
		if code := c.JSON(http.MethodPost, "/v1/me/api-keys", tok.AccessToken,
			map[string]string{"name": name, "password": "password1"}, &created); code != http.StatusCreated {
			t.Fatalf("create %s: %d", name, code)
		}
		keys = append(keys, created.Key)
	}

	if code := c.JSON(http.MethodDelete, "/v1/me/api-keys", keys[0], nil, nil); code != http.StatusForbidden {
		t.Fatalf("密钥调用撤销全部应回 403，得到 %d", code)
	}
	if code := c.JSON(http.MethodDelete, "/v1/me/api-keys", tok.AccessToken, nil, nil); code != http.StatusNoContent {
		t.Fatalf("撤销全部：%d", code)
	}
	var listed struct {
		Keys []struct {
			Revoked bool `json:"revoked"`
		} `json:"keys"`
	}
	if code := c.JSON(http.MethodGet, "/v1/me/api-keys", tok.AccessToken, nil, &listed); code != http.StatusOK {
		t.Fatalf("list: %d", code)
	}
	if len(listed.Keys) != 2 {
		t.Fatalf("列表应有 2 把，得到 %d", len(listed.Keys))
	}
	for _, item := range listed.Keys {
		if !item.Revoked {
			t.Fatalf("撤销全部之后应全部标记为已撤销：%+v", listed.Keys)
		}
	}
	if code := c.JSON(http.MethodDelete, "/v1/me/api-keys", tok.AccessToken, nil, nil); code != http.StatusNoContent {
		t.Fatalf("重复撤销全部应回 204，得到 %d", code)
	}
}
