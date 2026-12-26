package syncsvc

import (
	"bytes"
	"compress/gzip"
	"encoding/json"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/testutil"
	"github.com/BUPT521/zhixin/server/internal/testutil/authtest"
)

func rebaselineChunkPath(sessionID string) string {
	return "/v2/sync/rebaseline/" + sessionID + "/chunk"
}

func rebaselineCommitPath(sessionID string) string {
	return "/v2/sync/rebaseline/" + sessionID + "/commit"
}

func TestHandlerRebaselineChunkedFlow(t *testing.T) {
	c, authSvc, _, svc := newTestSyncServerWithService(t, 43, true)
	tok := authtest.SignUp(t, authSvc, "chunked@b.cn").AccessToken
	now := time.Now().UTC().Truncate(time.Second)
	svc.SetClock(func() time.Time { return now })
	updated := now.Add(-time.Minute)

	var push api.SyncPushResult
	if code := jsonWithHeaders(t, c, http.MethodPost, "/v2/sync/push", tok, map[string]any{
		"generation": 1,
		"rows": []map[string]any{{
			"table_name": "memory", "row_id": "old", "updated_at": updated,
			"payload": map[string]any{"id": "old"},
		}},
	}, &push, map[string]string{"X-Device-Id": "dev-old"}); code != http.StatusOK || push.Head != 1 {
		t.Fatalf("初始推送：%d %+v", code, push)
	}

	var started api.SyncRebaselineStartResult
	if code := c.JSON(http.MethodPost, "/v2/sync/rebaseline/start", tok, map[string]any{
		"expected_generation": 1, "expected_head": 1,
	}, &started); code != http.StatusOK {
		t.Fatalf("start：%d", code)
	}
	if started.SessionId.String() == "" || started.MaxRows != 50000 || started.MaxBytes != 32<<20 {
		t.Fatalf("start 响应：%+v", started)
	}
	if d := started.ExpiresAt.Sub(now); d < 59*time.Minute || d > 61*time.Minute {
		t.Fatalf("会话应一小时过期，得到 %v", d)
	}
	sessionID := started.SessionId.String()

	// 首个分块尚未到达时不能清空原基线，同一会话随后仍可继续上传。
	if code := c.JSON(http.MethodPost, rebaselineCommitPath(sessionID), tok, nil, nil); code != http.StatusBadRequest {
		t.Fatalf("空会话提交应返回 400，得到 %d", code)
	}
	var page api.SyncPullPage
	if code := c.JSON(http.MethodGet, "/v2/sync/pull", tok, nil, &page); code != http.StatusOK ||
		page.Generation != 1 || page.Head != 1 || len(page.Rows) != 1 || page.Rows[0].RowId != "old" {
		t.Fatalf("空会话提交后应保留原基线：%d %+v", code, page)
	}

	var chunk1 api.SyncRebaselineChunkResult
	if code := c.JSON(http.MethodPost, rebaselineChunkPath(sessionID), tok, map[string]any{
		"rows": []map[string]any{
			{"table_name": "memory", "row_id": "m1", "updated_at": updated, "payload": map[string]any{"id": "m1"}},
			{"table_name": "memory", "row_id": "m2", "updated_at": updated, "deleted_at": updated},
		},
	}, &chunk1); code != http.StatusOK || chunk1.ReceivedRows != 2 || chunk1.ReceivedBytes <= 0 {
		t.Fatalf("chunk 1：%d %+v", code, chunk1)
	}
	var chunk2 api.SyncRebaselineChunkResult
	if code := c.JSON(http.MethodPost, rebaselineChunkPath(sessionID), tok, map[string]any{
		"rows": []map[string]any{
			{"table_name": "plan_item", "row_id": "p1", "updated_at": updated, "payload": map[string]any{"id": "p1"}},
		},
	}, &chunk2); code != http.StatusOK || chunk2.ReceivedRows != 3 || chunk2.ReceivedBytes <= chunk1.ReceivedBytes {
		t.Fatalf("chunk 2：%d %+v", code, chunk2)
	}

	var committed api.SyncRebaselineResult
	if code := jsonWithHeaders(t, c, http.MethodPost, rebaselineCommitPath(sessionID), tok, nil, &committed,
		map[string]string{"X-Device-Id": "dev-new"}); code != http.StatusOK || committed.Head != 3 || committed.Generation != 2 {
		t.Fatalf("commit：%d %+v", code, committed)
	}

	if code := jsonWithHeaders(t, c, http.MethodPost, rebaselineCommitPath(sessionID), tok, nil, nil, nil); code != http.StatusNotFound {
		t.Fatalf("重复提交应 404，得到 %d", code)
	}
	if code := jsonWithHeaders(t, c, http.MethodPost, rebaselineChunkPath(sessionID), tok, map[string]any{"rows": []map[string]any{{
		"table_name": "memory", "row_id": "late", "updated_at": updated, "payload": map[string]any{"id": "late"},
	}}}, nil, nil); code != http.StatusNotFound {
		t.Fatalf("提交后的分块应 404，得到 %d", code)
	}

	resp := c.Do(http.MethodPost, "/v2/sync/push", tok, strings.NewReader(`{"generation":1,"rows":[{"table_name":"memory","row_id":"stale","updated_at":"`+
		updated.Format(time.RFC3339Nano)+`","payload":{}}]}`), map[string]string{"Content-Type": "application/json"})
	if problem := testutil.ReadProblem(t, resp); problem.Status != http.StatusConflict ||
		problem.Code != string(httpx.CodeConflict) || problem.Extra["reason"] != "generation_mismatch" {
		t.Fatalf("提交后旧世代推送应 409 generation_mismatch：%+v", problem)
	}
}

func TestHandlerRebaselineStartMismatchAndChunkLimits(t *testing.T) {
	c, authSvc, _, svc := newTestSyncServerWithService(t, 43, true)
	tok := authtest.SignUp(t, authSvc, "chunk-limits@b.cn").AccessToken
	now := time.Now().UTC().Truncate(time.Second)
	svc.SetClock(func() time.Time { return now })
	updated := now.Add(-time.Minute)

	resp := c.Do(http.MethodPost, "/v2/sync/rebaseline/start", tok, strings.NewReader(`{"expected_generation":9,"expected_head":0}`),
		map[string]string{"Content-Type": "application/json"})
	problem := testutil.ReadProblem(t, resp)
	if problem.Status != http.StatusConflict || problem.Code != string(httpx.CodeConflict) ||
		problem.Extra["reason"] != "generation_mismatch" ||
		problem.Extra["generation"] != float64(1) || problem.Extra["head"] != float64(0) {
		t.Fatalf("start 世代不符：%+v", problem)
	}

	var started api.SyncRebaselineStartResult
	if code := c.JSON(http.MethodPost, "/v2/sync/rebaseline/start", tok, map[string]any{
		"expected_generation": 1, "expected_head": 0,
	}, &started); code != http.StatusOK {
		t.Fatalf("start：%d", code)
	}
	rows := make([]map[string]any, 2001)
	for i := range rows {
		rows[i] = map[string]any{
			"table_name": "memory", "row_id": "r" + string(rune('a'+i%26)) + string(rune('0'+i/26)),
			"updated_at": updated, "payload": map[string]any{},
		}
	}
	if code := c.JSON(http.MethodPost, rebaselineChunkPath(started.SessionId.String()), tok, map[string]any{"rows": rows}, nil); code != http.StatusRequestEntityTooLarge {
		t.Fatalf("单块超过 2000 行应 413，得到 %d", code)
	}

	big := strings.Repeat("x", MaxRowBytes-64)
	bigRows := make([]map[string]any, 9)
	for i := range bigRows {
		bigRows[i] = map[string]any{
			"table_name": "memory", "row_id": "big" + string(rune('a'+i)), "updated_at": updated,
			"payload": map[string]any{"content": big},
		}
	}
	bigBody, err := json.Marshal(map[string]any{"rows": bigRows})
	if err != nil {
		t.Fatalf("marshal big chunk: %v", err)
	}
	resp = c.Do(http.MethodPost, rebaselineChunkPath(started.SessionId.String()), tok, strings.NewReader(string(bigBody)),
		map[string]string{"Content-Type": "application/json"})
	problem = testutil.ReadProblem(t, resp)
	if problem.Status != http.StatusRequestEntityTooLarge || problem.Code != string(httpx.CodePayloadTooLarge) {
		t.Fatalf("单块超过 16 MiB 应 413：%+v", problem)
	}

	// 原文正好 2 MiB，转成 JSONB 文本后冒号后多一个空格，整个分块都应回滚。
	expanded := strings.Repeat("x", MaxRowBytes-len(`{"content":""}`))
	if code := c.JSON(http.MethodPost, rebaselineChunkPath(started.SessionId.String()), tok, map[string]any{
		"rows": []map[string]any{
			{"table_name": "memory", "row_id": "first", "updated_at": updated, "payload": map[string]any{}},
			{"table_name": "memory", "row_id": "large", "updated_at": updated, "payload": map[string]any{"content": expanded}},
		},
	}, nil); code != http.StatusRequestEntityTooLarge {
		t.Fatalf("JSONB 单行超过 2 MiB 应返回 413，得到 %d", code)
	}

	var chunk api.SyncRebaselineChunkResult
	if code := c.JSON(http.MethodPost, rebaselineChunkPath(started.SessionId.String()), tok, map[string]any{
		"rows": []map[string]any{{"table_name": "memory", "row_id": "m1", "updated_at": updated, "payload": map[string]any{}}},
	}, &chunk); code != http.StatusOK || chunk.ReceivedRows != 1 {
		t.Fatalf("被拒绝的块不应写入，随后合法块应只累计 1 行：%d %+v", code, chunk)
	}

	// 会话过期后分块与提交都返回 404 not_found。
	now = now.Add(2 * time.Hour)
	resp = c.Do(http.MethodPost, rebaselineChunkPath(started.SessionId.String()), tok, strings.NewReader(
		`{"rows":[{"table_name":"memory","row_id":"late","updated_at":"`+updated.Format(time.RFC3339Nano)+`","payload":{}}]}`),
		map[string]string{"Content-Type": "application/json"})
	problem = testutil.ReadProblem(t, resp)
	if problem.Status != http.StatusNotFound || problem.Code != string(httpx.CodeNotFound) {
		t.Fatalf("过期分块应 404 not_found：%+v", problem)
	}
	resp = c.Do(http.MethodPost, rebaselineCommitPath(started.SessionId.String()), tok, nil, nil)
	problem = testutil.ReadProblem(t, resp)
	if problem.Status != http.StatusNotFound || problem.Code != string(httpx.CodeNotFound) {
		t.Fatalf("过期提交应 404 not_found：%+v", problem)
	}
}

func TestPushBodyLimitAndRetry(t *testing.T) {
	c, h, _ := newStubSyncClient(t, OpenTestStore(t, "user-1"))
	h.maxBytes = 256
	const path = "/v2/sync/push"
	const prefix = `{"generation":1,"rows":[{"table_name":"tag","row_id":"t","updated_at":"2026-12-20T00:00:00.000Z","payload":{"id":"t","name":"`
	const suffix = `"}}]}`
	large := prefix + strings.Repeat("a", 256) + suffix
	var zipped bytes.Buffer
	z := gzip.NewWriter(&zipped)
	if _, err := z.Write([]byte(large)); err != nil {
		t.Fatal(err)
	}
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	for encoding, body := range map[string]string{"identity": large, "gzip": zipped.String()} {
		resp := c.Do(http.MethodPost, path, "token", strings.NewReader(body), map[string]string{
			"Content-Type": "application/json", "Content-Encoding": encoding,
		})
		p := testutil.ReadProblem(t, resp)
		if p.Status != http.StatusRequestEntityTooLarge || p.Code != string(httpx.CodePayloadTooLarge) || p.Extra["resource"] != "sync" {
			t.Errorf("%s: %+v", encoding, p)
		}
	}
	// 用同一行和时间重新提交较小的正文，首次分配游标说明此前没有部分写入。
	resp := c.Do(http.MethodPost, path, "token", strings.NewReader(prefix+"ok"+suffix), map[string]string{"Content-Type": "application/json"})
	var ack api.SyncPushResult
	if err := json.Unmarshal(testutil.ReadBody(t, resp), &ack); err != nil || resp.StatusCode != http.StatusOK ||
		ack.Head != 1 || len(ack.Results) != 1 || !ack.Results[0].Applied {
		t.Fatalf("缩小请求后重试：%d %+v %v", resp.StatusCode, ack, err)
	}
}

func TestGzipSyncWrites(t *testing.T) {
	c, svc, _ := newTestSyncServer(t)
	tok := authtest.SignUp(t, svc, "sync-gzip@b.cn").AccessToken
	post := func(path, body string) {
		t.Helper()
		var b bytes.Buffer
		z := gzip.NewWriter(&b)
		if _, err := z.Write([]byte(body)); err != nil {
			t.Fatal(err)
		}
		if err := z.Close(); err != nil {
			t.Fatal(err)
		}
		res := c.Do(http.MethodPost, path, tok, &b, map[string]string{"Content-Type": "application/json", "Content-Encoding": "gzip"})
		defer res.Body.Close()
		if res.StatusCode != 200 {
			t.Fatalf("%s: %d", path, res.StatusCode)
		}
	}
	rows := `"rows":[{"table_name":"tag","row_id":"t","updated_at":"2026-12-20T00:00:00Z","payload":{"id":"t"}}]}`
	post("/v2/sync/push", `{"generation":1,`+rows)
	post("/v2/sync/rebaseline", `{"expected_head":1,"expected_generation":1,`+rows)
	var start api.SyncRebaselineStartResult
	if code := c.JSON(http.MethodPost, "/v2/sync/rebaseline/start", tok, map[string]any{"expected_generation": 2, "expected_head": 1}, &start); code != 200 {
		t.Fatal(code)
	}
	post(rebaselineChunkPath(start.SessionId.String()), "{"+rows)
}
