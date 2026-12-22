package syncsvc

import (
	"bytes"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/metrics"
	"github.com/BUPT521/zhixin/server/internal/testutil"
)

// TestSyncMetricOutcome 核对同步指标的结果标签：正常、三类冲突、存储满、会话
// 不存在、参数与体积错误各自归档，其余错误统一归到 error。
func TestSyncMetricOutcome(t *testing.T) {
	for _, tc := range []struct {
		name string
		err  error
		want string
	}{
		{"成功", nil, "ok"},
		{"旧基线冲突", ErrLegacyBaseline, "conflict"},
		{"世代错配", ErrGenerationMismatch, "conflict"},
		{"基线已变化", ErrBaselineChanged, "conflict"},
		{"存储已满", ErrStorageFull, "storage_full"},
		{"会话不存在", ErrRebaselineSessionNotFound, "not_found"},
		{"会话已过期", ErrRebaselineSessionExpired, "not_found"},
		{"请求无效", ErrInvalid, "invalid"},
		{"推送体积超限", ErrPushTooLarge, "invalid"},
		{"拉取体积超限", ErrPullTooLarge, "invalid"},
		{"单块超限", ErrRebaselineChunkTooLarge, "invalid"},
		{"累计超限", ErrRebaselineTooLarge, "invalid"},
		{"结构版本越界", ErrSchemaVersionOutOfRange, "invalid"},
		{"存储故障", errors.New("database is down"), "error"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := syncMetricOutcome(tc.err); got != tc.want {
				t.Fatalf("结果标签应为 %q，得到 %q", tc.want, got)
			}
		})
	}
}

// TestHandlerSyncProblemMapping 核对处理器把服务层与存储层的错误映射成契约里的
// 状态码、code 与 extra.reason：冲突带出云端世代与头游标，体积错误与存储满回
// 413，会话不存在回 404，其余未识别错误回 500。
func TestHandlerSyncProblemMapping(t *testing.T) {
	now := time.Now().UTC().Truncate(time.Second)
	row := map[string]any{"table_name": "tag", "row_id": "g1", "updated_at": now, "payload": map[string]any{"id": "g1"}}
	pushBody := map[string]any{"generation": 1, "rows": []any{row}}
	sessionID := "6f6b1c7e-8d8c-4b2e-9f31-6d0f4f9b1a2c"
	boom := errors.New("database is down")
	cases := []struct {
		name   string
		st     *stubStore
		method string
		path   string
		body   any
		status int
		code   httpx.Code
		reason string
		extra  map[string]any
	}{
		{
			"状态查询存储故障", &stubStore{stateErr: boom},
			http.MethodGet, "/v2/sync/state", nil,
			http.StatusInternalServerError, httpx.CodeInternal, "", nil,
		},
		{
			"推送存储已满", &stubStore{pushErr: ErrStorageFull},
			http.MethodPost, "/v2/sync/push", pushBody,
			http.StatusRequestEntityTooLarge, httpx.CodeStorageFull, "", nil,
		},
		{
			"推送体积超限", &stubStore{pushErr: ErrPushTooLarge},
			http.MethodPost, "/v2/sync/push", pushBody,
			http.StatusRequestEntityTooLarge, httpx.CodePayloadTooLarge, "", nil,
		},
		{
			"推送基线已变化", &stubStore{pushErr: ErrBaselineChanged},
			http.MethodPost, "/v2/sync/push", pushBody,
			http.StatusConflict, httpx.CodeConflict, "baseline_changed", nil,
		},
		{
			"推送存储故障", &stubStore{pushErr: boom},
			http.MethodPost, "/v2/sync/push", pushBody,
			http.StatusInternalServerError, httpx.CodeInternal, "", nil,
		},
		{
			"拉取世代错配", &stubStore{pullErr: ErrGenerationMismatch, pullPage: PullPage{Generation: 5, Head: 9}},
			http.MethodGet, "/v2/sync/pull?after_seq=1&generation=2", nil,
			http.StatusConflict, httpx.CodeConflict, "generation_mismatch",
			map[string]any{"generation": float64(5), "head": float64(9)},
		},
		{
			"拉取体积超限", &stubStore{pullErr: ErrPullTooLarge},
			http.MethodGet, "/v2/sync/pull?after_seq=0&generation=1", nil,
			http.StatusRequestEntityTooLarge, httpx.CodePayloadTooLarge, "", nil,
		},
		{
			"拉取存储故障", &stubStore{pullErr: boom},
			http.MethodGet, "/v2/sync/pull?after_seq=0&generation=1", nil,
			http.StatusInternalServerError, httpx.CodeInternal, "", nil,
		},
		{
			"重基线基线已变化", &stubStore{rbErr: ErrBaselineChanged},
			http.MethodPost, "/v2/sync/rebaseline",
			map[string]any{"expected_generation": 1, "expected_head": 0, "rows": []any{}},
			http.StatusConflict, httpx.CodeConflict, "baseline_changed", nil,
		},
		{
			"重基线存储故障", &stubStore{rbErr: boom},
			http.MethodPost, "/v2/sync/rebaseline",
			map[string]any{"expected_generation": 1, "expected_head": 0, "rows": []any{}},
			http.StatusInternalServerError, httpx.CodeInternal, "", nil,
		},
		{
			"开始世代错配", &stubStore{startErr: ErrGenerationMismatch, startSession: RebaselineSession{Generation: 2, Head: 4}},
			http.MethodPost, "/v2/sync/rebaseline/start",
			map[string]any{"expected_generation": 1, "expected_head": 0},
			http.StatusConflict, httpx.CodeConflict, "generation_mismatch",
			map[string]any{"generation": float64(2), "head": float64(4)},
		},
		{
			"开始返回的会话编号不是 UUID", &stubStore{startSession: RebaselineSession{SessionID: "not-a-uuid"}},
			http.MethodPost, "/v2/sync/rebaseline/start",
			map[string]any{"expected_generation": 1, "expected_head": 0},
			http.StatusInternalServerError, httpx.CodeInternal, "", nil,
		},
		{
			"开始存储故障", &stubStore{startErr: boom},
			http.MethodPost, "/v2/sync/rebaseline/start",
			map[string]any{"expected_generation": 1, "expected_head": 0},
			http.StatusInternalServerError, httpx.CodeInternal, "", nil,
		},
		{
			"分块会话不存在", &stubStore{chunkErr: ErrRebaselineSessionNotFound},
			http.MethodPost, "/v2/sync/rebaseline/" + sessionID + "/chunk",
			map[string]any{"rows": []any{row}},
			http.StatusNotFound, httpx.CodeNotFound, "", nil,
		},
		{
			"分块会话已过期", &stubStore{chunkErr: ErrRebaselineSessionExpired},
			http.MethodPost, "/v2/sync/rebaseline/" + sessionID + "/chunk",
			map[string]any{"rows": []any{row}},
			http.StatusNotFound, httpx.CodeNotFound, "", nil,
		},
		{
			"分块超限", &stubStore{chunkErr: ErrRebaselineChunkTooLarge},
			http.MethodPost, "/v2/sync/rebaseline/" + sessionID + "/chunk",
			map[string]any{"rows": []any{row}},
			http.StatusRequestEntityTooLarge, httpx.CodePayloadTooLarge, "", nil,
		},
		{
			"分块累计超限", &stubStore{chunkErr: ErrRebaselineTooLarge},
			http.MethodPost, "/v2/sync/rebaseline/" + sessionID + "/chunk",
			map[string]any{"rows": []any{row}},
			http.StatusRequestEntityTooLarge, httpx.CodePayloadTooLarge, "", nil,
		},
		{
			"分块存储故障", &stubStore{chunkErr: boom},
			http.MethodPost, "/v2/sync/rebaseline/" + sessionID + "/chunk",
			map[string]any{"rows": []any{row}},
			http.StatusInternalServerError, httpx.CodeInternal, "", nil,
		},
		{
			"提交会话不存在", &stubStore{commitErr: ErrRebaselineSessionNotFound},
			http.MethodPost, "/v2/sync/rebaseline/" + sessionID + "/commit", nil,
			http.StatusNotFound, httpx.CodeNotFound, "", nil,
		},
		{
			"提交存储故障", &stubStore{commitErr: boom},
			http.MethodPost, "/v2/sync/rebaseline/" + sessionID + "/commit", nil,
			http.StatusInternalServerError, httpx.CodeInternal, "", nil,
		},
		{
			"设备列表存储故障", &stubStore{devicesErr: boom},
			http.MethodGet, "/v1/sync/devices", nil,
			http.StatusInternalServerError, httpx.CodeInternal, "", nil,
		},
		{
			"重命名未知设备", &stubStore{renameErr: ErrDeviceNotFound},
			http.MethodPut, "/v1/sync/devices", map[string]any{"device_id": "phone-1", "alias": "手机"},
			http.StatusNotFound, httpx.CodeNotFound, "", nil,
		},
		{
			"重命名存储故障", &stubStore{renameErr: boom},
			http.MethodPut, "/v1/sync/devices", map[string]any{"device_id": "phone-1", "alias": "手机"},
			http.StatusInternalServerError, httpx.CodeInternal, "", nil,
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			c, _, _ := newStubSyncClient(t, tc.st)
			resp := doJSON(t, c, tc.method, tc.path, "token", tc.body, nil)
			problem := testutil.ReadProblem(t, resp)
			if resp.StatusCode != tc.status || problem.Code != string(tc.code) {
				t.Fatalf("应回 %d %s：%d %+v", tc.status, tc.code, resp.StatusCode, problem)
			}
			if tc.reason != "" {
				if problem.Extra["reason"] != tc.reason || problem.Extra["resource"] != "sync" {
					t.Fatalf("冲突响应应带 reason=%s 与 resource=sync：%+v", tc.reason, problem.Extra)
				}
			}
			for key, want := range tc.extra {
				if problem.Extra[key] != want {
					t.Fatalf("extra[%s] 应为 %v，得到 %+v", key, want, problem.Extra)
				}
			}
			if (tc.status == http.StatusConflict || tc.status == http.StatusNotFound ||
				tc.status == http.StatusRequestEntityTooLarge) && tc.reason == "" && tc.code != httpx.CodeInternal {
				if problem.Extra["resource"] != "sync" {
					t.Fatalf("已识别的同步错误应带 resource=sync：%+v", problem.Extra)
				}
			}
		})
	}
}

// TestHandlerSyncProblemLeavesUnknownErrorAlone 核对 writeSyncProblem 对没有映射的
// 错误返回 false 且不写响应，由调用方回统一的 500。
func TestHandlerSyncProblemLeavesUnknownErrorAlone(t *testing.T) {
	h := &Handler{}
	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodPost, "/v2/sync/push", nil)
	if h.writeSyncProblem(rec, req, errors.New("unexpected"), "", nil) {
		t.Fatal("未识别的错误应返回 false")
	}
	if rec.Code != http.StatusOK || rec.Body.Len() != 0 {
		t.Fatalf("未识别的错误不应写响应：%d %q", rec.Code, rec.Body.String())
	}
}

// TestHandlerSetMetricsRecordsSyncCounters 核对装上指标注册表之后，推送与拉取
// 各记一次操作结果与处理行数，指标名与标签与运维手册一致。
func TestHandlerSetMetricsRecordsSyncCounters(t *testing.T) {
	now := time.Now().UTC().Truncate(time.Second)
	st := &stubStore{
		pushResult: PushResult{Head: 1, Generation: 1, Results: []PushRowResult{
			{TableName: "tag", RowID: "g1", Applied: true, ServerSeq: 1},
		}},
		pullPage: PullPage{Head: 1, Generation: 1, Rows: []Row{{TableName: "tag", RowID: "g1", ServerSeq: 1, UpdatedAt: now}}},
	}
	c, h, _ := newStubSyncClient(t, st)
	reg := metrics.New(metrics.BuildInfo{
		GoVersion: "go1.27.5", SchemaVersion: 43, MinClientSchemaVersion: 42, SyncProtocolVersion: 2,
	})
	if got := h.SetMetrics(reg); got != h {
		t.Fatal("SetMetrics 应返回同一个处理器便于链式装配")
	}

	row := map[string]any{"table_name": "tag", "row_id": "g1", "updated_at": now, "payload": map[string]any{"id": "g1"}}
	if code := c.JSON(http.MethodPost, "/v2/sync/push", "token", map[string]any{
		"generation": 1, "rows": []any{row},
	}, nil); code != http.StatusOK {
		t.Fatalf("推送：%d", code)
	}
	if code := c.JSON(http.MethodGet, "/v2/sync/pull?after_seq=0&generation=1", "token", nil, nil); code != http.StatusOK {
		t.Fatalf("拉取：%d", code)
	}

	var buf bytes.Buffer
	if err := reg.WritePrometheus(&buf); err != nil {
		t.Fatalf("导出指标：%v", err)
	}
	out := buf.String()
	for _, want := range []string{
		`zhixin_sync_operations_total{op="push",outcome="ok"} 1`,
		`zhixin_sync_operations_total{op="pull",outcome="ok"} 1`,
		`zhixin_sync_rows_total{op="pull"} 1`,
		`zhixin_sync_rows_total{op="push_applied"} 1`,
	} {
		if !bytes.Contains([]byte(out), []byte(want)) {
			t.Fatalf("指标里缺少 %q：\n%s", want, out)
		}
	}
}
