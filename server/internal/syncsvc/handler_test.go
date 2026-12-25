package syncsvc

import (
	"bytes"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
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

func (a syncAPI) GetV2SyncEvents(w http.ResponseWriter, r *http.Request, params api.GetV2SyncEventsParams) {
	a.sync.Events(w, r, params.XSchemaVersion)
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
	return newTestSyncServerWithOptions(t, 37, true)
}

func newTestSyncServerRaw(t *testing.T, maxSchema int) (*testutil.Client, *auth.Service, *TestStore) {
	t.Helper()
	return newTestSyncServerWithOptions(t, maxSchema, false)
}

func newTestSyncServerWithOptions(t *testing.T, maxSchema int, injectVersion bool) (*testutil.Client, *auth.Service, *TestStore) {
	t.Helper()
	client, authSvc, syncStore, _ := newTestSyncServerWithService(t, maxSchema, injectVersion)
	return client, authSvc, syncStore
}

func newTestSyncServerWithService(t *testing.T, maxSchema int, injectVersion bool) (*testutil.Client, *auth.Service, *TestStore, *Service) {
	t.Helper()
	syncStore := OpenTestStore(t)
	authStore := syncStore.Auth
	authSvc := auth.NewService(authStore, time.Hour, 24*time.Hour)

	svc := NewService(syncStore, 2, maxSchema)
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
	// 不校验，见 TestHandlerSyncPushReplacesPayload。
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

func TestHandlerEnforcesClientSchemaVersion(t *testing.T) {
	c, authSvc, _ := newTestSyncServerRaw(t, 43)
	tok := authtest.SignUp(t, authSvc, "schema-check@b.cn").AccessToken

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
	if st.SchemaVersion != 43 {
		t.Fatalf("state 应带回当前版本：%+v", st)
	}

	for _, version := range []string{"42", "44"} {
		resp := c.Do(http.MethodGet, "/v2/sync/state", tok, nil,
			map[string]string{"X-Schema-Version": version})
		problem := testutil.ReadProblem(t, resp)
		if resp.StatusCode != http.StatusBadRequest || problem.Code != string(httpx.CodeInvalidRequest) {
			t.Fatalf("版本 %s 应回 400 invalid_request：%d %+v", version, resp.StatusCode, problem)
		}
		if problem.Extra["schema_version"] != float64(43) ||
			problem.Extra["reason"] != "schema_mismatch" {
			t.Fatalf("版本 %s 的 extra 缺少当前版本：%+v", version, problem.Extra)
		}
	}

	resp = c.Do(http.MethodGet, "/v2/sync/state", tok, nil, nil)
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("未上报结构版本应被拒绝：%d %s", resp.StatusCode, testutil.ReadBody(t, resp))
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

func TestHandlerRejectsSchemaVersionOnWrites(t *testing.T) {
	c, authSvc, _ := newTestSyncServerRaw(t, 43)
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
		for _, version := range []string{"42", "44"} {
			resp := doJSON(t, c, tc.method, tc.path, tok, tc.body, map[string]string{
				"X-Schema-Version": version,
				"X-Device-Id":      "dev-1",
			})
			problem := testutil.ReadProblem(t, resp)
			if resp.StatusCode != http.StatusBadRequest || problem.Code != string(httpx.CodeInvalidRequest) {
				t.Fatalf("%s 在版本 %s 应回 400 invalid_request：%d %+v", tc.name, version, resp.StatusCode, problem)
			}
			if problem.Extra["schema_version"] != float64(43) ||
				problem.Extra["reason"] != "schema_mismatch" {
				t.Fatalf("%s 在版本 %s 的 extra 缺少当前版本：%+v", tc.name, version, problem.Extra)
			}
		}
	}

	// 被拒绝的请求没有落库，也没有把设备写进名册。
	var st api.SyncState
	resp := doJSON(t, c, http.MethodGet, "/v2/sync/state", tok, nil, map[string]string{"X-Schema-Version": "43"})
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
	c.SetHeader("X-Schema-Version", "43")
	if code := c.JSON(http.MethodGet, "/v1/sync/devices", tok, nil, &devices); code != http.StatusOK || len(devices.Devices) != 0 {
		t.Fatalf("越界请求不应新增设备：%d %+v", code, devices)
	}
}

func TestHandlerSyncPushReplacesPayload(t *testing.T) {
	c, authSvc, _ := newTestSyncServer(t)
	tok := authtest.SignUp(t, authSvc, "payload-replace@b.cn").AccessToken
	base := time.Date(2026, 12, 20, 11, 0, 0, 0, time.UTC)
	at := func(minute int) string { return base.Add(time.Duration(minute) * time.Minute).Format(time.RFC3339Nano) }

	var first api.SyncPushResult
	if code := jsonWithHeaders(t, c, http.MethodPost, "/v2/sync/push", tok, map[string]any{
		"generation": 1,
		"rows": []map[string]any{{
			"table_name": "tag",
			"row_id":     "g1",
			"updated_at": at(0),
			"payload":    map[string]any{"id": "g1", "title": "线代", "description": "保留"},
		}},
	}, &first, nil); code != http.StatusOK || first.Head != 1 || !first.Results[0].Applied {
		t.Fatalf("初次写入：%d %+v", code, first)
	}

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
		t.Fatalf("再次写入：%d %+v", code, second)
	}

	var page api.SyncPullPage
	if code := jsonWithHeaders(t, c, http.MethodGet, "/v2/sync/pull?after_seq=0&generation=1", tok, nil, &page, nil); code != http.StatusOK ||
		len(page.Rows) != 1 || page.Rows[0].Payload == nil {
		t.Fatalf("拉取替换后的行：%d %+v", code, page)
	}
	var payload map[string]any
	if err := json.Unmarshal(*page.Rows[0].Payload, &payload); err != nil {
		t.Fatalf("载荷解码：%v", err)
	}
	if payload["title"] != "高等代数" || len(payload) != 4 || payload["tags"] != `["特征值"]` {
		t.Fatalf("只应保留胜出行的数据：%+v", payload)
	}
	if v, ok := payload["origin_link"]; !ok || v != nil {
		t.Fatalf("新列 origin_link 应保留为 null：%+v", payload)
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
