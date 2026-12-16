package syncsvc

import (
	"bytes"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"strings"
	"testing"
	"time"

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
func (a syncAPI) GetV1SyncDevices(w http.ResponseWriter, r *http.Request, params api.GetV1SyncDevicesParams) {
	a.sync.Devices(w, r, params)
}
func (a syncAPI) PutV1SyncDevices(w http.ResponseWriter, r *http.Request) {
	a.sync.RenameDevice(w, r)
}

func newTestSyncServer(t *testing.T) (*testutil.Client, *auth.Service, Store) {
	t.Helper()
	syncStore := OpenTestStore(t)
	authStore := syncStore.Auth
	authSvc := auth.NewService(authStore, time.Hour, 24*time.Hour)

	svc := NewService(syncStore, 2, 37)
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
	return testutil.NewClient(t, httpx.Chain(mux, httpx.RequestID, httpx.SecurityHeaders)), authSvc, syncStore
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
			"table_name": "learning_goal",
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
	resp := c.Do(http.MethodPost, "/v2/sync/push", tok, strings.NewReader(`{"generation":2,"rows":[{"table_name":"learning_goal","row_id":"g2","updated_at":"`+now+`","payload":{}}]}`),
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

	// 未知字段拒绝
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
			"table_name": "learning_goal",
			"row_id":     "g9",
			"updated_at": now,
			"payload":    map[string]any{"id": "g9", "title": "重基线"},
		}},
	}, &rbOut); code != http.StatusOK || rbOut.Generation != 2 || rbOut.Head != 1 {
		t.Fatalf("POST /v2/sync/rebaseline: %d %+v", code, rbOut)
	}
}
