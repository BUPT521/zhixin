package retention

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/testutil"
	"golang.org/x/time/rate"
)

// testAPI 只接本包的路由；其余路由没有覆盖，被调用时会 panic。
type testAPI struct {
	testutil.Base
	h *Handler
}

func (a testAPI) PostV1TelemetryActive(w http.ResponseWriter, r *http.Request)   { a.h.Report(w, r) }
func (a testAPI) PostV1TelemetryDevice(w http.ResponseWriter, r *http.Request)   { a.h.Device(w, r) }
func (a testAPI) PostV1TelemetryFeatures(w http.ResponseWriter, r *http.Request) { a.h.Features(w, r) }

func newTestServer(t *testing.T, store Store, limits *httpx.Limiter) *testutil.Client {
	t.Helper()
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	svc := NewService(store, []byte("test-secret"), time.UTC)
	svc.now = func() time.Time { return time.Date(2026, 11, 18, 10, 0, 0, 0, time.UTC) }
	handler := NewHandler(svc, log, 1<<20, limits, httpx.RemoteHost)
	return testutil.NewClient(t, testutil.NewServer(testAPI{h: handler}))
}

func report(t *testing.T, c *testutil.Client, body any) (int, []byte) {
	t.Helper()
	return postTelemetry(t, c, "/v1/telemetry/active", body)
}

func postTelemetry(t *testing.T, c *testutil.Client, path string, body any) (int, []byte) {
	t.Helper()
	resp := c.Do(http.MethodPost, path, "", strings.NewReader(mustJSON(t, body)),
		map[string]string{"Content-Type": "application/json"})
	return resp.StatusCode, testutil.ReadBody(t, resp)
}

func mustJSON(t *testing.T, v any) string {
	t.Helper()
	b, err := json.Marshal(v)
	if err != nil {
		t.Fatalf("marshal: %v", err)
	}
	return string(b)
}

func TestFeatureLimitBeforeDeduplication(t *testing.T) {
	store := OpenTestStore(t)
	c := newTestServer(t, store, nil)
	features := make([]string, MaxFeatures+1)
	for i := range features {
		features[i] = "search"
	}
	for _, endpoint := range []string{"active", "device", "features"} {
		path := "/v1/telemetry/" + endpoint
		body := map[string]any{"install_id": "0123456789abcdef", "features": features}
		if code, _ := postTelemetry(t, c, path, body); code != http.StatusBadRequest {
			t.Errorf("%s: 17 entries returned %d", path, code)
		}
		body["features"] = features[:MaxFeatures]
		if code, _ := postTelemetry(t, c, path, body); code != http.StatusNoContent {
			t.Errorf("%s: 16 entries returned %d", path, code)
		}
	}
	if n := store.count(t, "SELECT count(*) FROM install_feature_active"); n != 1 {
		t.Fatalf("feature rows = %d", n)
	}
}

func TestReportStoresOneRowPerInstallPerDay(t *testing.T) {
	store := OpenTestStore(t, "u1", "user-1")
	c := newTestServer(t, store, nil)

	body := map[string]any{
		"install_id": "0f8fad5b-d9cb-469f-a165-70867728950e",
	}
	for i := 0; i < 2; i++ {
		if code, resp := report(t, c, body); code != http.StatusNoContent {
			t.Fatalf("第 %d 次上报应返回 204，得到 %d：%s", i+1, code, resp)
		}
	}
	if got := store.count(t, "SELECT count(*) FROM install_active"); got != 1 {
		t.Fatalf("同一标识同一天应只留一行，得到 %d", got)
	}
	if got := store.count(t, "SELECT count(*) FROM device_active"); got != 1 {
		t.Fatalf("未登录活跃也应写入全设备日活一行，得到 %d", got)
	}
}

func TestTelemetrySuccessReturnsServerDayWindow(t *testing.T) {
	store := OpenTestStore(t, "u1", "user-1")
	c := newTestServer(t, store, nil)
	const id = "0f8fad5b-d9cb-469f-a165-70867728950e"
	for _, path := range []string{"/v1/telemetry/active", "/v1/telemetry/device", "/v1/telemetry/features"} {
		resp := c.Do(http.MethodPost, path, "",
			strings.NewReader(mustJSON(t, map[string]any{
				"install_id": id,
				"features":   []string{"library"},
			})),
			map[string]string{"Content-Type": "application/json"})
		if resp.StatusCode != http.StatusNoContent {
			t.Fatalf("%s 应返回 204，得到 %d：%s", path, resp.StatusCode, testutil.ReadBody(t, resp))
		}
		// 服务端 now 固定在 2026-11-18 10:00 UTC，距离下一个零点还有 14 小时。
		if got := resp.Header.Get("X-Zhixin-Day"); got != "2026-11-18" {
			t.Fatalf("%s 的自然日头 = %q", path, got)
		}
		if got := resp.Header.Get("X-Zhixin-Day-Remaining-Seconds"); got != strconv.Itoa(14*60*60) {
			t.Fatalf("%s 的自然日剩余秒数 = %q", path, got)
		}
		resp.Body.Close()
	}
}

func TestReportStoresProfileAndDeduplicatedFeatures(t *testing.T) {
	store := OpenTestStore(t, "u1", "user-1")
	c := newTestServer(t, store, nil)
	body := map[string]any{
		"install_id":  "0f8fad5b-d9cb-469f-a165-70867728950e",
		"app_version": "0.5.0-dev+7",
		"platform":    "android",
		"features":    []string{"library", "search", "library"},
	}
	for i := 0; i < 2; i++ {
		if code, resp := report(t, c, body); code != http.StatusNoContent {
			t.Fatalf("带版本、平台与功能的重复上报应返回 204，得到 %d：%s", code, resp)
		}
	}
	var version, platform string
	if err := store.SQL.QueryRow(t.Context(),
		"SELECT app_version, platform FROM device_active").Scan(&version, &platform); err != nil {
		t.Fatal(err)
	}
	if version != "0.5.0-dev+7" || platform != "android" {
		t.Fatalf("profile = %q %q", version, platform)
	}
	if got := store.count(t, "SELECT count(*) FROM install_feature_active"); got != 2 {
		t.Fatalf("重复功能应按主键去重，得到 %d 行", got)
	}
	if got := store.count(t, "SELECT count(*) FROM install_active"); got != 1 {
		t.Fatalf("匿名活跃仍应保留一行，得到 %d", got)
	}
}

func TestReportOnlyInstallIDStillWorksAndProfileDoesNotRegress(t *testing.T) {
	store := OpenTestStore(t, "u1", "user-1")
	c := newTestServer(t, store, nil)
	const id = "0f8fad5b-d9cb-469f-a165-70867728950e"
	if code, resp := report(t, c, map[string]any{"install_id": id}); code != http.StatusNoContent {
		t.Fatalf("只发 install_id 应返回 204，得到 %d：%s", code, resp)
	}
	if code, resp := report(t, c, map[string]any{"install_id": id, "app_version": "0.5.0", "platform": "android"}); code != http.StatusNoContent {
		t.Fatalf("同一天补版本平台应返回 204，得到 %d：%s", code, resp)
	}
	if code, resp := report(t, c, map[string]any{"install_id": id}); code != http.StatusNoContent {
		t.Fatalf("再只发 install_id 应返回 204，得到 %d：%s", code, resp)
	}
	var version, platform string
	if err := store.SQL.QueryRow(t.Context(), "SELECT app_version, platform FROM device_active").Scan(&version, &platform); err != nil {
		t.Fatal(err)
	}
	if version != "0.5.0" || platform != "android" {
		t.Fatalf("空值不应覆盖已记录的版本平台：%q %q", version, platform)
	}
}

func TestFeaturesEndpointWritesOnlyFeatureRows(t *testing.T) {
	store := OpenTestStore(t, "u1", "user-1")
	c := newTestServer(t, store, nil)
	body := map[string]any{
		"install_id": "0f8fad5b-d9cb-469f-a165-70867728950e",
		"features":   []string{"ai_chat", "sync_backup", "ai_chat"},
	}
	resp := c.Do(http.MethodPost, "/v1/telemetry/features", "", strings.NewReader(mustJSON(t, body)),
		map[string]string{"Content-Type": "application/json"})
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("features 上报应返回 204，得到 %d：%s", resp.StatusCode, testutil.ReadBody(t, resp))
	}
	resp.Body.Close()
	if got := store.count(t, "SELECT count(*) FROM install_active"); got != 0 {
		t.Fatalf("功能补报不应写 install_active，得到 %d 行", got)
	}
	if got := store.count(t, "SELECT count(*) FROM device_active"); got != 0 {
		t.Fatalf("功能补报不应写 device_active，得到 %d 行", got)
	}
	if got := store.count(t, "SELECT count(*) FROM install_feature_active"); got != 2 {
		t.Fatalf("功能补报应去重写入功能表，得到 %d 行", got)
	}
	// 同一天重复补报与下一次新功能只补增量，都由主键幂等。
	next := map[string]any{
		"install_id": "0f8fad5b-d9cb-469f-a165-70867728950e",
		"features":   []string{"ai_chat", "memory"},
	}
	resp = c.Do(http.MethodPost, "/v1/telemetry/features", "", strings.NewReader(mustJSON(t, next)),
		map[string]string{"Content-Type": "application/json"})
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("delta 上报应返回 204，得到 %d", resp.StatusCode)
	}
	resp.Body.Close()
	if got := store.count(t, "SELECT count(*) FROM install_feature_active"); got != 3 {
		t.Fatalf("增量后应有 3 行，得到 %d", got)
	}
	if got := store.count(t, "SELECT count(*) FROM user_active"); got != 0 {
		t.Fatalf("功能上报不应写 user_active，得到 %d 行", got)
	}
}

func TestDeviceEndpointWritesAllDeviceActiveWithoutAnonymousOrAccountActive(t *testing.T) {
	store := OpenTestStore(t, "u1", "user-1")
	c := newTestServer(t, store, nil)
	body := map[string]any{
		"install_id":  "0f8fad5b-d9cb-469f-a165-70867728950e",
		"app_version": "0.5.0-dev+7",
		"platform":    "android",
		"features":    []string{"ai_chat", "ai_chat"},
	}
	for i := 0; i < 2; i++ {
		if code, resp := postTelemetry(t, c, "/v1/telemetry/device", body); code != http.StatusNoContent {
			t.Fatalf("登录设备第 %d 次上报应返回 204，得到 %d：%s", i+1, code, resp)
		}
	}
	var version, platform string
	if err := store.SQL.QueryRow(t.Context(),
		"SELECT app_version, platform FROM device_active").Scan(&version, &platform); err != nil {
		t.Fatal(err)
	}
	if version != "0.5.0-dev+7" || platform != "android" {
		t.Fatalf("登录设备版本平台不对：%q %q", version, platform)
	}
	if got := store.count(t, "SELECT count(*) FROM device_active"); got != 1 {
		t.Fatalf("同一登录设备同一天只应有一行，得到 %d", got)
	}
	if got := store.count(t, "SELECT count(*) FROM install_feature_active"); got != 1 {
		t.Fatalf("登录设备功能位应去重保存，得到 %d", got)
	}
	if got := store.count(t, "SELECT count(*) FROM install_active"); got != 0 {
		t.Fatalf("登录设备不应写匿名活跃，得到 %d", got)
	}
	if got := store.count(t, "SELECT count(*) FROM user_active"); got != 0 {
		t.Fatalf("登录设备上报不应写账号活跃，得到 %d", got)
	}
}

func TestReportRejectsInvalidProfileOrFeatures(t *testing.T) {
	c := newTestServer(t, OpenTestStore(t, "u1", "user-1"), nil)
	cases := []map[string]any{
		{"install_id": "0f8fad5b-d9cb-469f-a165-70867728950e", "app_version": "0.5.0 bad"},
		{"install_id": "0f8fad5b-d9cb-469f-a165-70867728950e", "app_version": strings.Repeat("a", 65)},
		{"install_id": "0f8fad5b-d9cb-469f-a165-70867728950e", "platform": "plan9"},
		{"install_id": "0f8fad5b-d9cb-469f-a165-70867728950e", "features": []string{"unknown"}},
	}
	for _, path := range []string{"/v1/telemetry/active", "/v1/telemetry/device"} {
		for _, body := range cases {
			if code, resp := postTelemetry(t, c, path, body); code != http.StatusBadRequest {
				t.Fatalf("%s 非法遥测字段应返回 400，得到 %d：%s", path, code, resp)
			}
		}
	}
}

func TestReportKeepsDistinctInstallsApart(t *testing.T) {
	store := OpenTestStore(t, "u1", "user-1")
	c := newTestServer(t, store, nil)
	for _, id := range []string{
		"0f8fad5b-d9cb-469f-a165-70867728950e",
		"6ba7b810-9dad-11d1-80b4-00c04fd430c8",
	} {
		if code, resp := report(t, c, map[string]any{"install_id": id}); code != http.StatusNoContent {
			t.Fatalf("上报 %s 应返回 204，得到 %d：%s", id, code, resp)
		}
	}
	if got := store.count(t, "SELECT count(*) FROM install_active"); got != 2 {
		t.Fatalf("两个标识应各留一行，得到 %d", got)
	}
}

func TestReportRejectsInvalidInput(t *testing.T) {
	cases := []struct {
		name string
		body map[string]any
	}{
		{"缺安装标识", map[string]any{}},
		{"安装标识太短", map[string]any{"install_id": "short"}},
		{"安装标识太长", map[string]any{"install_id": strings.Repeat("a", 129)}},
		{"安装标识夹带空格", map[string]any{"install_id": "0f8fad5b d9cb 469f a165 70867728950e"}},
		{"未知字段", map[string]any{"install_id": "0f8fad5b-d9cb-469f-a165-70867728950e", "date": "2026-11-18"}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			c := newTestServer(t, OpenTestStore(t, "u1", "user-1"), nil)
			code, body := report(t, c, tc.body)
			if code != http.StatusBadRequest {
				t.Fatalf("应返回 400，得到 %d：%s", code, body)
			}
			var p testutil.Problem
			if err := json.Unmarshal(body, &p); err != nil {
				t.Fatalf("decode problem: %v", err)
			}
			if p.Code != "invalid_request" {
				t.Fatalf("problem code 应为 invalid_request，得到 %q", p.Code)
			}
		})
	}
}

func TestReportStopsAfterRateLimit(t *testing.T) {
	limits := httpx.New(rate.Limit(0.001), 1, time.Minute)
	c := newTestServer(t, OpenTestStore(t, "u1", "user-1"), limits)
	if code, resp := report(t, c, map[string]any{"install_id": "0f8fad5b-d9cb-469f-a165-70867728950e"}); code != http.StatusNoContent {
		t.Fatalf("第一条应被接受，得到 %d：%s", code, resp)
	}
	if code, resp := report(t, c, map[string]any{"install_id": "6ba7b810-9dad-11d1-80b4-00c04fd430c8"}); code != http.StatusTooManyRequests {
		t.Fatalf("紧接的一条应被限流，得到 %d：%s", code, resp)
	}
}

// 全局桶与按地址的桶同时生效：地址桶放行时，全局桶用完照样限流。
func TestReportStopsAfterGlobalRateLimit(t *testing.T) {
	c, handler := newTestServerWithHandler(t, OpenTestStore(t, "u1", "user-1"))
	handler.SetGlobalLimiter(httpx.New(rate.Limit(0.001), 1, time.Minute))
	if code, resp := report(t, c, map[string]any{"install_id": "0f8fad5b-d9cb-469f-a165-70867728950e"}); code != http.StatusNoContent {
		t.Fatalf("第一条应被接受，得到 %d：%s", code, resp)
	}
	if code, resp := report(t, c, map[string]any{"install_id": "6ba7b810-9dad-11d1-80b4-00c04fd430c8"}); code != http.StatusTooManyRequests {
		t.Fatalf("全局桶用完之后应返回 429，得到 %d：%s", code, resp)
	}
}

// newTestServerWithHandler 与 newTestServer 相同，另外把处理器交给调用方，便于
// 补装配动作，例如设置全局限流器。
func newTestServerWithHandler(t *testing.T, store Store) (*testutil.Client, *Handler) {
	t.Helper()
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	svc := NewService(store, []byte("test-secret"), time.UTC)
	svc.now = func() time.Time { return time.Date(2026, 11, 18, 10, 0, 0, 0, time.UTC) }
	handler := NewHandler(svc, log, 1<<20, nil, httpx.RemoteHost)
	return testutil.NewClient(t, testutil.NewServer(testAPI{h: handler})), handler
}

// failingStore 模拟数据库写入失败，用来核对处理器把存储故障报成 500。
type failingStore struct{}

func (failingStore) RecordInstallActive(context.Context, string, string, string, string, []string) error {
	return errors.New("db down")
}
func (failingStore) RecordDeviceActive(context.Context, string, string, string, string, []string) error {
	return errors.New("db down")
}
func (failingStore) MarkInstallFeatures(context.Context, string, string, []string) error {
	return errors.New("db down")
}
func (failingStore) MarkUserActive(context.Context, string, string) error {
	return errors.New("db down")
}
func (failingStore) PruneInstallsBefore(context.Context, string) error {
	return errors.New("db down")
}
func (failingStore) PruneDeviceActiveBefore(context.Context, string) error {
	return errors.New("db down")
}
func (failingStore) PruneInstallFeaturesBefore(context.Context, string) error {
	return errors.New("db down")
}
func (failingStore) PruneUsersBefore(context.Context, string) error {
	return errors.New("db down")
}

func TestReportReportsStoreFailure(t *testing.T) {
	c := newTestServer(t, failingStore{}, nil)
	code, body := report(t, c, map[string]any{"install_id": "0f8fad5b-d9cb-469f-a165-70867728950e"})
	if code != http.StatusInternalServerError {
		t.Fatalf("存储失败应返回 500，得到 %d：%s", code, body)
	}
	var p testutil.Problem
	if err := json.Unmarshal(body, &p); err != nil {
		t.Fatalf("decode problem: %v", err)
	}
	if p.Code != "internal" {
		t.Fatalf("problem code 应为 internal，得到 %q", p.Code)
	}
}
