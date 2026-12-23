package backup

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/testutil"
	"github.com/BUPT521/zhixin/server/internal/testutil/authtest"
)

const (
	// testSchemaVersion 是本包用例自用的备份结构版本：上传接口只把请求头的值与
	// 这里配置的值比较，与生产使用的具体数字无关；生产值见 server.ClientSchemaVersion，
	// 这里不从 server 包取常量，避免 import 循环。
	testSchemaVersion = 30
	testMaxBytes      = 1 << 20
	testKept          = 2
)

// testAPI 只接本包的路由；其余路由没有覆盖，被调用时会 panic。
type testAPI struct {
	testutil.Base
	h *Handler
}

func (a testAPI) GetV1Backups(w http.ResponseWriter, r *http.Request) { a.h.List(w, r) }

func (a testAPI) DeleteV1Backups(w http.ResponseWriter, r *http.Request) { a.h.DeleteAll(w, r) }

func (a testAPI) PostV1Backups(w http.ResponseWriter, r *http.Request, params api.PostV1BackupsParams) {
	a.h.Upload(w, r, params)
}

func (a testAPI) GetV1BackupsId(w http.ResponseWriter, r *http.Request, id string, _ api.GetV1BackupsIdParams) {
	a.h.Download(w, r, id)
}

func (a testAPI) DeleteV1BackupsId(w http.ResponseWriter, r *http.Request, id string) {
	a.h.Delete(w, r, id)
}

// newTestServer 装配本包处理器与鉴权中间件，返回客户端与用于签发测试令牌的
// 账号服务。
func newTestServer(t *testing.T) (*testutil.Client, *auth.Service) {
	t.Helper()
	return newTestServerWithRange(t, testSchemaVersion, testSchemaVersion)
}

// newTestServerWithRange 用给定的结构版本区间装配服务；上传按区间放行
// （ADR-0159）。
func newTestServerWithRange(t *testing.T, minSchema, maxSchema int) (*testutil.Client, *auth.Service) {
	t.Helper()
	store := OpenTestStore(t)
	authSvc := auth.NewService(store.Auth, time.Hour, 24*time.Hour)
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	handler := NewHandler(NewService(store, store.Objects, testMaxBytes, testKept, maxSchema, minSchema), log)
	return testutil.NewClient(t, testutil.NewServer(
		testAPI{h: handler},
		auth.Middleware(authSvc, log),
	)), authSvc
}

// signIn 注册一个测试账号并返回访问令牌。
func signIn(t *testing.T, svc *auth.Service, email string) string {
	t.Helper()
	return authtest.SignUp(t, svc, email).AccessToken
}

// upload 按契约发一份备份：请求体是 zip，头里带哈希、schema 版本与设备名；
// 调用方负责关闭响应体。
func upload(t *testing.T, c *testutil.Client, token string, data []byte, schema int) *http.Response {
	t.Helper()
	sum := sha256.Sum256(data)
	return c.Do(http.MethodPost, "/v1/backups", token, bytes.NewReader(data), map[string]string{
		"Content-Type":     "application/zip",
		"X-Content-SHA256": hex.EncodeToString(sum[:]),
		"X-Schema-Version": fmt.Sprint(schema),
		"X-Device-Name":    "PLK110",
	})
}

func TestHandlerBackupRoundTripAndRetention(t *testing.T) {
	c, authSvc := newTestServer(t)
	token := signIn(t, authSvc, "a@b.cn")

	for i := range 3 {
		resp := upload(t, c, token, []byte(fmt.Sprintf("zip-%d", i)), testSchemaVersion)
		resp.Body.Close()
		if resp.StatusCode != http.StatusCreated {
			t.Fatalf("upload %d: %d", i, resp.StatusCode)
		}
	}
	resp := upload(t, c, token, []byte("zip"), testSchemaVersion+1)
	resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("other schema accepted: %d", resp.StatusCode)
	}
	resp = c.Do(http.MethodPost, "/v1/backups", token, strings.NewReader("zip"), map[string]string{
		"X-Content-SHA256": strings.Repeat("0", 64), "X-Schema-Version": fmt.Sprint(testSchemaVersion),
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("hash mismatch accepted: %d", resp.StatusCode)
	}

	var list api.BackupList
	if code := c.JSON(http.MethodGet, "/v1/backups", token, nil, &list); code != http.StatusOK {
		t.Fatalf("list: %d", code)
	}
	if len(list.Backups) != 2 || list.Backups[0].DeviceName == nil || *list.Backups[0].DeviceName != "PLK110" {
		t.Fatalf("list: %+v", list)
	}
	newest := list.Backups[0]
	if newest.Id == nil {
		t.Fatal("backup id missing")
	}
	got := testutil.ReadBody(t, c.Do(http.MethodGet, "/v1/backups/"+*newest.Id, token, nil, nil))
	if string(got) != "zip-2" {
		t.Fatalf("newest backup = %q", got)
	}
}

// TestHandlerBackupAcceptsSchemaRange 核对上传按区间而不是精确值放行（ADR-0159）：
// 区间内两端都接受，越界时返回 400 并带回当前区间。
func TestHandlerBackupAcceptsSchemaRange(t *testing.T) {
	c, authSvc := newTestServerWithRange(t, 30, 31)
	token := signIn(t, authSvc, "range@b.cn")

	for _, schema := range []int{30, 31} {
		resp := upload(t, c, token, []byte(fmt.Sprintf("zip-%d", schema)), schema)
		resp.Body.Close()
		if resp.StatusCode != http.StatusCreated {
			t.Fatalf("区间内的 %d 应接受：%d", schema, resp.StatusCode)
		}
	}

	// 备份记录保存上传时的结构版本，恢复端据此决定能不能直接导入。
	var list api.BackupList
	if code := c.JSON(http.MethodGet, "/v1/backups", token, nil, &list); code != http.StatusOK {
		t.Fatalf("list: %d", code)
	}
	if len(list.Backups) != 2 || list.Backups[0].SchemaVersion == nil || *list.Backups[0].SchemaVersion != 31 {
		t.Fatalf("备份记录应保存上传时的结构版本：%+v", list.Backups)
	}

	for _, schema := range []int{29, 32} {
		resp := upload(t, c, token, []byte(fmt.Sprintf("zip-bad-%d", schema)), schema)
		problem := testutil.ReadProblem(t, resp)
		if resp.StatusCode != http.StatusBadRequest || problem.Code != string(httpx.CodeInvalidRequest) {
			t.Fatalf("越界的 %d 应拒绝：%d %+v", schema, resp.StatusCode, problem)
		}
		if problem.Extra["schema_version"] != float64(31) ||
			problem.Extra["min_client_schema_version"] != float64(30) {
			t.Fatalf("越界的 %d 缺少当前区间：%+v", schema, problem.Extra)
		}
	}
}

// TestHandlerDeleteScopesToAccountAndRejectsBadIDs 守住备份删除的归属校验：
// 拿别的账号的备份 id 调 DELETE 返回 404，对方元数据与字节都还在；形状不合法
// 的 id 同样返回 404，且不会删掉自己的备份。
func TestHandlerDeleteScopesToAccountAndRejectsBadIDs(t *testing.T) {
	c, authSvc := newTestServer(t)
	mine := signIn(t, authSvc, "a@b.cn")
	other := signIn(t, authSvc, "c@d.cn")

	for i, token := range []string{mine, other} {
		resp := upload(t, c, token, []byte(fmt.Sprintf("zip-%d", i)), testSchemaVersion)
		resp.Body.Close()
		if resp.StatusCode != http.StatusCreated {
			t.Fatalf("upload: %d", resp.StatusCode)
		}
	}
	otherItems := listBackups(t, c, other)
	if len(otherItems) != 1 || otherItems[0].Id == nil {
		t.Fatalf("other account list: %+v", otherItems)
	}
	otherID := *otherItems[0].Id

	// 别人的 id 按不存在处理，不能因为“格式合法”就删。
	resp := c.Do(http.MethodDelete, "/v1/backups/"+otherID, mine, nil, nil)
	resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("deleting another account's backup: %d", resp.StatusCode)
	}
	// 形状不对的 id 也停在 404（契约里这个路径没有 400）。
	for _, id := range []string{"not-a-backup-id", "0123456789ABCDEF0123456789ABCDEF"} {
		resp = c.Do(http.MethodDelete, "/v1/backups/"+id, mine, nil, nil)
		resp.Body.Close()
		if resp.StatusCode != http.StatusNotFound {
			t.Fatalf("bad id %q: %d", id, resp.StatusCode)
		}
	}
	// 另一个账号的备份仍然可以列出与下载。
	if items := listBackups(t, c, other); len(items) != 1 {
		t.Fatalf("other account backups changed: %+v", items)
	}
	if got := testutil.ReadBody(t, c.Do(http.MethodGet, "/v1/backups/"+otherID, other, nil, nil)); len(got) == 0 {
		t.Fatal("other account backup is no longer readable")
	}
	// 自己的备份也还在：非法删除没有误伤。
	if items := listBackups(t, c, mine); len(items) != 1 {
		t.Fatalf("own backup changed by invalid delete: %+v", items)
	}
}

// listBackups 返回当前账号的备份列表，调用方按契约字段判断。
func listBackups(t *testing.T, c *testutil.Client, token string) []api.Backup {
	t.Helper()
	var list api.BackupList
	if code := c.JSON(http.MethodGet, "/v1/backups", token, nil, &list); code != http.StatusOK {
		t.Fatalf("list: %d", code)
	}
	return list.Backups
}

// TestHandlerDeleteAllClearsOnlyCurrentAccount 守住“清除云端数据（保留账号）”：
// 一次删光当前账号的备份，元数据与字节都不再可读，另一个账号的备份不受影响；
// 未带令牌返回 401，重复调用保持 204。
func TestHandlerDeleteAllClearsOnlyCurrentAccount(t *testing.T) {
	c, authSvc := newTestServer(t)
	token := signIn(t, authSvc, "a@b.cn")
	other := signIn(t, authSvc, "c@d.cn")

	for _, body := range []string{"zip-1", "zip-2"} {
		resp := upload(t, c, token, []byte(body), testSchemaVersion)
		resp.Body.Close()
		if resp.StatusCode != http.StatusCreated {
			t.Fatalf("upload %s: %d", body, resp.StatusCode)
		}
	}
	items := listBackups(t, c, token)
	if len(items) != 2 || items[0].Id == nil {
		t.Fatalf("list before clear: %+v", items)
	}
	goneID := *items[0].Id

	resp := upload(t, c, other, []byte("zip-other"), testSchemaVersion)
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("other upload: %d", resp.StatusCode)
	}

	if code := c.JSON(http.MethodDelete, "/v1/backups", token, nil, nil); code != http.StatusNoContent {
		t.Fatalf("clear backups: %d", code)
	}
	if items := listBackups(t, c, token); len(items) != 0 {
		t.Fatalf("backups survived the clear: %+v", items)
	}
	// 下载按 id 找元数据，清空之后必须是 404，而不是空 zip 或 500。
	download := c.Do(http.MethodGet, "/v1/backups/"+goneID, token, nil, nil)
	download.Body.Close()
	if download.StatusCode != http.StatusNotFound {
		t.Fatalf("download after clear: %d", download.StatusCode)
	}
	// 重复调用是幂等的，客户端重试不需要区分“已经空了”。
	if code := c.JSON(http.MethodDelete, "/v1/backups", token, nil, nil); code != http.StatusNoContent {
		t.Fatalf("second clear: %d", code)
	}

	// 另一个账号的数据按账号隔离，不受这次清空影响。
	if items := listBackups(t, c, other); len(items) != 1 {
		t.Fatalf("other account backups changed: %+v", items)
	}

	// 鉴权由中间件负责：没有令牌时处理器根本不会被调用。
	p := testutil.ReadProblem(t, c.Do(http.MethodDelete, "/v1/backups", "", nil, nil))
	if p.Status != http.StatusUnauthorized || p.Code != string(httpx.CodeUnauthorized) {
		t.Fatalf("anonymous clear: %+v", p)
	}
}

// TestHandlerRejectsOversizeSnapshot 守住大小上限在 HTTP 入口：SpoolVerified
// 按 Content-Length 与 MaxBytesReader 拒绝超过上限的包体，service 不再重复判断，
// 错误因此必须以 413 payload_too_large 返回。
func TestHandlerRejectsOversizeSnapshot(t *testing.T) {
	c, authSvc := newTestServer(t)
	token := signIn(t, authSvc, "size@b.cn")

	data := bytes.Repeat([]byte("x"), testMaxBytes+1)
	p := testutil.ReadProblem(t, upload(t, c, token, data, testSchemaVersion))
	if p.Status != http.StatusRequestEntityTooLarge || p.Code != string(httpx.CodePayloadTooLarge) {
		t.Fatalf("oversize: %+v", p)
	}
}

// TestHandlerTruncatesLongDeviceName 守住设备名上限：备份与登录入口共用同一个
// 清洗函数，超过 64 个字符时按字符截断，不整段置空，也不拒绝整份备份。
func TestHandlerTruncatesLongDeviceName(t *testing.T) {
	c, authSvc := newTestServer(t)
	token := signIn(t, authSvc, "long@b.cn")

	data := []byte("zip")
	sum := sha256.Sum256(data)
	resp := c.Do(http.MethodPost, "/v1/backups", token, bytes.NewReader(data), map[string]string{
		"Content-Type":     "application/zip",
		"X-Content-SHA256": hex.EncodeToString(sum[:]),
		"X-Schema-Version": fmt.Sprint(testSchemaVersion),
		"X-Device-Name":    url.PathEscape(strings.Repeat("备", httpx.MaxDeviceNameLength+6)),
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("upload: %d", resp.StatusCode)
	}

	list := listBackups(t, c, token)
	want := strings.Repeat("备", httpx.MaxDeviceNameLength)
	if len(list) != 1 || list[0].DeviceName == nil || *list[0].DeviceName != want {
		t.Fatalf("device name: %+v", list)
	}
}

// TestHandlerDecodesPercentEncodedDeviceName 设备名带中文时客户端按 UTF-8
// 百分号编码放在头里，服务端保存解码后的原文，不能因为一个展示字段拒绝整份备份。
func TestHandlerDecodesPercentEncodedDeviceName(t *testing.T) {
	c, authSvc := newTestServer(t)
	token := signIn(t, authSvc, "name@b.cn")

	data := []byte("zip")
	sum := sha256.Sum256(data)
	resp := c.Do(http.MethodPost, "/v1/backups", token, bytes.NewReader(data), map[string]string{
		"Content-Type":     "application/zip",
		"X-Content-SHA256": hex.EncodeToString(sum[:]),
		"X-Schema-Version": fmt.Sprint(testSchemaVersion),
		"X-Device-Name":    url.PathEscape("知新 0.1.1-dev"),
	})
	resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("upload: %d", resp.StatusCode)
	}

	var list api.BackupList
	if code := c.JSON(http.MethodGet, "/v1/backups", token, nil, &list); code != http.StatusOK {
		t.Fatalf("list: %d", code)
	}
	if len(list.Backups) != 1 || list.Backups[0].DeviceName == nil || *list.Backups[0].DeviceName != "知新 0.1.1-dev" {
		t.Fatalf("device name: %+v", list.Backups)
	}
}
