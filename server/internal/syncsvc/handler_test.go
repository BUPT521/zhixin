package syncsvc

import (
	"bytes"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/testutil"
	"github.com/BUPT521/zhixin/server/internal/testutil/authtest"
)

type syncAPI struct {
	sync *Handler
	api.ServerInterface
}

func (a syncAPI) GetV2SyncState(w http.ResponseWriter, r *http.Request, params api.GetV2SyncStateParams) {
	a.sync.State(w, r, params)
}
func (a syncAPI) PostV2SyncPush(w http.ResponseWriter, r *http.Request, params api.PostV2SyncPushParams) {
	a.sync.Push(w, r, params)
}
func (a syncAPI) GetV2SyncPull(w http.ResponseWriter, r *http.Request, params api.GetV2SyncPullParams) {
	a.sync.Pull(w, r, params)
}
func (a syncAPI) PostV2SyncRebaseline(w http.ResponseWriter, r *http.Request, params api.PostV2SyncRebaselineParams) {
	a.sync.Rebaseline(w, r, params)
}
func (a syncAPI) PostV2SyncRebaselineStart(w http.ResponseWriter, r *http.Request, params api.PostV2SyncRebaselineStartParams) {
	a.sync.RebaselineStart(w, r, params)
}
func (a syncAPI) PostV2SyncRebaselineSessionIdChunk(w http.ResponseWriter, r *http.Request, sessionId uuid.UUID, params api.PostV2SyncRebaselineSessionIdChunkParams) {
	a.sync.RebaselineChunk(w, r, sessionId, params)
}
func (a syncAPI) PostV2SyncRebaselineSessionIdCommit(w http.ResponseWriter, r *http.Request, sessionId uuid.UUID, params api.PostV2SyncRebaselineSessionIdCommitParams) {
	a.sync.RebaselineCommit(w, r, sessionId, params)
}
func (a syncAPI) GetV1SyncDevices(w http.ResponseWriter, r *http.Request, params api.GetV1SyncDevicesParams) {
	a.sync.Devices(w, r, params)
}
func (a syncAPI) PutV1SyncDevices(w http.ResponseWriter, r *http.Request) {
	a.sync.RenameDevice(w, r)
}

func newTestSyncServer(t *testing.T) (*testutil.Client, *auth.Service, *TestStore) {
	t.Helper()
	return newTestSyncServerWithRange(t, 37, 37)
}

// newTestSyncServerWithRange 用给定的结构版本区间装配测试服务；客户端与线上
// 客户端一样上报 X-Schema-Version，缺失时补成区间上限（ADR-0159）。
func newTestSyncServerWithRange(t *testing.T, minSchema, maxSchema int) (*testutil.Client, *auth.Service, *TestStore) {
	t.Helper()
	return newTestSyncServerWithOptions(t, minSchema, maxSchema, true)
}

// newTestSyncServerRaw 不补 X-Schema-Version，用于核对旧客户端与越界请求。
func newTestSyncServerRaw(t *testing.T, minSchema, maxSchema int) (*testutil.Client, *auth.Service, *TestStore) {
	t.Helper()
	return newTestSyncServerWithOptions(t, minSchema, maxSchema, false)
}

func newTestSyncServerWithOptions(t *testing.T, minSchema, maxSchema int, injectVersion bool) (*testutil.Client, *auth.Service, *TestStore) {
	t.Helper()
	client, authSvc, syncStore, _ := newTestSyncServerWithService(t, minSchema, maxSchema, injectVersion)
	return client, authSvc, syncStore
}

func newTestSyncServerWithService(t *testing.T, minSchema, maxSchema int, injectVersion bool) (*testutil.Client, *auth.Service, *TestStore, *Service) {
	t.Helper()
	syncStore := OpenTestStore(t)
	authStore := syncStore.Auth
	authSvc := auth.NewService(authStore, time.Hour, 24*time.Hour)

	svc := NewService(syncStore, 2, maxSchema, minSchema)
	h := NewHandler(svc, slog.Default(), MaxRequestBytes)

	mux := http.NewServeMux()
	api.HandlerWithOptions(syncAPI{sync: h}, api.StdHTTPServerOptions{
		BaseRouter: mux,
		Middlewares: []api.MiddlewareFunc{
			auth.Middleware(authSvc, slog.Default()),
			httpx.RecordPattern,
		},
		ErrorHandlerFunc: httpx.BindingErrorHandler,
	})
	client := testutil.NewClient(t, httpx.Chain(mux, httpx.RequestID, httpx.SecurityHeaders))
	if injectVersion {
		// 生成的处理器在中间件之前解析请求头，所以版本头必须由客户端带上，
		// 不能靠中间件补。
		client.SetHeader("X-Schema-Version", strconv.Itoa(maxSchema))
	}
	return client, authSvc, syncStore, svc
}

func jsonWithHeaders(t *testing.T, c *testutil.Client, method, path, token string, in, out any, headers map[string]string) int {
	t.Helper()
	var body io.Reader
	if in != nil {
		b, err := json.Marshal(in)
		if err != nil {
			t.Fatalf("%s %s: marshal: %v", method, path, err)
		}
		body = bytes.NewReader(b)
	}
	hdrs := map[string]string{"Content-Type": "application/json"}
	for k, v := range headers {
		hdrs[k] = v
	}
	resp := c.Do(method, path, token, body, hdrs)
	defer resp.Body.Close()
	if out != nil {
		if err := json.NewDecoder(resp.Body).Decode(out); err != nil && err != io.EOF {
			t.Fatalf("%s %s: decode: %v", method, path, err)
		}
	}
	return resp.StatusCode
}

func TestHandlerSyncV2RoundTripAndDevices(t *testing.T) {
	c, authSvc, _ := newTestSyncServer(t)
	tok := authtest.SignUp(t, authSvc, "syncv2@b.cn").AccessToken

	var st api.SyncState
	if code := c.JSON(http.MethodGet, "/v2/sync/state", tok, nil, &st); code != http.StatusOK ||
		st.Head != 0 || st.Generation != 1 || st.SyncProtocolVersion != 2 || st.SchemaVersion != 37 {
		t.Fatalf("GET /v2/sync/state: %d %+v", code, st)
	}

	now := time.Date(2026, 12, 15, 14, 0, 0, 0, time.UTC).Format(time.RFC3339Nano)
	var pushOut api.SyncPushResult
	if code := jsonWithHeaders(t, c, http.MethodPost, "/v2/sync/push", tok, map[string]any{
		"generation": 1,
		"rows": []map[string]any{{
			"table_name": "tag",
			"row_id":     "g1",
			"updated_at": now,
			"payload":    map[string]any{"id": "g1", "title": "离散数学"},
		}},
	}, &pushOut, map[string]string{"X-Device-Id": "phone-1"}); code != http.StatusOK || pushOut.Head != 1 {
		t.Fatalf("POST /v2/sync/push: %d %+v", code, pushOut)
	}

	var pullOut api.SyncPullPage
	if code := jsonWithHeaders(t, c, http.MethodGet, "/v2/sync/pull?after_seq=0&generation=1", tok, nil, &pullOut,
		map[string]string{"X-Device-Id": "phone-1"}); code != http.StatusOK || len(pullOut.Rows) != 1 || pullOut.Rows[0].RowId != "g1" {
		t.Fatalf("GET /v2/sync/pull: %d %+v", code, pullOut)
	}

	// generation 错配返回 409 conflict + extra.reason=generation_mismatch
	resp := c.Do(http.MethodPost, "/v2/sync/push", tok, strings.NewReader(`{"generation":2,"rows":[{"table_name":"tag","row_id":"g2","updated_at":"`+now+`","payload":{}}]}`),
		map[string]string{"Content-Type": "application/json"})
	p := testutil.ReadProblem(t, resp)
	if p.Status != http.StatusConflict || p.Code != "conflict" || p.Extra["reason"] != "generation_mismatch" {
		t.Fatalf("generation mismatch problem: %+v", p)
	}

	// 设备名册更新与重命名
	var dev api.SyncDevice
	if code := c.JSON(http.MethodPut, "/v1/sync/devices", tok, map[string]any{
		"device_id": "phone-1", "alias": "主力手机",
	}, &dev); code != http.StatusOK || dev.Alias != "主力手机" {
		t.Fatalf("PUT /v1/sync/devices: %d %+v", code, dev)
	}

	// 请求外层（传输层字段）的未知字段仍按通用 JSON 绑定拒绝；载荷内部的未知业务键
	// 不校验，见 TestHandlerSyncPushPayloadCompatibility。
	resp = c.Do(http.MethodPost, "/v2/sync/push", tok, strings.NewReader(`{"generation":1,"extra":true,"rows":[]}`),
		map[string]string{"Content-Type": "application/json"})
	if bad := testutil.ReadProblem(t, resp); bad.Status != http.StatusBadRequest {
		t.Fatalf("unknown field should be 400, got %+v", bad)
	}

	// 重基线递增 generation 并更新 head
	for _, tc := range []struct {
		body   string
		status int
	}{
		{`{"rows":[],"expected_generation":1}`, 400},
		{`{"rows":[],"expected_generation":1,"expected_head":0}`, 409},
		{`{"expected_generation":1,"expected_head":1}`, 400},
	} {
		resp := c.Do(http.MethodPost, "/v2/sync/rebaseline", tok, strings.NewReader(tc.body), map[string]string{"Content-Type": "application/json"})
		if problem := testutil.ReadProblem(t, resp); problem.Status != tc.status {
			t.Fatalf("%s: %+v", tc.body, problem)
		}
	}
	var rbOut api.SyncRebaselineResult
	if code := c.JSON(http.MethodPost, "/v2/sync/rebaseline", tok, map[string]any{
		"expected_generation": 1, "expected_head": pushOut.Head,
		"rows": []map[string]any{{
			"table_name": "tag",
			"row_id":     "g9",
			"updated_at": now,
			"payload":    map[string]any{"id": "g9", "title": "重基线"},
		}},
	}, &rbOut); code != http.StatusOK || rbOut.Generation != 2 || rbOut.Head != 1 {
		t.Fatalf("POST /v2/sync/rebaseline: %d %+v", code, rbOut)
	}
}

// TestHandlerEnforcesClientSchemaRange 核对结构版本按区间放行（ADR-0159）：状态查询
// 返回两端，区间之外的请求在读写云端数据之前被拒绝并带回当前区间，缺失请求头的
// 旧客户端仍按 42 处理。
func TestHandlerEnforcesClientSchemaRange(t *testing.T) {
	c, authSvc, _ := newTestSyncServerRaw(t, 42, 43)
	tok := authtest.SignUp(t, authSvc, "schema-range@b.cn").AccessToken

	// 区间上限 43：状态查询返回两端，客户端按范围判断能否同步。
	var st api.SyncState
	resp := c.Do(http.MethodGet, "/v2/sync/state", tok, nil,
		map[string]string{"X-Schema-Version": "43"})
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("GET /v2/sync/state: %d %s", resp.StatusCode, testutil.ReadBody(t, resp))
	}
	if err := json.NewDecoder(resp.Body).Decode(&st); err != nil {
		t.Fatalf("decode state: %v", err)
	}
	_ = resp.Body.Close()
	if st.SchemaVersion != 43 || st.MinClientSchemaVersion != 42 {
		t.Fatalf("state 应带回区间：%+v", st)
	}

	// 低于下限与高于上限都拒绝，extra 带回当前区间，客户端据此提示升级应用或
	// 等待服务端更新。
	for _, version := range []string{"41", "44"} {
		resp := c.Do(http.MethodGet, "/v2/sync/state", tok, nil,
			map[string]string{"X-Schema-Version": version})
		problem := testutil.ReadProblem(t, resp)
		if resp.StatusCode != http.StatusBadRequest || problem.Code != string(httpx.CodeInvalidRequest) {
			t.Fatalf("版本 %s 应回 400 invalid_request：%d %+v", version, resp.StatusCode, problem)
		}
		if problem.Extra["schema_version"] != float64(43) ||
			problem.Extra["min_client_schema_version"] != float64(42) {
			t.Fatalf("版本 %s 的 extra 缺少当前区间：%+v", version, problem.Extra)
		}
	}

	// 旧客户端不带这个请求头，按 42 处理；42 仍在区间内，照常同步。
	resp = c.Do(http.MethodGet, "/v2/sync/state", tok, nil, nil)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("旧客户端应继续同步：%d %s", resp.StatusCode, testutil.ReadBody(t, resp))
	}
	_ = resp.Body.Close()
}

// doJSON 发一次带自定义请求头的 JSON 请求并返回响应，调用方负责关闭响应体。
func doJSON(t *testing.T, c *testutil.Client, method, path, token string, in any, headers map[string]string) *http.Response {
	t.Helper()
	var body io.Reader
	if in != nil {
		encoded, err := json.Marshal(in)
		if err != nil {
			t.Fatalf("%s %s: marshal: %v", method, path, err)
		}
		body = bytes.NewReader(encoded)
	}
	hdrs := map[string]string{"Content-Type": "application/json"}
	for k, v := range headers {
		hdrs[k] = v
	}
	return c.Do(method, path, token, body, hdrs)
}

// TestHandlerRejectsSchemaVersionOnWrites 核对推送、拉取与重建同样在读写云端数据
// 之前按结构版本区间拒绝（ADR-0159）：越界返回 400 并带当前区间，被拒绝的请求
// 不写行、不新增设备名册记录。
func TestHandlerRejectsSchemaVersionOnWrites(t *testing.T) {
	c, authSvc, _ := newTestSyncServerRaw(t, 42, 43)
	tok := authtest.SignUp(t, authSvc, "schema-writes@b.cn").AccessToken
	now := time.Now().UTC().Format(time.RFC3339Nano)

	cases := []struct {
		name   string
		method string
		path   string
		body   any
	}{
		{"push", http.MethodPost, "/v2/sync/push", map[string]any{
			"generation": 1,
			"rows": []map[string]any{{
				"table_name": "tag",
				"row_id":     "g1",
				"updated_at": now,
				"payload":    map[string]any{"id": "g1"},
			}},
		}},
		{"pull", http.MethodGet, "/v2/sync/pull?after_seq=0&generation=1", nil},
		{"rebaseline", http.MethodPost, "/v2/sync/rebaseline", map[string]any{
			"generation":    1,
			"expected_head": 0,
			"rows":          []any{},
		}},
	}
	for _, tc := range cases {
		for _, version := range []string{"41", "44"} {
			resp := doJSON(t, c, tc.method, tc.path, tok, tc.body, map[string]string{
				"X-Schema-Version": version,
				"X-Device-Id":      "dev-1",
			})
			problem := testutil.ReadProblem(t, resp)
			if resp.StatusCode != http.StatusBadRequest || problem.Code != string(httpx.CodeInvalidRequest) {
				t.Fatalf("%s 在版本 %s 应回 400 invalid_request：%d %+v", tc.name, version, resp.StatusCode, problem)
			}
			if problem.Extra["schema_version"] != float64(43) ||
				problem.Extra["min_client_schema_version"] != float64(42) {
				t.Fatalf("%s 在版本 %s 的 extra 缺少当前区间：%+v", tc.name, version, problem.Extra)
			}
		}
	}

	// 被拒绝的请求没有落库，也没有把设备写进名册。
	var st api.SyncState
	resp := doJSON(t, c, http.MethodGet, "/v2/sync/state", tok, nil, map[string]string{"X-Schema-Version": "42"})
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("state: %d %s", resp.StatusCode, testutil.ReadBody(t, resp))
	}
	if err := json.NewDecoder(resp.Body).Decode(&st); err != nil {
		t.Fatalf("decode state: %v", err)
	}
	_ = resp.Body.Close()
	if st.Head != 0 {
		t.Fatalf("越界请求不应写入行：head=%d", st.Head)
	}
	var devices api.SyncDeviceList
	if code := c.JSON(http.MethodGet, "/v1/sync/devices", tok, nil, &devices); code != http.StatusOK || len(devices.Devices) != 0 {
		t.Fatalf("越界请求不应新增设备：%d %+v", code, devices)
	}
}

// TestHandlerRequiresSchemaHeaderWhenFloorRises 核对最低版本提高到 43 之后，不带
// X-Schema-Version 的旧客户端按 42 处理并被拒绝，返回的区间可以提示升级应用。
func TestHandlerRequiresSchemaHeaderWhenFloorRises(t *testing.T) {
	c, authSvc, _ := newTestSyncServerRaw(t, 43, 43)
	tok := authtest.SignUp(t, authSvc, "schema-floor@b.cn").AccessToken

	resp := c.Do(http.MethodGet, "/v2/sync/state", tok, nil, nil)
	problem := testutil.ReadProblem(t, resp)
	if resp.StatusCode != http.StatusBadRequest || problem.Code != string(httpx.CodeInvalidRequest) {
		t.Fatalf("旧客户端在最低版本 43 时应被拒绝：%d %+v", resp.StatusCode, problem)
	}
	if problem.Extra["schema_version"] != float64(43) ||
		problem.Extra["min_client_schema_version"] != float64(43) {
		t.Fatalf("缺少当前区间：%+v", problem.Extra)
	}
}

// TestHandlerSyncPushPayloadCompatibility 固化 Sync v2 载荷协议口径（ADR-0154 决定 5）：
// 服务端只校验传输层必需字段，载荷内部不按表列集合校验键，未知键原样保留、缺可选列
// 允许；写入胜出时按顶层键合并，墓碑整行清空载荷。请求外层字段仍按通用绑定严格解码。
func TestHandlerSyncPushPayloadCompatibility(t *testing.T) {
	c, authSvc, _ := newTestSyncServer(t)
	tok := authtest.SignUp(t, authSvc, "payload-compat@b.cn").AccessToken
	base := time.Date(2026, 12, 20, 11, 0, 0, 0, time.UTC)
	at := func(minute int) string { return base.Add(time.Duration(minute) * time.Minute).Format(time.RFC3339Nano) }

	// 1. 旧客户端少列写入，附带未来版本才有的未知键：不拒绝，原样保留。
	var first api.SyncPushResult
	if code := jsonWithHeaders(t, c, http.MethodPost, "/v2/sync/push", tok, map[string]any{
		"generation": 1,
		"rows": []map[string]any{{
			"table_name": "tag",
			"row_id":     "g1",
			"updated_at": at(0),
			"payload":    map[string]any{"id": "g1", "title": "线代", "future_column": "保留"},
		}},
	}, &first, nil); code != http.StatusOK || first.Head != 1 || !first.Results[0].Applied {
		t.Fatalf("旧客户端少列载荷写入：%d %+v", code, first)
	}

	// 2. 新客户端多列写入：新增 tags 与 origin_link。
	var second api.SyncPushResult
	if code := jsonWithHeaders(t, c, http.MethodPost, "/v2/sync/push", tok, map[string]any{
		"generation": 1,
		"rows": []map[string]any{{
			"table_name": "tag",
			"row_id":     "g1",
			"updated_at": at(1),
			"payload":    map[string]any{"id": "g1", "title": "高等代数", "tags": `["特征值"]`, "origin_link": nil},
		}},
	}, &second, nil); code != http.StatusOK || second.Head != 2 || !second.Results[0].Applied {
		t.Fatalf("新客户端多列载荷写入：%d %+v", code, second)
	}

	// 3. 拉取到的载荷同时包含两端键：新列与未知键都保留，同键以新值为准。
	var page api.SyncPullPage
	if code := jsonWithHeaders(t, c, http.MethodGet, "/v2/sync/pull?after_seq=0&generation=1", tok, nil, &page, nil); code != http.StatusOK ||
		len(page.Rows) != 1 || page.Rows[0].Payload == nil {
		t.Fatalf("拉取合并后的行：%d %+v", code, page)
	}
	var merged map[string]any
	if err := json.Unmarshal(*page.Rows[0].Payload, &merged); err != nil {
		t.Fatalf("载荷解码：%v", err)
	}
	if merged["title"] != "高等代数" || merged["future_column"] != "保留" || merged["tags"] != `["特征值"]` {
		t.Fatalf("两次写入的键集合应合并保留：%+v", merged)
	}
	if v, ok := merged["origin_link"]; !ok || v != nil {
		t.Fatalf("新列 origin_link 应保留为 null：%+v", merged)
	}

	// 4. 必需字段缺失或不合法时返回 400 invalid_request。
	for _, body := range []string{
		`{"generation":1,"rows":[{"table_name":"tag","row_id":"g2","payload":{"id":"g2"}}]}`,
		`{"generation":1,"rows":[{"table_name":"tag","row_id":"g2","updated_at":"` + at(2) + `"}]}`,
		`{"generation":1,"rows":[{"row_id":"g2","updated_at":"` + at(2) + `","payload":{"id":"g2"}}]}`,
		`{"generation":1,"rows":[{"table_name":"tag","updated_at":"` + at(2) + `","payload":{"id":"g2"}}]}`,
		`{"generation":1,"rows":[{"table_name":"tag","row_id":"g2","updated_at":"` + at(2) + `","payload":["id"]}]}`,
		`{"generation":1,"rows":[{"table_name":"unknown_table","row_id":"g2","updated_at":"` + at(2) + `","payload":{"id":"g2"}}]}`,
	} {
		resp := c.Do(http.MethodPost, "/v2/sync/push", tok, strings.NewReader(body),
			map[string]string{"Content-Type": "application/json"})
		if problem := testutil.ReadProblem(t, resp); problem.Status != http.StatusBadRequest ||
			problem.Code != string(httpx.CodeInvalidRequest) {
			t.Fatalf("缺少必需字段应回 400 invalid_request：%s -> %+v", body, problem)
		}
	}

	// 5. 墓碑整行清空载荷，旧键值不残留。
	var tomb api.SyncPushResult
	if code := jsonWithHeaders(t, c, http.MethodPost, "/v2/sync/push", tok, map[string]any{
		"generation": 1,
		"rows": []map[string]any{{
			"table_name": "tag",
			"row_id":     "g1",
			"updated_at": at(3),
			"deleted_at": at(3),
			"payload":    map[string]any{"id": "g1", "title": "墓碑前的正文"},
		}},
	}, &tomb, nil); code != http.StatusOK || !tomb.Results[0].Applied {
		t.Fatalf("墓碑推送：%d %+v", code, tomb)
	}
	var tombPage api.SyncPullPage
	if code := jsonWithHeaders(t, c, http.MethodGet, "/v2/sync/pull?after_seq=2&generation=1", tok, nil, &tombPage, nil); code != http.StatusOK ||
		len(tombPage.Rows) != 1 || tombPage.Rows[0].DeletedAt == nil || tombPage.Rows[0].Payload != nil {
		t.Fatalf("墓碑应清空载荷：%d %+v", code, tombPage)
	}
}

// TestSyncProblemLegacyBaselineMapping 固化迁移 0023 的 409 响应形状：升级前已有
// 云端数据的账号在推送与拉取上都会收到它，客户端按 extra.reason 识别并提示用户
// 确认重建云端，不把它当成普通的云端数据变化。
func TestSyncProblemLegacyBaselineMapping(t *testing.T) {
	h := &Handler{}
	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/v2/sync/push", nil)
	if !h.writeSyncProblem(rec, req, ErrLegacyBaseline, "", nil) {
		t.Fatal("ErrLegacyBaseline 应映射成 problem 响应")
	}
	problem := testutil.ReadProblem(t, rec.Result())
	if rec.Code != http.StatusConflict || problem.Code != string(httpx.CodeConflict) ||
		problem.Extra["reason"] != "legacy_baseline" || problem.Extra["resource"] != "sync" {
		t.Fatalf("409 legacy_baseline 响应形状：%d %+v", rec.Code, problem)
	}
}

// TestHandlerLegacyBaselineConflictUntilRebaseline 覆盖迁移 0023 的账号状态：
// 升级前已有云端行的账号在推送与拉取上都返回 409 legacy_baseline，状态查询仍然
// 可用；用户在一台已投影到 43 的设备上确认重建云端之后标记清除，同一账号恢复
// 推送与拉取。用例需要真实 PostgreSQL，未设置 ZHIXIN_TEST_DATABASE_URL 时跳过。
func TestHandlerLegacyBaselineConflictUntilRebaseline(t *testing.T) {
	c, authSvc, store := newTestSyncServer(t)
	tok := authtest.SignUp(t, authSvc, "legacy-baseline@b.cn")
	token := tok.AccessToken
	now := time.Date(2026, 12, 20, 12, 0, 0, 0, time.UTC)
	at := func(minute int) string {
		return now.Add(time.Duration(minute) * time.Minute).Format(time.RFC3339Nano)
	}

	// 建立一条升级前已有的云端行。
	var pushed api.SyncPushResult
	if code := jsonWithHeaders(t, c, http.MethodPost, "/v2/sync/push", token, map[string]any{
		"generation": 1,
		"rows": []map[string]any{{
			"table_name": "tag",
			"row_id":     "legacy-1",
			"updated_at": at(0),
			"payload":    map[string]any{"id": "legacy-1", "name": "升级前的标签"},
		}},
	}, &pushed, nil); code != http.StatusOK || pushed.Head != 1 {
		t.Fatalf("建立升级前的云端行：%d %+v", code, pushed)
	}

	// 迁移 0023 给 head > 0 的账号打上标记。
	store.SetLegacyBaseline(t, tok.UserID, true)

	// 推送被拒绝：409 conflict + extra.reason=legacy_baseline，且不写入新行。
	resp := c.Do(http.MethodPost, "/v2/sync/push", token, strings.NewReader(
		`{"generation":1,"rows":[{"table_name":"tag","row_id":"blocked","updated_at":"`+at(1)+`","payload":{"id":"blocked","name":"不该写入"}}]}`),
		map[string]string{"Content-Type": "application/json"})
	problem := testutil.ReadProblem(t, resp)
	if resp.StatusCode != http.StatusConflict || problem.Code != string(httpx.CodeConflict) ||
		problem.Extra["reason"] != "legacy_baseline" {
		t.Fatalf("推送应返回 409 legacy_baseline：%d %+v", resp.StatusCode, problem)
	}

	// 拉取同样被拒绝，旧行不交给客户端。
	resp = c.Do(http.MethodGet, "/v2/sync/pull?after_seq=0&generation=1", token, nil, nil)
	problem = testutil.ReadProblem(t, resp)
	if resp.StatusCode != http.StatusConflict || problem.Extra["reason"] != "legacy_baseline" {
		t.Fatalf("拉取应返回 409 legacy_baseline：%d %+v", resp.StatusCode, problem)
	}

	// 状态查询仍然可用：客户端据此核对确认前的世代与 head。
	var state api.SyncState
	if code := c.JSON(http.MethodGet, "/v2/sync/state", token, nil, &state); code != http.StatusOK ||
		state.Head != 1 || state.Generation != 1 {
		t.Fatalf("拦住的账号仍应能读状态：%d %+v", code, state)
	}

	// 一台已经投影到 43 的设备确认重建云端：服务端在同一事务内清空标记。
	var rebased api.SyncRebaselineResult
	if code := c.JSON(http.MethodPost, "/v2/sync/rebaseline", token, map[string]any{
		"expected_generation": 1,
		"expected_head":       1,
		"rows": []map[string]any{{
			"table_name": "tag",
			"row_id":     "rebuilt-1",
			"updated_at": at(2),
			"payload":    map[string]any{"id": "rebuilt-1", "name": "重建后的标签"},
		}},
	}, &rebased); code != http.StatusOK || rebased.Generation != 2 || rebased.Head != 1 {
		t.Fatalf("确认重建云端：%d %+v", code, rebased)
	}

	// 标记已清除：同一账号按新世代恢复推送与拉取。
	var after api.SyncPushResult
	if code := jsonWithHeaders(t, c, http.MethodPost, "/v2/sync/push", token, map[string]any{
		"generation": 2,
		"rows": []map[string]any{{
			"table_name": "tag",
			"row_id":     "after-rebuild",
			"updated_at": at(3),
			"payload":    map[string]any{"id": "after-rebuild", "name": "重建之后的标签"},
		}},
	}, &after, nil); code != http.StatusOK || after.Head != 2 {
		t.Fatalf("重建之后应恢复推送：%d %+v", code, after)
	}
	var page api.SyncPullPage
	if code := jsonWithHeaders(t, c, http.MethodGet, "/v2/sync/pull?after_seq=0&generation=2", token, nil, &page, nil); code != http.StatusOK ||
		len(page.Rows) != 2 {
		t.Fatalf("重建之后应恢复拉取：%d %+v", code, page)
	}
}
