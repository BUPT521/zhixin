package server

import (
	"bytes"
	"context"
	"crypto/ed25519"
	"crypto/mldsa"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/testutil/pgtest"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/release"
	"github.com/BUPT521/zhixin/server/internal/store/pg"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

// 本文件只测装配与横切规则：契约路由是否都接上、中间件顺序、401/404/problem
// 体、两类限流与账号删除的扇出。各模块的处理器用例在各自的包里。
type harness struct {
	t      *testing.T
	srv    *httptest.Server
	cfg    config.Config
	stores Stores
	mail   *harnessMailer
}

// harnessMailer 收下发出的邮件，从正文里取出六位验证码。注册、登录与找回
// 密码都经过它，用例用 codeFor 取最近一封发给这个地址的验证码。
type harnessMailer struct {
	mu    sync.Mutex
	codes map[string]string
}

var mailCodePattern = regexp.MustCompile(`\b([0-9]{6})\b`)

func (m *harnessMailer) Send(_ context.Context, to string, message auth.MailMessage) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if match := mailCodePattern.FindStringSubmatch(message.Text); len(match) == 2 {
		if m.codes == nil {
			m.codes = map[string]string{}
		}
		m.codes[to] = match[1]
	}
	return nil
}

// 每封邮件只读一次，避免异步登录发信前读到上一封注册验证码。
func (m *harnessMailer) codeFor(t *testing.T, email string) string {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		m.mu.Lock()
		code := m.codes[email]
		delete(m.codes, email)
		m.mu.Unlock()
		if code != "" {
			return code
		}
		time.Sleep(time.Millisecond)
	}
	t.Fatalf("没有发给 %s 的验证码", email)
	return ""
}

func TestProductionStoresRejectsProductWithoutClient(t *testing.T) {
	cfg := config.Config{NowPay: &config.NowPayConfig{ProductID: "test-product"}}
	_, err := ProductionStores(t.Context(), cfg, &pg.Store{}, objectstore.NewMemory(), nil, slog.Default())
	if err == nil || !strings.Contains(err.Error(), "NowPay client") {
		t.Fatalf("missing payment client: %v", err)
	}
}

func newHarness(t *testing.T, env map[string]string) *harness {
	return newHarnessWithStores(t, env, nil)
}

// newHarnessWithoutMail 装配时不装发信通道，用于核对没有配置发信时的行为。
func newHarnessWithoutMail(t *testing.T, env map[string]string) *harness {
	return newHarnessBuild(t, env, nil, false)
}

// newHarnessWithStores 与 newHarness 相同，另外允许用例在装配之前替换存储，
// 用来把一次请求停在指定步骤上。
func newHarnessWithStores(t *testing.T, env map[string]string, wrap func(*Stores)) *harness {
	return newHarnessBuild(t, env, wrap, true)
}

// newHarnessBuild 是三个构造入口共用的装配：withMail 为假时不装发信通道。
func newHarnessBuild(t *testing.T, env map[string]string, wrap func(*Stores), withMail bool) *harness {
	t.Helper()
	// 用例都从同一个来源地址发请求，默认关掉限流，免得相互干扰；
	// 专门测限流的用例自己把这些变量打开。
	merged := map[string]string{
		"ZHIXIN_AUTH_RATE":              "0",
		"ZHIXIN_REFRESH_RATE":           "0",
		"ZHIXIN_UPLOAD_RATE":            "0",
		"ZHIXIN_CODE_RATE":              "0",
		"ZHIXIN_FEEDBACK_RATE":          "0",
		"ZHIXIN_TELEMETRY_RATE":         "0",
		"ZHIXIN_REGISTER_EMAIL_DOMAINS": "*",
	}
	for k, v := range env {
		merged[k] = v
	}
	env = merged
	cfg, err := config.Load(func(k string) string { return env[k] })
	if err != nil {
		t.Fatal(err)
	}
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	if cfg.AdminToken != "" && len(cfg.SecretKey) == 0 {
		cfg.SecretKey = bytes.Repeat([]byte{7}, 32)
	}
	stores := testStores(t, cfg, log)
	if wrap != nil {
		wrap(&stores)
	}
	// 管理后台的用例会从空目录录入来源和模型，再用普通客户端请求核对配置。
	// 装配同时登记一个停止后台任务、关闭测试服务器的清理：周期任务只随上下文
	// 结束而退出，用例结束时不停下的话，它们会在后续用例运行期间写日志（例如
	// 写进它们的日志缓冲），-race 下报成那些用例的数据竞争。
	ctx, cancel := context.WithCancel(t.Context())
	var mail *harnessMailer
	var mailer auth.Mailer
	if withMail {
		mail = &harnessMailer{}
		mailer = mail
	}
	handler, err := buildWithMailer(ctx, cfg, stores, log, cfg.AdminToken != "", mailer)
	if err != nil {
		cancel()
		t.Fatal(err)
	}
	srv := httptest.NewServer(handler)
	t.Cleanup(func() {
		cancel()
		srv.Close()
	})
	return &harness{t: t, srv: srv, cfg: cfg, stores: stores, mail: mail}
}

func mustBuild(t *testing.T, cfg config.Config, stores Stores, log *slog.Logger) http.Handler {
	t.Helper()
	ctx, cancel := context.WithCancel(t.Context())
	return mustBuildWith(t, cfg, stores, log, ctx, cancel)
}

// mustBuildWith 与 mustBuild 相同，另外要求调用方给出装配时使用的 ctx 与它的
// 撤销函数。Build 会按 ctx 起若干周期任务，其中备份对账在启动时立刻写一条日志；
// 这些 goroutine 只随 ctx 结束而退出，所以用例读完日志之前必须先撤销，否则对账
// 可能还在写日志缓冲，与测试主协程的读取构成数据竞争。
func mustBuildWith(t *testing.T, cfg config.Config, stores Stores, log *slog.Logger, ctx context.Context, cancel context.CancelFunc) http.Handler {
	t.Helper()
	handler, err := Build(ctx, cfg, stores, log)
	if err != nil {
		cancel()
		t.Fatal(err)
	}
	t.Cleanup(cancel)
	return handler
}

// buildAndQuietWithMailer 与 buildQuiet 相同，另外把发信通道换成用例自己给的
// 实现：注册需要邮箱验证码的用例从这里取回验证码。
func buildAndQuietWithMailer(t *testing.T, cfg config.Config, stores Stores, log *slog.Logger, mail auth.Mailer) http.Handler {
	t.Helper()
	handler, release := buildQuietWithMailer(t, cfg, stores, log, mail)
	release()
	return handler
}

// buildQuietWithMailer 与 buildQuiet 相同，另外按调用方给的发信通道装配。
func buildQuietWithMailer(t *testing.T, cfg config.Config, stores Stores, log *slog.Logger, mail auth.Mailer) (http.Handler, func()) {
	t.Helper()
	ctx, cancel := context.WithCancel(t.Context())
	released := false
	release := func() {
		if !released {
			released = true
			cancel()
		}
	}
	t.Cleanup(release)
	handler, err := buildWithMailer(ctx, cfg, stores, log, false, mail)
	if err != nil {
		release()
		t.Fatal(err)
	}
	return handler, release
}

// buildQuiet 装配一个用例用的处理器，并在撤销上下文之后停下启动时的周期任务：
// 这些任务在装配之后随时可能写日志，与用例的断言交错时 -race 会报竞争。release
// 可以重复调用，用例在 t.Cleanup 里再调一次也没有影响。
func buildQuiet(t *testing.T, cfg config.Config, stores Stores, log *slog.Logger) (handler http.Handler, release func()) {
	t.Helper()
	ctx, cancel := context.WithCancel(t.Context())
	released := false
	release = func() {
		if !released {
			released = true
			cancel()
		}
	}
	t.Cleanup(release)
	handler, err := Build(ctx, cfg, stores, log)
	if err != nil {
		release()
		t.Fatal(err)
	}
	return handler, release
}

// logBuffer 是可以给 Build 当日志目的地的缓冲：后台周期任务与用例主协程都会
// 写它、读它，所以每次访问都加同一把锁，-race 不会把这种交错报成数据竞争。
type logBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

// Log 返回写进这个缓冲的 logger，用例把它同时交给 Build 与它的存储。
func (b *logBuffer) Log() *slog.Logger {
	return slog.New(slog.NewTextHandler(b, nil))
}

func (b *logBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.Write(p)
}

func (b *logBuffer) String() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.buf.String()
}

// backgroundQuiet 是撤销上下文之后等待后台写入停止的时长：对账任务可能已经进了
// Reconcile、还停在它的第一句日志之前，撤销本身不会打断它，只有等它走完这一轮。
const backgroundQuiet = 250 * time.Millisecond

// quietAfter 撤销上下文并等后台任务走完，之后才允许读日志缓冲。
func quietAfter(release func()) {
	release()
	time.Sleep(backgroundQuiet)
}

func (h *harness) do(method, path, token string, body io.Reader, hdr map[string]string) *http.Response {
	h.t.Helper()
	req, err := http.NewRequest(method, h.srv.URL+path, body)
	if err != nil {
		h.t.Fatal(err)
	}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	if strings.HasPrefix(path, "/v2/sync/") || path == "/v1/sync/devices" {
		req.Header.Set("X-Schema-Version", fmt.Sprint(ClientSchemaVersion))
	}
	if path == "/v1/llm/embeddings" {
		req.Header.Set("X-Zhixin-Workload", "query")
	}
	for k, v := range hdr {
		req.Header.Set(k, v)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		h.t.Fatal(err)
	}
	h.t.Cleanup(func() { resp.Body.Close() })
	return resp
}

func (h *harness) json(method, path, token string, in any, out any) int {
	h.t.Helper()
	var body io.Reader
	if in != nil {
		b, _ := json.Marshal(in)
		body = bytes.NewReader(b)
	}
	resp := h.do(method, path, token, body, map[string]string{"Content-Type": "application/json"})
	// 收到一个 JSON 值时，服务端可能仍在核对写回结果。读到 HTTP 响应结束后，
	// 下一次请求才能核对本次结算。只检查状态码的调用也要读完响应。
	data, err := io.ReadAll(resp.Body)
	if err != nil {
		h.t.Fatalf("%s %s: read body: %v", method, path, err)
	}
	if out != nil && len(bytes.TrimSpace(data)) != 0 {
		if err := json.Unmarshal(data, out); err != nil {
			h.t.Fatalf("%s %s: decode: %v", method, path, err)
		}
	}
	return resp.StatusCode
}

// configureModel 通过管理接口登记一个来源与一个对外模型，让托管接口有路由
// 可用。调用方要在 newHarness 的 env 里配置 testAdminToken。
func (h *harness) configureModel(baseURL, name string) {
	h.t.Helper()
	if code := h.json("POST", "/admin/v1/providers", testAdminToken, map[string]any{
		"id": "up", "base_url": baseURL, "api_key": "test-key",
	}, nil); code != http.StatusCreated {
		h.t.Fatalf("post provider: %d", code)
	}
	if code := h.json("POST", "/admin/v1/models", testAdminToken, map[string]any{
		"name": name,
		"kind": "chat",
		"routes": []map[string]any{
			{
				"provider_id": "up", "upstream_model": name,
				"input_price": 1000000, "cached_input_price": 1000000, "output_price": 1000000,
			},
		},
	}, nil); code != http.StatusCreated {
		h.t.Fatalf("post model: %d", code)
	}
}

func (h *harness) signUp(email string) string {
	h.t.Helper()
	token, _ := h.register(email)
	return token
}

type problem struct {
	Status    int            `json:"status"`
	Code      string         `json:"code"`
	RequestID string         `json:"request_id"`
	Extra     map[string]any `json:"extra"`
}

func TestHealthAndUnknownRoute(t *testing.T) {
	h := newHarness(t, nil)
	if code := h.json("GET", "/healthz", "", nil, nil); code != 200 {
		t.Fatalf("healthz %d", code)
	}
	var ready struct {
		SchemaVersion       int `json:"schema_version"`
		SyncProtocolVersion int `json:"sync_protocol_version"`
	}
	if h.json("GET", "/readyz", "", nil, &ready); ready.SchemaVersion != ClientSchemaVersion ||
		ready.SyncProtocolVersion != SyncProtocolVersion {
		t.Fatalf("readyz %+v", ready)
	}
	resp := h.do("GET", "/nope", "", nil, nil)
	var p problem
	_ = json.NewDecoder(resp.Body).Decode(&p)
	if resp.StatusCode != 404 || p.Code != "not_found" || p.RequestID == "" {
		t.Fatalf("unknown route: %d %+v", resp.StatusCode, p)
	}
	if ct := resp.Header.Get("Content-Type"); ct != "application/problem+json" {
		t.Fatalf("content type %q", ct)
	}
}

// TestRegisterRestrictsEmailDomains 守住内测期间的注册后缀限制：校外邮箱返回
// 带清单的 400，校内邮箱可以注册，父域在清单里也不放行更长的子域（ADR-0085）。
func TestRegisterRestrictsEmailDomains(t *testing.T) {
	h := newHarness(t, map[string]string{"ZHIXIN_REGISTER_EMAIL_DOMAINS": "bupt.cn"})

	var p problem
	code := h.json("POST", "/v1/auth/register/verification", "",
		map[string]string{"identifier": "outsider@example.com"}, &p)
	if code != http.StatusBadRequest || p.Code != string(httpx.CodeEmailDomainNotAllowed) {
		t.Fatalf("非校内邮箱发注册验证码：%d %+v", code, p)
	}
	if allowed, _ := p.Extra["allowed_domains"].([]any); len(allowed) != 1 || allowed[0] != "bupt.cn" {
		t.Fatalf("拒绝时应带出允许的域名清单，得到 %v", p.Extra)
	}
	// 被挡下的发码不写账号行：用同一个邮箱和密码登录应当得到凭据错误。
	if code := h.json("POST", "/v1/auth/login", "",
		map[string]string{"identifier": "outsider@example.com", "password": "password1"}, nil); code != http.StatusUnauthorized {
		t.Fatalf("被拒绝的注册不应留下可登录的账号：%d", code)
	}

	// 校内邮箱可以注册，更长的子域不因父域在清单里而放行。
	h.register("student@bupt.cn")
	if code := h.json("POST", "/v1/auth/register/verification", "",
		map[string]string{"identifier": "outsider@bupt.cn.example.com"}, &p); code != http.StatusBadRequest {
		t.Fatalf("子域不应因父域在清单里而放行：%d", code)
	}
}

// TestLoginCodeWithoutMailer 守住没配发信时的行为：登录与备份照常，
// 验证码接口回 503，找回密码统一回 503。
func TestLoginCodeWithoutMailer(t *testing.T) {
	h := newHarnessWithoutMail(t, nil)
	token, _ := h.seedAccount("mail@example.com", false)

	var me struct {
		Identities []struct {
			Id       string `json:"id"`
			Kind     string `json:"kind"`
			Verified bool   `json:"verified"`
		} `json:"identities"`
	}
	if code := h.json("GET", "/v1/me", token, nil, &me); code != http.StatusOK ||
		len(me.Identities) != 1 || me.Identities[0].Kind != "email" || me.Identities[0].Verified {
		t.Fatalf("me: %d %+v", code, me)
	}
	var p problem
	if code := h.json("POST", "/v1/auth/login/verification", "", map[string]string{"identifier": "mail@example.com"}, &p); code != http.StatusServiceUnavailable || p.Code != "unavailable" {
		t.Fatalf("request code without mail: %d %+v", code, p)
	}
	if code := h.json("POST", "/v1/auth/password/forgot", "", map[string]string{"identifier": "mail@example.com"}, nil); code != http.StatusServiceUnavailable {
		t.Fatalf("forgot without mail: %d", code)
	}
}

// TestLoginWithEmailCode 守住验证码登录的整条路径：未注册的邮箱不发信、发码之后
// 用邮件里的六位数字换到令牌、同一枚验证码不能再用第二次，邮箱尚未验证的账号
// 需要先重设密码（ADR-0106）。
func TestLoginWithEmailCode(t *testing.T) {
	h := newHarness(t, nil)
	const email = "code@bupt.cn"
	h.register(email)

	var p problem
	if status := h.json("POST", "/v1/auth/login/verification", "",
		map[string]string{"identifier": "nobody@bupt.cn"}, &p); status != http.StatusNoContent {
		t.Fatalf("未注册的邮箱发登录验证码：%d %+v", status, p)
	}
	if status := h.json("POST", "/v1/auth/login/verification", "",
		map[string]string{"identifier": email}, nil); status != http.StatusNoContent {
		t.Fatalf("发登录验证码：%d", status)
	}
	code := h.mail.codeFor(t, email)
	if status := h.json("POST", "/v1/auth/login/verification", "",
		map[string]string{"identifier": email}, &p); status != http.StatusNoContent {
		t.Fatalf("冷却期内重发：%d %+v", status, p)
	}
	if status := h.json("POST", "/v1/auth/login/code", "",
		map[string]string{"identifier": email, "code": "000000"}, &p); status != http.StatusBadRequest || p.Code != "invalid_code" {
		t.Fatalf("验证码不对：%d %+v", status, p)
	}
	var tokens struct {
		AccessToken string `json:"access_token"`
	}
	if status := h.json("POST", "/v1/auth/login/code", "",
		map[string]string{"identifier": email, "code": code, "device_name": "PLK110"}, &tokens); status != http.StatusOK || tokens.AccessToken == "" {
		t.Fatalf("验证码登录：%d %+v", status, tokens)
	}
	if status := h.json("POST", "/v1/auth/login/code", "",
		map[string]string{"identifier": email, "code": code}, &p); status != http.StatusBadRequest || p.Code != "invalid_code" {
		t.Fatalf("同一枚验证码再次登录：%d %+v", status, p)
	}

	// 账号还没有确认过登录方式时，验证码登录要求先重设密码。
	const oldEmail = "old@bupt.cn"
	oldToken, _ := h.seedAccount(oldEmail, false)
	if status := h.json("POST", "/v1/auth/login/verification", "",
		map[string]string{"identifier": oldEmail}, nil); status != http.StatusNoContent {
		t.Fatalf("账号发登录验证码：%d", status)
	}
	if status := h.json("POST", "/v1/auth/login/code", "",
		map[string]string{"identifier": oldEmail, "code": h.mail.codeFor(t, oldEmail)}, &p); status != http.StatusForbidden || p.Code != "contact_unverified" {
		t.Fatalf("账号验证码登录：%d", status)
	}
	var me struct {
		Identities []struct {
			Verified bool `json:"verified"`
		} `json:"identities"`
	}
	if status := h.json("GET", "/v1/me", oldToken, nil, &me); status != http.StatusOK ||
		len(me.Identities) != 1 || me.Identities[0].Verified {
		t.Fatalf("旧会话不得获得验证权限：%d %+v", status, me)
	}
}

func upload(h *harness, token string, data []byte, schema int) *http.Response {
	sum := sha256.Sum256(data)
	return h.do("POST", "/v1/backups", token, bytes.NewReader(data), map[string]string{
		"Content-Type":     "application/zip",
		"X-Content-SHA256": hex.EncodeToString(sum[:]),
		"X-Schema-Version": fmt.Sprint(schema),
		"X-Device-Name":    "PLK110",
	})
}

// TestDeleteAccountClearsBackupBytes 守住账号删除的扇出：备份元数据与字节在
// auth 删除账号行之前清掉，重新注册同名账号看不到上一份账号的数据。
func TestDeleteAccountClearsBackupBytes(t *testing.T) {
	h := newHarness(t, nil)
	token := h.signUp("a@b.cn")
	if resp := upload(h, token, []byte("zip"), ClientSchemaVersion); resp.StatusCode != http.StatusCreated {
		t.Fatalf("upload: %d", resp.StatusCode)
	}

	if code := h.json("DELETE", "/v1/me", token, map[string]string{"password": "password1"}, nil); code != http.StatusNoContent {
		t.Fatalf("delete account %d", code)
	}
	again := h.signUp("a@b.cn")
	var list struct {
		Backups []struct {
			ID string `json:"id"`
		} `json:"backups"`
	}
	h.json("GET", "/v1/backups", again, nil, &list)
	if len(list.Backups) != 0 {
		t.Fatalf("backups survived account deletion: %+v", list)
	}
}

func blobSHA(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

// syncRowInput 造一条 Sync v2 测试行，用于端到端推送与清除。
func syncRowInput(rowID, title string, ts time.Time) map[string]any {
	return map[string]any{
		"table_name": "plan_item",
		"row_id":     rowID,
		"updated_at": ts.UTC().Format(time.RFC3339Nano),
		"payload":    map[string]any{"id": rowID, "title": title},
	}
}

func TestClearCloudDataKeepsAccount(t *testing.T) {
	h := newHarness(t, nil)
	owner := h.signUp("clear@b.cn")
	other := h.signUp("keep@b.cn")

	now := time.Date(2026, 12, 15, 9, 0, 0, 0, time.UTC)
	push := func(token, rowID string, gen int64) {
		t.Helper()
		var result struct {
			Head int64 `json:"head"`
		}
		if code := h.json("POST", "/v2/sync/push", token, map[string]any{
			"generation": gen,
			"rows":       []any{syncRowInput(rowID, "复习第三章", now)},
		}, &result); code != http.StatusOK || result.Head != 1 {
			t.Fatalf("push %s: %d %+v", rowID, code, result)
		}
	}
	if resp := upload(h, owner, []byte("zip-owner"), ClientSchemaVersion); resp.StatusCode != http.StatusCreated {
		t.Fatalf("owner upload: %d", resp.StatusCode)
	}
	if resp := upload(h, other, []byte("zip-other"), ClientSchemaVersion); resp.StatusCode != http.StatusCreated {
		t.Fatalf("other upload: %d", resp.StatusCode)
	}
	push(owner, "r-owner", 1)
	push(other, "r-other", 1)

	if code := h.json("DELETE", "/v1/cloud", owner, map[string]string{"password": "password1"}, nil); code != http.StatusNoContent {
		t.Fatalf("clear cloud: %d", code)
	}

	var list struct {
		Backups []struct {
			ID string `json:"id"`
		} `json:"backups"`
	}
	h.json("GET", "/v1/backups", owner, nil, &list)
	if len(list.Backups) != 0 {
		t.Fatalf("owner backups survived: %+v", list)
	}
	h.json("GET", "/v1/backups", other, nil, &list)
	if len(list.Backups) != 1 {
		t.Fatalf("other account backups changed: %+v", list)
	}

	var st struct {
		Head       int64 `json:"head"`
		Generation int64 `json:"generation"`
	}
	h.json("GET", "/v2/sync/state", owner, nil, &st)
	if st.Head != 0 || st.Generation != 2 {
		t.Fatalf("owner state after clear: %+v", st)
	}
	h.json("GET", "/v2/sync/state", other, nil, &st)
	if st.Head != 1 || st.Generation != 1 {
		t.Fatalf("other account state changed: %+v", st)
	}

	// 账号本身保留，清空之后可以继续使用：再次上传备份、按新世代重新推送。
	if code := h.json("GET", "/v1/me", owner, nil, nil); code != http.StatusOK {
		t.Fatalf("account disappeared: %d", code)
	}
	if resp := upload(h, owner, []byte("zip-again"), ClientSchemaVersion); resp.StatusCode != http.StatusCreated {
		t.Fatalf("upload after clear: %d", resp.StatusCode)
	}
	push(owner, "r-again", 2)
	if code := h.json("DELETE", "/v1/backups", owner, map[string]string{"password": "password1"}, nil); code != http.StatusNoContent {
		t.Fatalf("clear backups: %d", code)
	}

	// 两个删除接口都要求鉴权，缺令牌时由中间件返回 401 problem。
	for _, path := range []string{"/v1/backups", "/v1/cloud"} {
		resp := h.do("DELETE", path, "", nil, nil)
		var p problem
		if err := json.NewDecoder(resp.Body).Decode(&p); err != nil {
			t.Fatalf("DELETE %s: decode: %v", path, err)
		}
		if resp.StatusCode != http.StatusUnauthorized || p.Code != "unauthorized" {
			t.Fatalf("DELETE %s anonymous: %d %+v", path, resp.StatusCode, p)
		}
	}
}

// purgeGateStore 把一次云端清除停在提交序列清空之后：互斥与清空都已经生效，
// 用例可以在这一刻发别的请求。
type purgeGateStore struct {
	syncsvc.Store
	reset   chan struct{}
	release chan struct{}
	once    sync.Once
}

func (s *purgeGateStore) Reset(ctx context.Context, userID string) error {
	if err := s.Store.Reset(ctx, userID); err != nil {
		return err
	}
	s.once.Do(func() { close(s.reset) })
	<-s.release
	return nil
}

// purge 在后台发起一次清除，返回状态码；请求本身出错时状态码为 0。
func (h *harness) purge(token string) <-chan int {
	out := make(chan int, 1)
	go func() {
		req, err := http.NewRequest(http.MethodDelete, h.srv.URL+"/v1/cloud", strings.NewReader(`{"password":"password1"}`))
		if err != nil {
			out <- 0
			return
		}
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("Content-Type", "application/json")
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			out <- 0
			return
		}
		resp.Body.Close()
		out <- resp.StatusCode
	}()
	return out
}

// awaitPurgeStart 等一次清除走到提交序列清空；提前结束说明前面某一步已经失败。
func awaitPurgeStart(t *testing.T, done <-chan int, reset <-chan struct{}) {
	t.Helper()
	select {
	case code := <-done:
		t.Fatalf("清除在走到提交序列之前结束：%d", code)
	case <-reset:
	}
}

// TestPurgeKeepsRosterReadOnly 守住清除期间的名册写入：清除已经清掉名册之后，
// 另一台设备查 head、拉取或查名册都照常返回，但不能把设备行写回名册。
func TestPurgeKeepsRosterReadOnly(t *testing.T) {
	gate := &purgeGateStore{reset: make(chan struct{}), release: make(chan struct{})}
	h := newHarnessWithStores(t, nil, func(st *Stores) {
		gate.Store = st.Sync
		st.Sync = gate
	})
	token := h.signUp("roster-purge@b.cn")

	done := h.purge(token)
	awaitPurgeStart(t, done, gate.reset)
	for _, path := range []string{"/v2/sync/state", "/v2/sync/pull?after_seq=0", "/v1/sync/devices"} {
		resp := h.do(http.MethodGet, path, token, nil, map[string]string{"X-Device-Id": "device-late"})
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("清除进行中读 %s: %d", path, resp.StatusCode)
		}
	}
	close(gate.release)
	if code := <-done; code != http.StatusNoContent {
		t.Fatalf("清除: %d", code)
	}

	var list struct {
		Devices []struct {
			DeviceID string `json:"device_id"`
		} `json:"devices"`
	}
	if code := h.json(http.MethodGet, "/v1/sync/devices", token, nil, &list); code != http.StatusOK || len(list.Devices) != 0 {
		t.Fatalf("清除之后名册应为空，得到 %d %+v", code, list.Devices)
	}
}

// TestPurgeConflictConsumesUploadQuota 守住限流在云端写入互斥之外：清除期间的
// 上传返回 409，但这一次请求已经用掉额度，清除结束之后的下一次上传返回 429。
func TestPurgeConflictConsumesUploadQuota(t *testing.T) {
	gate := &purgeGateStore{reset: make(chan struct{}), release: make(chan struct{})}
	h := newHarnessWithStores(t, map[string]string{
		"ZHIXIN_UPLOAD_RATE":  "0.0001",
		"ZHIXIN_UPLOAD_BURST": "1",
	}, func(st *Stores) {
		gate.Store = st.Sync
		st.Sync = gate
	})
	token := h.signUp("quota-purge@b.cn")

	done := h.purge(token)
	awaitPurgeStart(t, done, gate.reset)
	if resp := upload(h, token, []byte("zip"), ClientSchemaVersion); resp.StatusCode != http.StatusConflict {
		t.Fatalf("清除期间上传: %d", resp.StatusCode)
	}
	close(gate.release)
	if code := <-done; code != http.StatusNoContent {
		t.Fatalf("清除: %d", code)
	}
	if resp := upload(h, token, []byte("zip"), ClientSchemaVersion); resp.StatusCode != http.StatusTooManyRequests {
		t.Fatalf("被拒绝的上传应消耗额度，下一次上传得到 %d", resp.StatusCode)
	}
}

func TestAuthRateLimitReturns429(t *testing.T) {
	// 每秒 0.0001 个令牌、初始 1 个：第二次请求必定被拒。
	h := newHarness(t, map[string]string{
		"ZHIXIN_AUTH_RATE":  "0.0001",
		"ZHIXIN_AUTH_BURST": "1",
	})
	body := map[string]string{"identifier": "rate@b.cn", "password": "password1"}
	// 发注册验证码与注册共用一个按来源地址的桶：第一步用掉唯一的令牌。
	if code := h.json("POST", "/v1/auth/register/verification", "",
		map[string]string{"identifier": "rate@b.cn"}, nil); code != http.StatusNoContent {
		t.Fatalf("第一次发码应当通过，得到 %d", code)
	}
	body["code"] = "000000"
	resp := h.do("POST", "/v1/auth/register", "", bytes.NewReader(mustJSON(t, body)), map[string]string{"Content-Type": "application/json"})
	var p problem
	if err := json.NewDecoder(resp.Body).Decode(&p); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if resp.StatusCode != http.StatusTooManyRequests {
		t.Fatalf("第二次请求应返回 429，得到 %d", resp.StatusCode)
	}
	if p.Code != "rate_limited" {
		t.Fatalf("problem code 应为 rate_limited，得到 %q", p.Code)
	}
	if got := resp.Header.Get("Retry-After"); got == "" {
		t.Fatal("429 应带 Retry-After")
	}
}

func TestRefreshRateLimitReturns429(t *testing.T) {
	h := newHarness(t, map[string]string{
		"ZHIXIN_AUTH_RATE":     "0",
		"ZHIXIN_REFRESH_RATE":  "0.0001",
		"ZHIXIN_REFRESH_BURST": "1",
	})
	var tok struct {
		RefreshToken string `json:"refresh_token"`
	}
	h.requestRegisterCode("refresh@b.cn")
	body := map[string]string{"identifier": "refresh@b.cn", "password": "password1", "code": h.mail.codeFor(t, "refresh@b.cn")}
	if code := h.json("POST", "/v1/auth/register", "", body, &tok); code != http.StatusCreated {
		t.Fatalf("register: %d", code)
	}

	// 第一次刷新用掉唯一的令牌并让旧令牌失效，因此第二次要用返回的新令牌；
	// 这里只关心限流，第二次无论令牌是否有效都应当先被限流拦下。
	var rotated struct {
		RefreshToken string `json:"refresh_token"`
	}
	if code := h.json("POST", "/v1/auth/refresh", "", map[string]string{"refresh_token": tok.RefreshToken}, &rotated); code != http.StatusOK {
		t.Fatalf("第一次刷新应当通过，得到 %d", code)
	}
	resp := h.do("POST", "/v1/auth/refresh", "", bytes.NewReader(mustJSON(t, map[string]string{"refresh_token": rotated.RefreshToken})), map[string]string{"Content-Type": "application/json"})
	var p problem
	if err := json.NewDecoder(resp.Body).Decode(&p); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if resp.StatusCode != http.StatusTooManyRequests || p.Code != "rate_limited" {
		t.Fatalf("第二次刷新应返回 429 rate_limited，得到 %d %q", resp.StatusCode, p.Code)
	}
}

func TestRefreshRateLimitFollowsAccountAcrossDevices(t *testing.T) {
	cfg, err := config.Load(func(key string) string {
		return map[string]string{
			"ZHIXIN_REFRESH_RATE":           "0.0001",
			"ZHIXIN_REFRESH_BURST":          "1",
			"ZHIXIN_REGISTER_EMAIL_DOMAINS": "*",
		}[key]
	})
	if err != nil {
		t.Fatal(err)
	}
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	mail := &harnessMailer{}
	handler := buildAndQuietWithMailer(t, cfg, testStores(t, cfg, log), log, mail)
	post := func(path, address string, body any) *httptest.ResponseRecorder {
		t.Helper()
		req := httptest.NewRequest(http.MethodPost, path, bytes.NewReader(mustJSON(t, body)))
		req.RemoteAddr = address
		req.Header.Set("Content-Type", "application/json")
		result := httptest.NewRecorder()
		handler.ServeHTTP(result, req)
		return result
	}
	credentials := map[string]string{"identifier": "devices@example.com", "password": "password1"}
	// 注册分两步：先向邮箱发验证码，再带着验证码注册。
	if code := post("/v1/auth/register/verification", "192.0.2.1:1234",
		map[string]string{"identifier": "devices@example.com"}).Code; code != http.StatusNoContent {
		t.Fatalf("request register code: %d", code)
	}
	registered := map[string]string{
		"identifier": "devices@example.com", "password": "password1",
		"code": mail.codeFor(t, "devices@example.com"),
	}
	first := post("/v1/auth/register", "192.0.2.1:1234", registered)
	second := post("/v1/auth/login", "192.0.2.2:1234", credentials)
	if first.Code != http.StatusCreated || second.Code != http.StatusOK {
		t.Fatalf("register and login: %d, %d", first.Code, second.Code)
	}
	refresh := func(session *httptest.ResponseRecorder, addr string) int {
		t.Helper()
		var tokens struct {
			RefreshToken string `json:"refresh_token"`
		}
		if err := json.NewDecoder(session.Body).Decode(&tokens); err != nil {
			t.Fatal(err)
		}
		return post("/v1/auth/refresh", addr, map[string]string{"refresh_token": tokens.RefreshToken}).Code
	}
	if status := refresh(first, "192.0.2.1:1234"); status != http.StatusOK {
		t.Fatalf("first device refresh: %d", status)
	}
	if status := refresh(second, "192.0.2.2:1234"); status != http.StatusTooManyRequests {
		t.Fatalf("second device on another address: got %d, want 429", status)
	}
}

func TestAccessLogRecordsRouteAndRequestID(t *testing.T) {
	cfg, err := config.Load(func(key string) string {
		return map[string]string{"ZHIXIN_AUTH_RATE": "0", "ZHIXIN_REFRESH_RATE": "0"}[key]
	})
	if err != nil {
		t.Fatal(err)
	}
	var logs logBuffer
	log := logs.Log()
	handler, release := buildQuiet(t, cfg, testStores(t, cfg, log), log)
	req := httptest.NewRequest(http.MethodGet, "/healthz", nil)
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)

	if rec.Code != http.StatusOK {
		t.Fatalf("healthz: %d", rec.Code)
	}
	requestID := rec.Header().Get("X-Request-Id")
	// 先撤销上下文，再读日志缓冲。撤销只是关闭 ctx.Done()，对账协程可能已经进了
	// Reconcile、还停在它的第一句日志之前，所以这里再等一秒，让这一轮走完。
	quietAfter(release)
	line := logs.String()
	for _, want := range []string{`route="GET /healthz"`, "status=200", "request_id=" + requestID} {
		if !strings.Contains(line, want) {
			t.Fatalf("access log %q does not contain %q", line, want)
		}
	}
}

// TestAccessLogRecordsRegisteredPattern 走完整 Build 装配，断言访问日志里的 route
// 是注册模式而不是原始路径。带路径参数的接口才能区分两种写法：原始路径是
// /v1/backups/abc，注册模式是 /v1/backups/{id}。路由由最外层的 RecordPattern
// 记录，经 SecurityHeaders 的 cacheGuard 转交给访问日志（S19）。
func TestAccessLogRecordsRegisteredPattern(t *testing.T) {
	cfg, err := config.Load(func(key string) string {
		return map[string]string{"ZHIXIN_AUTH_RATE": "0", "ZHIXIN_REFRESH_RATE": "0"}[key]
	})
	if err != nil {
		t.Fatal(err)
	}
	var logs logBuffer
	log := logs.Log()
	handler, release := buildQuiet(t, cfg, testStores(t, cfg, log), log)
	req := httptest.NewRequest(http.MethodDelete, "/v1/backups/abc", nil)
	req.Header.Set("Accept-Encoding", "gzip")
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)

	// 未登录请求在鉴权处被拒绝，但路由记录发生在它之前，route 仍应是注册模式。
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("anonymous delete: %d", rec.Code)
	}
	quietAfter(release)
	line := logs.String()
	if !strings.Contains(line, `route="DELETE /v1/backups/{id}"`) {
		t.Fatalf("access log %q does not record the registered pattern", line)
	}
	if strings.Contains(line, `route="DELETE /v1/backups/abc"`) {
		t.Fatalf("access log %q 记录了原始路径而不是注册模式", line)
	}
}

// TestAccessLogOmitsQueryHeadersAndBody 核对访问日志不记录查询串、请求头与请求体。
// 日志里出现查询串等于记下了搜索词与游标，出现 Authorization 等于记下了令牌，
// 出现正文等于把学习内容写进了系统日志（ADR-0008 决定第 6 条）。访问日志只保留
// 注册模式、状态码、字节数与耗时，这条用例让以后新增字段时的泄漏直接失败。
func TestAccessLogOmitsQueryHeadersAndBody(t *testing.T) {
	const marker = "logmarker7c31f0"
	cfg, err := config.Load(func(key string) string {
		return map[string]string{"ZHIXIN_AUTH_RATE": "0", "ZHIXIN_REFRESH_RATE": "0"}[key]
	})
	if err != nil {
		t.Fatal(err)
	}
	var logs logBuffer
	log := logs.Log()
	handler, release := buildQuiet(t, cfg, testStores(t, cfg, log), log)

	// 带查询串与 Authorization 的读取请求：未登录，在鉴权处返回 401。
	req := httptest.NewRequest(http.MethodGet, "/v2/sync/pull?since="+marker+"&limit=7", nil)
	req.Header.Set("Authorization", "Bearer "+marker)
	req.Header.Set("X-Schema-Version", fmt.Sprint(ClientSchemaVersion))
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("pull without token: %d", rec.Code)
	}

	// 带正文的公开写入请求：正文里放同一个标记。
	body := `{"kind":"bug","message":"` + marker + `","contact":"` + marker + `@example.com"}`
	req = httptest.NewRequest(http.MethodPost, "/v1/feedback", strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	handler.ServeHTTP(httptest.NewRecorder(), req)

	quietAfter(release)
	line := logs.String()
	if strings.Contains(line, marker) {
		t.Fatalf("访问日志记录了查询串、请求头或请求体：%s", line)
	}
	for _, want := range []string{`route="GET /v2/sync/pull"`, `route="POST /v1/feedback"`} {
		if !strings.Contains(line, want) {
			t.Fatalf("访问日志缺少 %s：%s", want, line)
		}
	}
}

func TestUnauthorizedHasRequestIDAndIsLogged(t *testing.T) {
	cfg, err := config.Load(func(key string) string {
		return map[string]string{"ZHIXIN_AUTH_RATE": "0", "ZHIXIN_REFRESH_RATE": "0"}[key]
	})
	if err != nil {
		t.Fatal(err)
	}
	var logs logBuffer
	log := logs.Log()
	handler, release := buildQuiet(t, cfg, testStores(t, cfg, log), log)
	req := httptest.NewRequest(http.MethodGet, "/v1/me", nil)
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)

	var p problem
	if err := json.Unmarshal(rec.Body.Bytes(), &p); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if rec.Code != http.StatusUnauthorized || p.RequestID == "" {
		t.Fatalf("anonymous /v1/me: %d %+v", rec.Code, p)
	}
	if got := rec.Header().Get("X-Request-Id"); got != p.RequestID {
		t.Fatalf("problem request_id %q, header %q", p.RequestID, got)
	}
	quietAfter(release)
	line := logs.String()
	for _, want := range []string{"status=401", "request_id=" + p.RequestID} {
		if !strings.Contains(line, want) {
			t.Fatalf("access log %q does not contain %q; a rejected request must still be logged", line, want)
		}
	}
}

// failingSyncStore 让同步存储返回错误，用来验证 500 的 problem 体、request_id
// 与日志：handler 里的 WriteInternal 是内部错误的唯一出口。
type failingSyncStore struct{}

func (failingSyncStore) State(context.Context, string) (syncsvc.State, error) {
	return syncsvc.State{}, errors.New("database is down")
}

func (failingSyncStore) Push(context.Context, string, int64, []syncsvc.RowInput, string) (syncsvc.PushResult, error) {
	return syncsvc.PushResult{}, errors.New("database is down")
}

func (failingSyncStore) PullPage(context.Context, string, int64, int64, int, int64) (syncsvc.PullPage, error) {
	return syncsvc.PullPage{}, errors.New("database is down")
}

func (failingSyncStore) Rebaseline(context.Context, string, syncsvc.State, []syncsvc.RowInput, string) (syncsvc.RebaselineResult, error) {
	return syncsvc.RebaselineResult{}, errors.New("database is down")
}

func (failingSyncStore) RebaselineStart(context.Context, string, syncsvc.State, time.Time) (syncsvc.RebaselineSession, error) {
	return syncsvc.RebaselineSession{}, errors.New("database is down")
}

func (failingSyncStore) RebaselineChunk(context.Context, string, string, []syncsvc.RowInput, time.Time) (syncsvc.RebaselineChunk, error) {
	return syncsvc.RebaselineChunk{}, errors.New("database is down")
}

func (failingSyncStore) RebaselineCommit(context.Context, string, string, string, time.Time) (syncsvc.RebaselineResult, error) {
	return syncsvc.RebaselineResult{}, errors.New("database is down")
}

func (failingSyncStore) DeleteExpiredRebaselineSessions(context.Context, time.Time) (int64, error) {
	return 0, errors.New("database is down")
}

func (failingSyncStore) Reset(context.Context, string) error {
	return errors.New("database is down")
}

func (failingSyncStore) TouchDevice(context.Context, string, string, int64, int64, int) error {
	return errors.New("database is down")
}

func (failingSyncStore) Devices(context.Context, string, int) ([]syncsvc.Device, error) {
	return nil, errors.New("database is down")
}

func (failingSyncStore) RenameDevice(context.Context, string, string, string) (syncsvc.Device, error) {
	return syncsvc.Device{}, errors.New("database is down")
}

func (failingSyncStore) UnreferencedAttachmentsBefore(context.Context, time.Time, int) ([]syncsvc.OrphanedAttachment, error) {
	return nil, errors.New("database is down")
}

func (failingSyncStore) ReclaimUnreferencedAttachment(context.Context, string, string, time.Time) error {
	return errors.New("database is down")
}

func (failingSyncStore) DeleteUser(context.Context, string) error {
	return errors.New("database is down")
}

func TestInternalErrorsAreProblems(t *testing.T) {
	cfg, err := config.Load(func(key string) string {
		return map[string]string{
			"ZHIXIN_AUTH_RATE":              "0",
			"ZHIXIN_REFRESH_RATE":           "0",
			"ZHIXIN_REGISTER_EMAIL_DOMAINS": "*",
		}[key]
	})
	if err != nil {
		t.Fatal(err)
	}
	var logs logBuffer
	log := logs.Log()
	stores := testStores(t, cfg, log)
	stores.Sync = failingSyncStore{}
	handler := mustBuild(t, cfg, stores, log)

	// 注册需要邮箱验证码，这里直接写入一个已验证的账号再登录，把注意力留在 500 的
	// 响应形状上。
	store := stores.Auth
	hash, err := auth.HashPassword("password1")
	if err != nil {
		t.Fatalf("hash: %v", err)
	}
	now := time.Now()
	seedUser := auth.User{ID: "error-seed", PasswordHash: hash, CreatedAt: now}
	seedIdentity := auth.Identity{
		ID: "error-seed-identity", UserID: seedUser.ID, Kind: auth.KindEmail,
		Identifier: "fail@b.cn", VerifiedAt: now, CreatedAt: now,
	}
	if err := store.CreateAccount(t.Context(), seedUser, seedIdentity); err != nil {
		t.Fatalf("seed account: %v", err)
	}
	login := httptest.NewRequest(http.MethodPost, "/v1/auth/login",
		bytes.NewReader(mustJSON(t, map[string]string{"identifier": "fail@b.cn", "password": "password1"})))
	login.Header.Set("Content-Type", "application/json")
	loggedIn := httptest.NewRecorder()
	handler.ServeHTTP(loggedIn, login)
	if loggedIn.Code != http.StatusOK {
		t.Fatalf("login: %d", loggedIn.Code)
	}
	var tok struct {
		AccessToken string `json:"access_token"`
	}
	if err := json.Unmarshal(loggedIn.Body.Bytes(), &tok); err != nil {
		t.Fatalf("decode tokens: %v", err)
	}

	req := httptest.NewRequest(http.MethodGet, "/v2/sync/state", nil)
	req.Header.Set("X-Schema-Version", fmt.Sprint(ClientSchemaVersion))
	req.Header.Set("Authorization", "Bearer "+tok.AccessToken)
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)

	var p problem
	if err := json.Unmarshal(rec.Body.Bytes(), &p); err != nil {
		t.Fatalf("decode problem: %v", err)
	}
	if rec.Code != http.StatusInternalServerError || p.Code != "internal" || p.RequestID == "" {
		t.Fatalf("store failure: %d %+v", rec.Code, p)
	}
	if ct := rec.Header().Get("Content-Type"); ct != "application/problem+json" {
		t.Fatalf("content type %q", ct)
	}
	if !strings.Contains(logs.String(), "request failed") {
		t.Fatalf("500 must be logged: %q", logs.String())
	}
}

func TestBindingErrorsAreProblems(t *testing.T) {
	h := newHarness(t, nil)
	token := h.signUp("bind@b.cn")
	cases := []struct {
		method string
		path   string
		body   io.Reader
		header map[string]string
	}{
		// Generated binding runs before the handler: a required header is missing.
		{http.MethodPost, "/v1/backups", strings.NewReader("x"), nil},
		// A header that is present but not an integer.
		{http.MethodPost, "/v1/backups", strings.NewReader("x"), map[string]string{
			"X-Content-SHA256": strings.Repeat("a", 64),
			"X-Schema-Version": "abc",
		}},
		{http.MethodGet, "/v2/sync/pull?after_seq=abc", nil, nil},
		{http.MethodGet, "/v2/sync/pull?limit=0", nil, nil},
	}
	for _, tc := range cases {
		resp := h.do(tc.method, tc.path, token, tc.body, tc.header)
		var p problem
		if err := json.NewDecoder(resp.Body).Decode(&p); err != nil {
			t.Fatalf("%s %s: decode: %v", tc.method, tc.path, err)
		}
		if resp.StatusCode != http.StatusBadRequest || p.Code != "invalid_request" {
			t.Fatalf("%s %s: %d %+v", tc.method, tc.path, resp.StatusCode, p)
		}
		if ct := resp.Header.Get("Content-Type"); ct != "application/problem+json" {
			t.Fatalf("%s %s: content type %q", tc.method, tc.path, ct)
		}
	}
}

func TestUploadRateLimitReturns429(t *testing.T) {
	// 备份每秒 0.0001 个令牌、初始 1 个：第二次备份必定被拒。
	h := newHarness(t, map[string]string{
		"ZHIXIN_UPLOAD_RATE":  "0.0001",
		"ZHIXIN_UPLOAD_BURST": "1",
	})
	token := h.signUp("upload@b.cn")
	if resp := upload(h, token, []byte("first"), ClientSchemaVersion); resp.StatusCode != http.StatusCreated {
		t.Fatalf("first backup: %d", resp.StatusCode)
	}

	// 附件有独立的请求限流，备份耗尽后仍可上传。
	body := []byte("attachment")
	if resp := h.do("PUT", "/v1/blobs/"+blobSHA(body), token, bytes.NewReader(body), nil); resp.StatusCode != http.StatusCreated {
		t.Fatalf("independent attachment upload: %d", resp.StatusCode)
	}
	resp := upload(h, token, []byte("second"), ClientSchemaVersion)
	var p problem
	if err := json.NewDecoder(resp.Body).Decode(&p); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if resp.StatusCode != http.StatusTooManyRequests || p.Code != "rate_limited" {
		t.Fatalf("second upload: %d %+v", resp.StatusCode, p)
	}
	if got := resp.Header.Get("Retry-After"); got == "" {
		t.Fatal("429 must carry Retry-After")
	}
}

// TestReleaseManifestIsPublic 核对更新检查在登录之前就能读：清单从
// ZHIXIN_RELEASE_FILE 读入，接口不带令牌也返回同一个版本。
func TestReleaseManifestIsPublic(t *testing.T) {
	manifestPath, trustPath, statePath := signedReleaseManifest(t)
	h := newHarness(t, map[string]string{
		"ZHIXIN_RELEASE_FILE":       manifestPath,
		"ZHIXIN_RELEASE_TRUST_FILE": trustPath,
		"ZHIXIN_RELEASE_STATE_FILE": statePath,
	})

	var out struct {
		Manifest struct {
			KeyID      string `json:"key_id"`
			Sequence   int64  `json:"sequence"`
			ValidUntil string `json:"valid_until"`
		} `json:"manifest"`
		Releases []struct {
			Platform string `json:"platform"`
			Version  string `json:"version"`
			Build    int64  `json:"build"`
			Url      string `json:"url"`
			Notes    string `json:"notes"`
			KeyID    string `json:"key_id"`
		} `json:"releases"`
	}
	if code := h.json("GET", "/v1/app/releases", "", nil, &out); code != http.StatusOK {
		t.Fatalf("未登录也应能读发布清单，得到 %d", code)
	}
	if out.Manifest.KeyID != "release-2026-12" || out.Manifest.Sequence != 12 || out.Manifest.ValidUntil == "" {
		t.Fatalf("响应应带 manifest 外层签名信息：%+v", out.Manifest)
	}
	if len(out.Releases) != 1 {
		t.Fatalf("应返回 1 条，得到 %+v", out.Releases)
	}
	got := out.Releases[0]
	if got.Platform != "android" || got.Version != "0.2.0" || got.Build != 2 || got.Url != "https://example.test/a.apk" || got.Notes != "内测" {
		t.Fatalf("清单内容不对：%+v", got)
	}
	if got.KeyID != "release-2026-12" {
		t.Fatalf("条目应带 key_id：%+v", got)
	}
}

// signedReleaseManifest 用真实的 Ed25519 与 ML-DSA-65 密钥签出一份发布清单、
// 可信密钥文件与状态文件路径，供端到端用例装配发布清单。
func signedReleaseManifest(t *testing.T) (manifestPath, trustPath, statePath string) {
	t.Helper()
	now := time.Now().UTC()
	_, edPriv, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatalf("generate Ed25519 key: %v", err)
	}
	mldsaPriv, err := mldsa.GenerateKey(mldsa.MLDSA65())
	if err != nil {
		t.Fatalf("generate ML-DSA-65 key: %v", err)
	}
	const keyID = "release-2026-12"
	e := release.Entry{
		Platform:    "android",
		Version:     "0.2.0",
		Build:       2,
		PublishedAt: now.Format(time.DateOnly),
		URL:         "https://example.test/a.apk",
		SHA256:      strings.Repeat("0", 64),
		Notes:       "内测",
		KeyID:       keyID,
	}
	e.Signature = base64.StdEncoding.EncodeToString(ed25519.Sign(edPriv, []byte(e.SHA256)))
	entrySig, err := mldsaPriv.Sign(rand.Reader, release.Payload(e), nil)
	if err != nil {
		t.Fatalf("sign entry: %v", err)
	}
	e.MLDSASignature = base64.StdEncoding.EncodeToString(entrySig)
	m := release.Manifest{
		KeyID:      keyID,
		Sequence:   12,
		ValidUntil: now.Add(90 * 24 * time.Hour).Format(time.RFC3339),
	}
	payload, err := release.ManifestPayload(m, []release.Entry{e})
	if err != nil {
		t.Fatalf("manifest payload: %v", err)
	}
	m.Signature = base64.StdEncoding.EncodeToString(ed25519.Sign(edPriv, payload))
	manifestSig, err := mldsaPriv.Sign(rand.Reader, payload, nil)
	if err != nil {
		t.Fatalf("sign manifest: %v", err)
	}
	m.MLDSASignature = base64.StdEncoding.EncodeToString(manifestSig)

	dir := t.TempDir()
	manifestPath = filepath.Join(dir, "releases.json")
	data, err := json.Marshal(release.Document{Manifest: &m, Releases: []release.Entry{e}})
	if err != nil {
		t.Fatalf("marshal manifest: %v", err)
	}
	if err := os.WriteFile(manifestPath, data, 0o600); err != nil {
		t.Fatalf("write manifest: %v", err)
	}
	trust := release.TrustFile{Keys: []release.TrustedKey{{
		ID:               keyID,
		Ed25519PublicKey: base64.StdEncoding.EncodeToString(edPriv.Public().(ed25519.PublicKey)),
		MLDSAPublicKey:   base64.StdEncoding.EncodeToString(mldsaPriv.PublicKey().Bytes()),
		NotBefore:        now.Add(-24 * time.Hour).Format(time.RFC3339),
		NotAfter:         now.Add(2 * 365 * 24 * time.Hour).Format(time.RFC3339),
	}}}
	trustData, err := json.Marshal(trust)
	if err != nil {
		t.Fatalf("marshal trust: %v", err)
	}
	trustPath = filepath.Join(dir, "release-trust.json")
	if err := os.WriteFile(trustPath, trustData, 0o600); err != nil {
		t.Fatalf("write trust: %v", err)
	}
	return manifestPath, trustPath, filepath.Join(dir, "release-state.json")
}

// TestFeedbackIsPublicAndRateLimited 核对反馈不需要登录、保存后给回执，并且
// 同一来源地址的连续提交会被限流。
func TestFeedbackIsPublicAndRateLimited(t *testing.T) {
	h := newHarness(t, map[string]string{
		"ZHIXIN_FEEDBACK_RATE":  "0.0001",
		"ZHIXIN_FEEDBACK_BURST": "1",
	})
	body := map[string]string{
		"content":     "记录页按“下一步”没有反应",
		"app_version": "0.2.0-dev+3",
		"platform":    "android",
	}
	var receipt struct {
		ID        string    `json:"id"`
		CreatedAt time.Time `json:"created_at"`
	}
	if code := h.json("POST", "/v1/feedback", "", body, &receipt); code != http.StatusCreated {
		t.Fatalf("未登录也应能提交反馈，得到 %d", code)
	}
	if receipt.ID == "" || receipt.CreatedAt.IsZero() {
		t.Fatalf("回执缺字段：%+v", receipt)
	}

	resp := h.do("POST", "/v1/feedback", "", bytes.NewReader(mustJSON(t, body)), map[string]string{"Content-Type": "application/json"})
	var p problem
	if err := json.NewDecoder(resp.Body).Decode(&p); err != nil {
		t.Fatalf("decode: %v", err)
	}
	if resp.StatusCode != http.StatusTooManyRequests || p.Code != "rate_limited" {
		t.Fatalf("紧接的一条应被限流，得到 %d %q", resp.StatusCode, p.Code)
	}
	if resp.Header.Get("Retry-After") == "" {
		t.Fatal("429 应带 Retry-After")
	}
}

// TestTrustedProxySplitsBucketsByForwardedFor 核对打开信任反代之后，来源地址
// 按 X-Forwarded-For 的最后一项区分：两个真实来源各有一条反馈的额度，同一个
// 来源第三次提交才会被限流。
func TestTrustedProxySplitsBucketsByForwardedFor(t *testing.T) {
	h := newHarness(t, map[string]string{
		"ZHIXIN_FEEDBACK_RATE":   "0.0001",
		"ZHIXIN_FEEDBACK_BURST":  "1",
		"ZHIXIN_TRUSTED_PROXIES": "127.0.0.1/32",
	})
	submit := func(forwardedFor string) int {
		t.Helper()
		resp := h.do("POST", "/v1/feedback", "", bytes.NewReader(mustJSON(t, map[string]string{"content": "有问题"})), map[string]string{
			"Content-Type":    "application/json",
			"X-Forwarded-For": forwardedFor,
		})
		return resp.StatusCode
	}
	if code := submit("198.51.100.1"); code != http.StatusCreated {
		t.Fatalf("第一个来源应被接受，得到 %d", code)
	}
	if code := submit("203.0.113.9"); code != http.StatusCreated {
		t.Fatalf("第二个来源应被接受，得到 %d", code)
	}
	if code := submit("198.51.100.1"); code != http.StatusTooManyRequests {
		t.Fatalf("同一个来源的第二次提交应被限流，得到 %d", code)
	}
}

// TestTelemetryIsPublicAndIdempotent 核对匿名活跃上报不需要登录、同一天重复上报
// 不报错，字段不合法时按请求错误返回。
func TestTelemetryIsPublicAndIdempotent(t *testing.T) {
	h := newHarness(t, nil)
	body := map[string]any{
		"install_id": "0f8fad5b-d9cb-469f-a165-70867728950e",
	}
	for i := 0; i < 2; i++ {
		if code := h.json("POST", "/v1/telemetry/active", "", body, nil); code != http.StatusNoContent {
			t.Fatalf("第 %d 次匿名上报应返回 204，得到 %d", i+1, code)
		}
	}
	if code := h.json("POST", "/v1/telemetry/active", "", map[string]any{"install_id": "short"}, nil); code != http.StatusBadRequest {
		t.Fatalf("不合法安装标识应返回 400，得到 %d", code)
	}
}

// TestQuotaOverrideIsPerAccount 核对按账号调整的额度只影响这个账号：接口返回
// 调整后的数字，另一个账号仍用配置的默认值，删号时覆盖行一并清掉。
func TestQuotaOverrideIsPerAccount(t *testing.T) {
	h := newHarness(t, map[string]string{"ZHIXIN_LLM_DAILY_FREE_POINTS": "3"})
	quota := h.stores.Quota

	first := h.signUp("quota-a@b.cn")
	var me struct {
		UserID string `json:"user_id"`
	}
	h.json("GET", "/v1/me", first, nil, &me)
	limitPoints := int64(5)
	if err := quota.SetQuotaOverride(t.Context(), me.UserID, &limitPoints, ""); err != nil {
		t.Fatal(err)
	}

	var status struct {
		FreePoints int64 `json:"free_points"`
	}
	if code := h.json("GET", "/v1/llm/quota", first, nil, &status); code != http.StatusOK || status.FreePoints != 5 {
		t.Fatalf("调整后的额度没有生效：%d %+v", code, status)
	}
	second := h.signUp("quota-b@b.cn")
	if code := h.json("GET", "/v1/llm/quota", second, nil, &status); code != http.StatusOK || status.FreePoints != 3 {
		t.Fatalf("另一个账号应继续用默认额度：%d %+v", code, status)
	}

	if code := h.json("DELETE", "/v1/me", first, map[string]string{"password": "password1"}, nil); code != http.StatusNoContent {
		t.Fatalf("delete account: %d", code)
	}
	if limit, ok, err := quota.DailyLimit(context.Background(), me.UserID); err != nil || ok {
		t.Fatalf("删号后覆盖行应被清掉：limit=%d ok=%v err=%v", limit, ok, err)
	}
}

// TestBuildRespectsReconcileDisabled 守住 Z10 第四项：ZHIXIN_RECONCILE_ENABLED=0 时，
// 即使对象存储里有超过宽限期的孤儿对象且库非空，服务启动时的对账也不会执行。
func TestBuildRespectsReconcileDisabled(t *testing.T) {
	cfg, err := config.Load(func(key string) string {
		return map[string]string{
			"ZHIXIN_RECONCILE_ENABLED":      "0",
			"ZHIXIN_REGISTER_EMAIL_DOMAINS": "*",
		}[key]
	})
	if err != nil {
		t.Fatalf("config: %v", err)
	}
	log := slog.New(slog.NewTextHandler(&bytes.Buffer{}, nil))
	stores := testStores(t, cfg, log)
	mem := stores.Objects.(*objectstore.Memory)
	staleKey := objectstore.BackupKey("u1", strings.Repeat("a", 32))
	if err := mem.PutAt(context.Background(), staleKey, strings.NewReader("old"),
		objectstore.Info{Size: 3}, time.Now().Add(-48*time.Hour)); err != nil {
		t.Fatalf("seed stale: %v", err)
	}
	_ = mustBuild(t, cfg, stores, log)
	time.Sleep(30 * time.Millisecond)
	if _, err := mem.Stat(context.Background(), staleKey); err != nil {
		t.Fatalf("对账开关关闭时启动不应移动或删除既有对象: %v", err)
	}
}

func mustJSON(t *testing.T, v any) []byte {
	t.Helper()
	b, err := json.Marshal(v)
	if err != nil {
		t.Fatalf("marshal: %v", err)
	}
	return b
}

func testStores(t *testing.T, cfg config.Config, log *slog.Logger) Stores {
	t.Helper()
	f := pgtest.New(t)
	stores, err := ProductionStores(t.Context(), cfg, f.DB, f.Objects, nil, log)
	if err != nil {
		t.Fatal(err)
	}
	return stores
}
