package server

import (
	"net/http"
	"strconv"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
)

// TestTwoPhaseRebaselineWritesChunks 核对两阶段重建云端的第二段路由：先开暂存
// 会话，再分块追加业务行，最后原子提交成新基线并递增世代。分块累计按会话统计，
// 不属于这个账号的会话编号按 404 处理，空块在 400 停下（ADR-0125、迁移 0022）。
func TestTwoPhaseRebaselineWritesChunks(t *testing.T) {
	h := newHarness(t, nil)
	token := h.signUp("two-phase@b.cn")
	now := time.Now().UTC()

	var push api.SyncPushResult
	if code := h.json("POST", "/v2/sync/push", token, map[string]any{
		"generation": 1,
		"rows":       []map[string]any{syncRowInput("old-1", "升级前的行", now)},
	}, &push); code != http.StatusOK || push.Head != 1 || push.Generation != 1 {
		t.Fatalf("initial push: %d %+v", code, push)
	}

	var start api.SyncRebaselineStartResult
	if code := h.json("POST", "/v2/sync/rebaseline/start", token, map[string]any{
		"expected_generation": push.Generation,
		"expected_head":       push.Head,
	}, &start); code != http.StatusOK {
		t.Fatalf("start rebaseline session: %d", code)
	}
	if start.SessionId.String() == "" || start.MaxRows <= 0 || start.MaxBytes <= 0 {
		t.Fatalf("暂存会话字段不完整：%+v", start)
	}
	base := "/v2/sync/rebaseline/" + start.SessionId.String()

	var chunk api.SyncRebaselineChunkResult
	if code := h.json("POST", base+"/chunk", token, map[string]any{
		"rows": []map[string]any{
			syncRowInput("new-1", "恢复的第一行", now),
			syncRowInput("new-2", "恢复的第二行", now),
		},
	}, &chunk); code != http.StatusOK || chunk.ReceivedRows != 2 || chunk.ReceivedBytes <= 0 {
		t.Fatalf("first chunk: %d %+v", code, chunk)
	}
	// 第二块的累计数接着上一块算。
	if code := h.json("POST", base+"/chunk", token, map[string]any{
		"rows": []map[string]any{syncRowInput("new-3", "恢复的第三行", now.Add(time.Second))},
	}, &chunk); code != http.StatusOK || chunk.ReceivedRows != 3 {
		t.Fatalf("second chunk: %d %+v", code, chunk)
	}

	// 别人的会话编号不可用；空块在进入存储之前就被拒绝。
	var p problem
	if code := h.json("POST", "/v2/sync/rebaseline/11111111-1111-4111-8111-111111111111/chunk", token,
		map[string]any{"rows": []map[string]any{syncRowInput("x", "x", now)}}, &p); code != http.StatusNotFound || p.Code != "not_found" {
		t.Fatalf("未知会话应回 404 not_found，得到 %d %+v", code, p)
	}
	p = problem{}
	if code := h.json("POST", base+"/chunk", token, map[string]any{"rows": []map[string]any{}}, &p); code != http.StatusBadRequest {
		t.Fatalf("空块应回 400，得到 %d %+v", code, p)
	}

	var commit api.SyncRebaselineResult
	if code := h.json("POST", base+"/commit", token, nil, &commit); code != http.StatusOK {
		t.Fatalf("commit: %d", code)
	}
	if commit.Generation != push.Generation+1 || commit.Head != 3 {
		t.Fatalf("提交之后应是新世代的三行基线：%+v", commit)
	}
	// 提交之后按新世代拉取，拿到的是重建后的三行，而不是升级前的那一行。
	var pull api.SyncPullPage
	if code := h.json("GET", "/v2/sync/pull?after_seq=0&generation="+strconv.FormatInt(commit.Generation, 10),
		token, nil, &pull); code != http.StatusOK || pull.ResetRequired || len(pull.Rows) != 3 {
		t.Fatalf("提交之后拉取基线：%d %+v", code, pull)
	}
	rows := map[string]bool{}
	for _, row := range pull.Rows {
		rows[row.RowId] = true
	}
	for _, want := range []string{"new-1", "new-2", "new-3"} {
		if !rows[want] {
			t.Fatalf("拉取结果缺少 %q：%+v", want, pull.Rows)
		}
	}
	if rows["old-1"] {
		t.Fatal("提交之后不应再有升级前的行")
	}
	// 会话提交之后不能再用。
	if code := h.json("POST", base+"/commit", token, nil, &p); code != http.StatusNotFound {
		t.Fatalf("重复提交应回 404，得到 %d", code)
	}
}
