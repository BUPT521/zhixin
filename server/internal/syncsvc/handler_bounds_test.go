package syncsvc

import (
	"context"
	"encoding/json"
	"errors"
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
)

// stubAuthStore 给处理器用例提供固定的调用者：中间件只按访问令牌摘要查一次会话，
// reject 打开时按令牌无效返回，用于核对 401 边界。其余方法保持嵌入接口的零值。
type stubAuthStore struct {
	auth.Store
	reject bool
}

func (s stubAuthStore) SessionByAccessHash(context.Context, string) (auth.Session, error) {
	if s.reject {
		return auth.Session{}, auth.ErrNotFound
	}
	return auth.Session{
		ID: "session-1", UserID: "user-1", AccessExpires: time.Now().Add(time.Hour),
		ContactVerified: true,
	}, nil
}

// newStubSyncClient 用给定的同步存储替身装配处理器与鉴权中间件；令牌只要非空就
// 通过鉴权，具体校验由 auth 包的用例覆盖。返回的 authStore 可以打开 reject。
func newStubSyncClient(t *testing.T, st Store) (*testutil.Client, *Handler, *stubAuthStore) {
	t.Helper()
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	store := &stubAuthStore{}
	authSvc := auth.NewService(store, time.Hour, 24*time.Hour)
	h := NewHandler(NewService(st, 2, 43), log, 0)
	handler := testutil.NewServer(syncAPI{sync: h}, auth.Middleware(authSvc, log), httpx.RecordPattern)
	c := testutil.NewClient(t, handler)
	c.SetHeader("X-Schema-Version", "43")
	return c, h, store
}

// TestHandlerSyncRoutesRequireBearer 核对同步与设备名册的每条路由都在鉴权之后：
// 不带令牌回 401 并带 WWW-Authenticate，令牌无效同样回 401。
func TestHandlerSyncRoutesRequireBearer(t *testing.T) {
	for _, tc := range []struct {
		name   string
		method string
		path   string
	}{
		{"状态", http.MethodGet, "/v2/sync/state"},
		{"同步通知", http.MethodGet, "/v2/sync/events"},
		{"推送", http.MethodPost, "/v2/sync/push"},
		{"拉取", http.MethodGet, "/v2/sync/pull?after_seq=0"},
		{"重基线", http.MethodPost, "/v2/sync/rebaseline"},
		{"重基线开始", http.MethodPost, "/v2/sync/rebaseline/start"},
		{"重基线分块", http.MethodPost, "/v2/sync/rebaseline/6f6b1c7e-8d8c-4b2e-9f31-6d0f4f9b1a2c/chunk"},
		{"重基线提交", http.MethodPost, "/v2/sync/rebaseline/6f6b1c7e-8d8c-4b2e-9f31-6d0f4f9b1a2c/commit"},
		{"设备列表", http.MethodGet, "/v1/sync/devices"},
		{"设备重命名", http.MethodPut, "/v1/sync/devices"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			c, _, _ := newStubSyncClient(t, &stubStore{})
			resp := c.Do(tc.method, tc.path, "", strings.NewReader("{}"), map[string]string{"Content-Type": "application/json"})
			problem := testutil.ReadProblem(t, resp)
			if resp.StatusCode != http.StatusUnauthorized || problem.Code != string(httpx.CodeUnauthorized) {
				t.Fatalf("匿名请求应回 401：%d %+v", resp.StatusCode, problem)
			}
			if got := resp.Header.Get("WWW-Authenticate"); !strings.Contains(got, `Bearer realm="zhixin"`) {
				t.Fatalf("401 应带 WWW-Authenticate，得到 %q", got)
			}

			c, _, authStore := newStubSyncClient(t, &stubStore{})
			authStore.reject = true
			resp = c.Do(tc.method, tc.path, "revoked-token", strings.NewReader("{}"), map[string]string{"Content-Type": "application/json"})
			problem = testutil.ReadProblem(t, resp)
			if resp.StatusCode != http.StatusUnauthorized || problem.Code != string(httpx.CodeUnauthorized) {
				t.Fatalf("无效令牌应回 401：%d %+v", resp.StatusCode, problem)
			}
			if !strings.Contains(resp.Header.Get("WWW-Authenticate"), "invalid_token") {
				t.Fatalf("无效令牌的 401 应标 invalid_token，得到 %q", resp.Header.Get("WWW-Authenticate"))
			}
		})
	}
}

// TestHandlerSyncBindingAndBounds 核对绑定层与参数边界：请求体不是 JSON、路径
// 里的会话编号不是 UUID、拉取游标与页大小越界都回 400 invalid_request；版本越界
// 时这些接口同样先拒绝结构版本不符的请求，不进入请求体解析。
func TestHandlerSyncBindingAndBounds(t *testing.T) {
	now := time.Now().UTC().Truncate(time.Second)
	row := map[string]any{"table_name": "tag", "row_id": "g1", "updated_at": now, "payload": map[string]any{"id": "g1"}}
	sessionID := "6f6b1c7e-8d8c-4b2e-9f31-6d0f4f9b1a2c"
	for _, tc := range []struct {
		name string
		// skipSchemaHeader 为真时不带越界的 X-Schema-Version：UUID 路径参数与整数
		// 查询参数由生成代码在中间件之前绑定，绑定失败时走不到处理器里的版本检查；
		// 设备重命名这条路由本身不接收结构版本，名册是只读视图。
		skipSchemaHeader bool
		method           string
		path             string
		body             any
	}{
		{name: "推送请求体不是 JSON", method: http.MethodPost, path: "/v2/sync/push", body: "{not json"},
		{name: "推送请求体是数组", method: http.MethodPost, path: "/v2/sync/push", body: "[]"},
		{name: "重基线请求体不是 JSON", method: http.MethodPost, path: "/v2/sync/rebaseline", body: "{"},
		{name: "重基线缺 expected_head", method: http.MethodPost, path: "/v2/sync/rebaseline", body: map[string]any{"rows": []any{}}},
		{name: "重基线开始请求体不是 JSON", method: http.MethodPost, path: "/v2/sync/rebaseline/start", body: "}"},
		{name: "重基线开始缺 expected_head", method: http.MethodPost, path: "/v2/sync/rebaseline/start", body: map[string]any{"expected_generation": 1}},
		{name: "分块请求体不是 JSON", method: http.MethodPost, path: "/v2/sync/rebaseline/" + sessionID + "/chunk", body: "{"},
		{name: "分块会话编号不是 UUID", skipSchemaHeader: true, method: http.MethodPost, path: "/v2/sync/rebaseline/not-a-uuid/chunk", body: map[string]any{"rows": []any{row}}},
		{name: "提交会话编号不是 UUID", skipSchemaHeader: true, method: http.MethodPost, path: "/v2/sync/rebaseline/not-a-uuid/commit"},
		{name: "设备重命名请求体不是 JSON", skipSchemaHeader: true, method: http.MethodPut, path: "/v1/sync/devices", body: "{"},
		{name: "拉取游标为负", method: http.MethodGet, path: "/v2/sync/pull?after_seq=-1"},
		{name: "拉取世代为负", method: http.MethodGet, path: "/v2/sync/pull?generation=-2"},
		{name: "页大小为 0", method: http.MethodGet, path: "/v2/sync/pull?limit=0"},
		{name: "页大小超过上限", method: http.MethodGet, path: "/v2/sync/pull?limit=1001"},
		{name: "页大小不是整数", skipSchemaHeader: true, method: http.MethodGet, path: "/v2/sync/pull?limit=many"},
	} {
		headers := []map[string]string{nil}
		if !tc.skipSchemaHeader {
			headers = append(headers, map[string]string{"X-Schema-Version": "99"})
		}
		for _, header := range headers {
			c, _, _ := newStubSyncClient(t, &stubStore{})
			resp := doJSON(t, c, tc.method, tc.path, "token", tc.body, header)
			problem := testutil.ReadProblem(t, resp)
			if resp.StatusCode != http.StatusBadRequest || problem.Code != string(httpx.CodeInvalidRequest) {
				t.Fatalf("%s（请求头 %v）应回 400 invalid_request：%d %+v", tc.name, header, resp.StatusCode, problem)
			}
			if header != nil && problem.Extra["reason"] != "schema_mismatch" {
				t.Fatalf("%s 在越界版本下应带 schema_mismatch：%+v", tc.name, problem.Extra)
			}
		}
	}

	// 页大小取上限时照常返回一页，服务层收到的上限就是 1000。
	st := &stubStore{}
	c, _, _ := newStubSyncClient(t, st)
	var page api.SyncPullPage
	if code := c.JSON(http.MethodGet, "/v2/sync/pull?limit=1000", "token", nil, &page); code != http.StatusOK {
		t.Fatalf("页大小取上限应回 200，得到 %d", code)
	}
	if st.pullLimit != MaxPull {
		t.Fatalf("服务层应收到底层页大小 %d，得到 %d", MaxPull, st.pullLimit)
	}

	// 推送请求里的未知外层字段仍按通用 JSON 绑定拒绝。
	c, _, _ = newStubSyncClient(t, &stubStore{})
	resp := c.Do(http.MethodPost, "/v2/sync/push", "token",
		strings.NewReader(`{"generation":1,"rows":[],"extra":true}`), map[string]string{"Content-Type": "application/json"})
	if problem := testutil.ReadProblem(t, resp); problem.Status != http.StatusBadRequest {
		t.Fatalf("未知外层字段应回 400：%+v", problem)
	}
}

// TestHandlerSyncRosterRecordsDevice 核对带 X-Device-Id 的同步请求把设备写进
// 名册：状态与推送不推进位置，拉取按本页起点记，世代为 0 或要求重对齐时记 0，
// 上报的结构版本原样写入；名册写入失败只记日志，不影响本次响应。
func TestHandlerSyncRosterRecordsDevice(t *testing.T) {
	now := time.Date(2026, 12, 20, 15, 0, 0, 0, time.UTC)
	st := &stubStore{state: State{Head: 3, Generation: 1}, devices: []Device{
		{DeviceID: "phone-1", Alias: "主力手机", SyncedSeq: 3, LastSeen: now},
		{DeviceID: "tablet-1", Alias: "", SyncedSeq: 0, LastSeen: now.Add(-time.Hour)},
	}}
	c, _, _ := newStubSyncClient(t, st)

	resp := doJSON(t, c, http.MethodGet, "/v2/sync/state", "token", nil,
		map[string]string{"X-Device-Id": "  phone-1  ", "X-Schema-Version": "43"})
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("状态查询：%d", resp.StatusCode)
	}
	_ = resp.Body.Close()
	// 记录状态快照的世代，不推进设备游标。
	if len(st.touches) != 1 || st.touches[0] != (touchCall{UserID: "user-1", DeviceID: "phone-1", Position: 0, Generation: 1, SchemaVersion: 43}) {
		t.Fatalf("状态查询应把设备记进名册：%+v", st.touches)
	}

	// 设备列表：同时记录本次请求的设备，不推进位置，并返回名册。
	st.touches = nil
	var devices api.SyncDeviceList
	resp = c.Do(http.MethodGet, "/v1/sync/devices", "token", nil,
		map[string]string{"X-Device-Id": "tablet-1", "X-Schema-Version": "43"})
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("设备列表：%d", resp.StatusCode)
	}
	if err := json.NewDecoder(resp.Body).Decode(&devices); err != nil {
		t.Fatalf("解码设备列表：%v", err)
	}
	_ = resp.Body.Close()
	if len(devices.Devices) != 2 || devices.Devices[0].DeviceId != "phone-1" || devices.Devices[0].Alias != "主力手机" ||
		devices.Devices[0].SyncedSeq != 3 || devices.Devices[1].DeviceId != "tablet-1" {
		t.Fatalf("设备列表内容不符：%+v", devices.Devices)
	}
	if len(st.touches) != 1 || st.touches[0] != (touchCall{UserID: "user-1", DeviceID: "tablet-1", Position: 0, SchemaVersion: 43}) {
		t.Fatalf("设备列表应记录本次请求的设备：%+v", st.touches)
	}
	if st.devicesLimit != 50 {
		t.Fatalf("名册应最多取 50 条，得到 %d", st.devicesLimit)
	}

	// 拉取：正常世代按本页起点记，世代为 0 与要求重对齐时记 0。
	for _, tc := range []struct {
		name string
		page PullPage
		path string
		want int64
	}{
		{"正常世代按游标记", PullPage{Head: 9, Generation: 2}, "/v2/sync/pull?after_seq=7&generation=2", 7},
		{"位置不超过本页头游标", PullPage{Head: 5, Generation: 2}, "/v2/sync/pull?after_seq=7&generation=2", 5},
		{"首次拉取记 0", PullPage{Head: 5, Generation: 2}, "/v2/sync/pull?after_seq=7", 0},
		{"要求重对齐记 0", PullPage{Head: 5, Generation: 3, ResetRequired: true}, "/v2/sync/pull?after_seq=7&generation=1", 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			st := &stubStore{pullPage: tc.page}
			c, _, _ := newStubSyncClient(t, st)
			resp := c.Do(http.MethodGet, tc.path, "token", nil, map[string]string{"X-Device-Id": "phone-1", "X-Schema-Version": "43"})
			if resp.StatusCode != http.StatusOK {
				t.Fatalf("拉取：%d", resp.StatusCode)
			}
			_ = resp.Body.Close()
			if len(st.touches) != 1 || st.touches[0].Position != tc.want || st.touches[0].Generation != tc.page.Generation || st.touches[0].SchemaVersion != 43 {
				t.Fatalf("拉取应把设备位置记为 %d：%+v", tc.want, st.touches)
			}
		})
	}

	// 推送把设备交给存储层的推送事务，不再单独写名册。
	st = &stubStore{pushResult: PushResult{Head: 1, Generation: 1}}
	c, _, _ = newStubSyncClient(t, st)
	row := map[string]any{"table_name": "tag", "row_id": "g1", "updated_at": now, "payload": map[string]any{"id": "g1"}}
	resp = doJSON(t, c, http.MethodPost, "/v2/sync/push", "token",
		map[string]any{"generation": 1, "rows": []any{row}}, map[string]string{"X-Device-Id": "phone-1"})
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("推送：%d", resp.StatusCode)
	}
	_ = resp.Body.Close()
	if st.pushDevice != "phone-1" || len(st.touches) != 0 {
		t.Fatalf("推送应把设备交给存储层：%q %+v", st.pushDevice, st.touches)
	}

	// 名册写入失败只记日志：响应仍然是 200。
	st = &stubStore{state: State{Head: 1, Generation: 1}, touchErr: errors.New("roster unavailable")}
	c, _, _ = newStubSyncClient(t, st)
	if code := c.JSON(http.MethodGet, "/v2/sync/state", "token", nil, nil); code != http.StatusOK {
		t.Fatalf("名册写入失败不应影响状态查询：%d", code)
	}
}

func TestHandlerPullLimitsEncodedJSON(t *testing.T) {
	now := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	payload := json.RawMessage(`{"text":"` + strings.Repeat("x<y&&y>z", 100) + `"}`)
	row := Row{TableName: api.Material, RowID: "m", ServerSeq: 1, UpdatedAt: now, Payload: payload}
	second := Row{TableName: api.Tag, RowID: strings.Repeat("\x01", 90), ServerSeq: 3, UpdatedAt: now, DeletedAt: &now}
	store := &stubStore{pullPage: PullPage{Head: 3, Generation: 2, Rows: []Row{row, second}}}
	c, h, _ := newStubSyncClient(t, store)
	// 存储估算两行都能放下，但第二行主键的 JSON 转义会使整页超限。
	h.svc.maxPullBytes = 1300
	pull := func(path string) api.SyncPullPage {
		t.Helper()
		resp := c.Do(http.MethodGet, path, "token", nil, nil)
		defer resp.Body.Close()
		body, err := io.ReadAll(resp.Body)
		if err != nil || resp.StatusCode != http.StatusOK || int64(len(body)) > h.svc.maxPullBytes {
			t.Fatalf("pull status=%d bytes=%d err=%v", resp.StatusCode, len(body), err)
		}
		if !strings.Contains(string(body), `"updated_at":"2026-01-01T00:00:00.000Z"`) {
			t.Fatalf("分页后须保留客户端回显的三位毫秒：%s", body)
		}
		var page api.SyncPullPage
		if err := json.Unmarshal(body, &page); err != nil {
			t.Fatal(err)
		}
		return page
	}
	page := pull("/v2/sync/pull?generation=2")
	if page.Head != 3 || page.Generation != 2 || !page.HasMore || len(page.Rows) != 1 ||
		page.Rows[0].ServerSeq != 1 || page.Rows[0].Payload == nil || string(*page.Rows[0].Payload) != string(payload) {
		t.Fatalf("first page: %+v", page)
	}
	store.pullPage.Rows = []Row{second}
	page = pull("/v2/sync/pull?generation=2&after_seq=1")
	if page.HasMore || len(page.Rows) != 1 || page.Rows[0].RowId != second.RowID || page.Rows[0].DeletedAt == nil {
		t.Fatalf("last page: %+v", page)
	}
	h.svc.maxPullBytes = 300
	resp := c.Do(http.MethodGet, "/v2/sync/pull?generation=2&after_seq=1", "token", nil, nil)
	if problem := testutil.ReadProblem(t, resp); problem.Status != 413 || problem.Code != "payload_too_large" {
		t.Fatalf("oversized first row: %+v", problem)
	}
}

func TestHandlerPullSkipsIntermediateRosterWrite(t *testing.T) {
	for _, tc := range []struct {
		name      string
		page      PullPage
		path      string
		wantTouch bool
		wantPos   int64
	}{
		{"中间页跳过名册写入", PullPage{Head: 10, Generation: 2, HasMore: true}, "/v2/sync/pull?after_seq=5&generation=2", false, 0},
		{"末页写入游标", PullPage{Head: 10, Generation: 2, HasMore: false}, "/v2/sync/pull?after_seq=10&generation=2", true, 10},
		{"首次拉取即使有后续页仍登记设备", PullPage{Head: 10, Generation: 2, HasMore: true}, "/v2/sync/pull?after_seq=5", true, 0},
		{"要求重对齐即使有后续页仍重置设备游标", PullPage{Head: 10, Generation: 3, HasMore: true, ResetRequired: true}, "/v2/sync/pull?after_seq=5&generation=1", true, 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			st := &stubStore{pullPage: tc.page}
			c, _, _ := newStubSyncClient(t, st)
			resp := c.Do(http.MethodGet, tc.path, "token", nil, map[string]string{
				"X-Device-Id":      "phone-1",
				"X-Schema-Version": "43",
			})
			if resp.StatusCode != http.StatusOK {
				t.Fatalf("拉取：%d", resp.StatusCode)
			}
			_ = resp.Body.Close()
			if !tc.wantTouch {
				if len(st.touches) != 0 {
					t.Fatalf("中间页不应写名册：%+v", st.touches)
				}
				return
			}
			if len(st.touches) != 1 || st.touches[0].Position != tc.wantPos || st.touches[0].SchemaVersion != 43 {
				t.Fatalf("预期写入位置 %d，实际 %+v", tc.wantPos, st.touches)
			}
		})
	}
}

// TestHandlerRosterWriteSuppression 核对清除云端数据期间的只读请求跳过名册写入：
// 抑制标记放在请求上下文里，recordDevice 看到之后不再触达存储。
func TestHandlerRosterWriteSuppression(t *testing.T) {
	st := &stubStore{}
	h := NewHandler(NewService(st, 2, 43), slog.New(slog.NewTextHandler(io.Discard, nil)), 0)
	if RosterWriteSuppressed(context.Background()) {
		t.Fatal("默认不应抑制名册写入")
	}
	suppressed := SuppressRosterWrite(context.Background())
	if !RosterWriteSuppressed(suppressed) {
		t.Fatal("抑制标记应能从上下文读出")
	}
	h.recordDevice(suppressed, "user-1", "phone-1", 3, 1, 43)
	if len(st.touches) != 0 {
		t.Fatalf("抑制期间不应写名册：%+v", st.touches)
	}
	h.recordDevice(context.Background(), "user-1", "phone-1", 3, 1, 43)
	if len(st.touches) != 1 || st.touches[0].DeviceID != "phone-1" || st.touches[0].Position != 3 {
		t.Fatalf("未抑制时应写名册：%+v", st.touches)
	}
}

// TestHandlerRenameDeviceValidation 核对设备重命名把服务层的无效参数与未知设备
// 分别映射成 400 与 404，成功时返回更新后的名册行。
func TestHandlerRenameDeviceValidation(t *testing.T) {
	cases := []struct {
		name   string
		body   map[string]any
		err    error
		status int
		code   httpx.Code
	}{
		{"设备标识为空", map[string]any{"device_id": "  ", "alias": "手机"}, nil, http.StatusBadRequest, httpx.CodeInvalidRequest},
		{"设备标识含 NUL", map[string]any{"device_id": "phone\x001", "alias": "手机"}, nil, http.StatusBadRequest, httpx.CodeInvalidRequest},
		{"别名超长", map[string]any{"device_id": "phone-1", "alias": strings.Repeat("字", 65)}, nil, http.StatusBadRequest, httpx.CodeInvalidRequest},
		{"未知设备", map[string]any{"device_id": "phone-1", "alias": "手机"}, ErrDeviceNotFound, http.StatusNotFound, httpx.CodeNotFound},
		{"存储故障", map[string]any{"device_id": "phone-1", "alias": "手机"}, errors.New("boom"), http.StatusInternalServerError, httpx.CodeInternal},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			st := &stubStore{renameErr: tc.err}
			c, _, _ := newStubSyncClient(t, st)
			resp := doJSON(t, c, http.MethodPut, "/v1/sync/devices", "token", tc.body, nil)
			problem := testutil.ReadProblem(t, resp)
			if resp.StatusCode != tc.status || problem.Code != string(tc.code) {
				t.Fatalf("应回 %d %s：%d %+v", tc.status, tc.code, resp.StatusCode, problem)
			}
		})
	}

	st := &stubStore{renameResult: Device{DeviceID: "phone-1", Alias: "主力手机", SyncedSeq: 2, LastSeen: time.Now()}}
	c, _, _ := newStubSyncClient(t, st)
	var device api.SyncDevice
	if code := c.JSON(http.MethodPut, "/v1/sync/devices", "token", map[string]any{
		"device_id": " phone-1 ", "alias": " 主力手机 ",
	}, &device); code != http.StatusOK {
		t.Fatalf("重命名应回 200，得到 %d", code)
	}
	if device.DeviceId != "phone-1" || device.Alias != "主力手机" || device.SyncedSeq != 2 {
		t.Fatalf("重命名响应不符：%+v", device)
	}
	if st.renameID != "phone-1" || st.renameAlias != "主力手机" {
		t.Fatalf("服务层应把裁剪后的值交给存储：%q %q", st.renameID, st.renameAlias)
	}
}

// TestHandlerNewHandlerClampsMaxBytes 核对请求体上限的兜底与夹取：非正值取同步
// 请求的默认上限，超过默认上限时按默认上限算。
func TestHandlerNewHandlerClampsMaxBytes(t *testing.T) {
	svc := NewService(&stubStore{}, 2, 43)
	for _, tc := range []struct {
		name string
		in   int64
		want int64
	}{
		{"零值取默认", 0, MaxRequestBytes},
		{"负值取默认", -1, MaxRequestBytes},
		{"小于默认时保留", 4096, 4096},
		{"超过默认时夹到默认", MaxRequestBytes * 2, MaxRequestBytes},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := NewHandler(svc, slog.Default(), tc.in).maxBytes; got != tc.want {
				t.Fatalf("上限应为 %d，得到 %d", tc.want, got)
			}
		})
	}
}
