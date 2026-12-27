package server

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

func TestSyncRechecksAttachmentsAfterReclaim(t *testing.T) {
	h := newHarness(t, nil)
	token := h.signUp("sync-reclaim@example.test")
	now := time.Now().UTC()
	const push = "/v2/sync/push"
	const rebuild = "/v2/sync/rebaseline"
	old := syncRowInput("old", "保留原记录", now)
	if code := h.json("POST", push, token, map[string]any{"generation": 1, "rows": []any{old}}, nil); code != http.StatusOK {
		t.Fatalf("首次推送：%d", code)
	}

	data := []byte("sample document")
	sha := blobSHA(data)
	upload := func() {
		t.Helper()
		if resp := h.do("PUT", "/v1/blobs/"+sha, token, bytes.NewReader(data), nil); resp.StatusCode != http.StatusCreated {
			t.Fatalf("上传原件：%d", resp.StatusCode)
		}
	}
	upload()
	var found api.BlobExistsResult
	if code := h.json("POST", "/v1/blobs/exists", token, map[string]any{"hashes": []string{sha}}, &found); code != http.StatusOK ||
		len(found.Existing) != 1 || found.Existing[0] != sha {
		t.Fatalf("查重未命中：%d %+v", code, found)
	}

	rows := []any{
		syncRowInput("new", "同批待办", now),
		map[string]any{"table_name": "material", "row_id": "m", "updated_at": now,
			"payload": map[string]any{"id": "m", "source_file_hash": sha}},
	}
	expected := map[string]any{"expected_generation": 1, "expected_head": 1}
	var start api.SyncRebaselineStartResult
	if code := h.json("POST", rebuild+"/start", token, expected, &start); code != http.StatusOK {
		t.Fatalf("开始重建：%d", code)
	}
	base := rebuild + "/" + start.SessionId.String()
	if code := h.json("POST", base+"/chunk", token, map[string]any{"rows": rows}, nil); code != http.StatusOK {
		t.Fatalf("分块暂存：%d", code)
	}

	// 先前上传的原件尚未被活跃记录引用，在查重和提交之间超过宽限期。
	svc := syncsvc.NewService(h.stores.Sync, SyncProtocolVersion, ClientSchemaVersion).
		SetAttachmentGrace(h.cfg.AttachmentOrphanGrace).
		SetClock(func() time.Time { return now.Add(h.cfg.AttachmentOrphanGrace + time.Hour) })
	if n, err := svc.ReclaimExpiredOrphans(context.Background()); err != nil || n != 1 {
		t.Fatalf("回收原件：%d %v", n, err)
	}
	for _, tc := range []struct {
		path string
		body any
	}{
		{push, map[string]any{"generation": 1, "rows": rows}},
		{rebuild, map[string]any{"expected_generation": 1, "expected_head": 1, "rows": rows}},
		{base + "/commit", nil},
	} {
		var p problem
		if code := h.json("POST", tc.path, token, tc.body, &p); code != http.StatusConflict || p.Code != "conflict" ||
			p.Extra["resource"] != "sync" || p.Extra["reason"] != "attachment_not_ready" {
			t.Fatalf("%s 应拒绝缺件提交：%d %+v", tc.path, code, p)
		}
		var page api.SyncPullPage
		if code := h.json("GET", "/v2/sync/pull?generation=1", token, nil, &page); code != http.StatusOK ||
			page.Generation != 1 || page.Head != 1 || len(page.Rows) != 1 || page.Rows[0].RowId != "old" {
			t.Fatalf("%s 未完整保留原基线：%d %+v", tc.path, code, page)
		}
	}
	upload()
	var result api.SyncRebaselineResult
	if code := h.json("POST", base+"/commit", token, nil, &result); code != http.StatusOK || result.Head != 2 || result.Generation != 2 {
		t.Fatalf("补传后应能继续提交原会话：%d %+v", code, result)
	}
}

// 客户端对本轮写入按序号查找回执，再逐字匹配表名、主键及两个时间字符串。
// 解析成 time.Time 后再比较会掩盖时区、整秒和毫秒末尾零的差异。
func TestSyncPullMatchesAcknowledgedTimes(t *testing.T) {
	h := newHarness(t, nil)
	token := h.signUp("sync-times@example.test")
	const whole = "2026-12-15T09:00:00.000Z"
	const fraction = "2026-12-15T09:00:00.120Z"
	rows := []map[string]any{
		{"table_name": "plan_item", "row_id": "live", "updated_at": whole, "payload": map[string]any{
			"id": "live", "title": "待办", "status": "todo", "start_at": nil, "created_at": whole, "updated_at": whole, "deleted_at": nil,
		}},
		{"table_name": "plan_item", "row_id": "removed", "updated_at": fraction, "deleted_at": fraction},
		{"table_name": "plan_item", "row_id": "precise", "updated_at": "2026-12-15T17:00:00.123456+08:00", "deleted_at": "2026-12-15T17:00:00.123457+08:00"},
	}
	var ack api.SyncPushResult
	if code := h.json("POST", "/v2/sync/push", token, map[string]any{"generation": 1, "rows": rows}, &ack); code != http.StatusOK || len(ack.Results) != len(rows) {
		t.Fatalf("push: %d %+v", code, ack)
	}
	var page struct {
		Rows []map[string]any `json:"rows"`
	}
	if code := h.json("GET", "/v2/sync/pull?generation=1", token, nil, &page); code != http.StatusOK || len(page.Rows) != len(rows) {
		t.Fatalf("pull: %d %+v", code, page)
	}
	for i, row := range page.Rows[:2] {
		a := ack.Results[i]
		if !a.Applied || row["server_seq"] != float64(a.ServerSeq) || row["table_name"] != rows[i]["table_name"] ||
			row["row_id"] != rows[i]["row_id"] || row["updated_at"] != rows[i]["updated_at"] || row["deleted_at"] != rows[i]["deleted_at"] {
			t.Errorf("客户端无法识别第 %d 行回显：%+v", i+1, row)
		}
	}
	if row := page.Rows[2]; row["updated_at"] != "2026-12-15T09:00:00.123456Z" || row["deleted_at"] != "2026-12-15T09:00:00.123457Z" {
		t.Errorf("已有微秒精度的时刻应完整返回：%+v", row)
	}
}

func TestTwoDeviceSyncRetryPaginationAndPurge(t *testing.T) {
	h := newHarness(t, nil)
	const email = "sync-recovery@example.test"
	a := h.signUp(email)
	var login struct {
		Token string `json:"access_token"`
	}
	if code := h.json("POST", "/v1/auth/login", "", map[string]string{
		"identifier": email, "password": "password1", "device_name": "tablet",
	}, &login); code != http.StatusOK || login.Token == "" {
		t.Fatalf("login: %d", code)
	}
	b := login.Token
	const stamp = "2026-12-15T09:00:00.000Z"
	const next = "2026-12-15T09:00:00.001Z"
	plan := func(id, title, at string) map[string]any {
		return map[string]any{"table_name": "plan_item", "row_id": id, "updated_at": at, "payload": map[string]any{
			"id": id, "title": title, "status": "todo", "start_at": nil, "created_at": stamp, "updated_at": at, "deleted_at": nil,
		}}
	}
	const push = "/v2/sync/push"
	batch := map[string]any{"generation": 1, "rows": []any{
		plan("x", "第一版", stamp), plan("y", "待删除", stamp), plan("z", "保留", stamp),
	}}
	// A 首推已提交但回执未被读取，B 同一毫秒的不同内容不能替换它。
	body, err := json.Marshal(batch)
	if err != nil {
		t.Fatal(err)
	}
	resp := h.do("POST", push, a, bytes.NewReader(body), map[string]string{"Content-Type": "application/json"})
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatal(resp.StatusCode)
	}
	var tied api.SyncPushResult
	if code := h.json("POST", push, b, map[string]any{"generation": 1, "rows": []any{plan("x", "同毫秒另一版", stamp)}}, &tied); code != http.StatusOK ||
		tied.Head != 3 || len(tied.Results) != 1 || tied.Results[0].Applied || tied.Results[0].ServerSeq != 1 {
		t.Fatalf("并发同时间写入：%d %+v", code, tied)
	}
	var replay api.SyncPushResult
	if code := h.json("POST", push, a, batch, &replay); code != http.StatusOK || replay.Generation != 1 || replay.Head != 3 || len(replay.Results) != 3 {
		t.Fatalf("同批重发：%d %+v", code, replay)
	}
	for i, id := range []string{"x", "y", "z"} {
		if r := replay.Results[i]; r.Applied || r.RowId != id || r.TableName != api.PlanItem || r.ServerSeq != int64(i+1) {
			t.Fatalf("回执次序或游标错误：%+v", r)
		}
	}
	pull := func(after, generation int64) api.SyncPullPage {
		t.Helper()
		var page api.SyncPullPage
		path := fmt.Sprintf("/v2/sync/pull?generation=%d&after_seq=%d&limit=1", generation, after)
		if code := h.json("GET", path, b, nil, &page); code != http.StatusOK {
			t.Fatalf("pull: %d", code)
		}
		return page
	}
	first := pull(0, 1)
	if first.ResetRequired || !first.HasMore || first.Head != 3 || len(first.Rows) != 1 || first.Rows[0].ServerSeq != 1 ||
		first.Rows[0].Payload == nil || !bytes.Contains(*first.Rows[0].Payload, []byte("第一版")) {
		t.Fatalf("第一页：%+v", first)
	}
	// 翻页期间，已读行被更新，未读行被删除。旧序号 2 留空，新版本应按 3、4、5 拉回。
	change := map[string]any{"generation": 1, "rows": []any{
		plan("x", "第二版", next), map[string]any{"table_name": "plan_item", "row_id": "y", "updated_at": stamp, "deleted_at": next},
	}}
	var changed api.SyncPushResult
	if code := h.json("POST", push, a, change, &changed); code != http.StatusOK || changed.Head != 5 {
		t.Fatalf("页间修改：%d %+v", code, changed)
	}
	after := first.Rows[0].ServerSeq
	for i, id := range []string{"z", "x", "y"} {
		p := pull(after, 1)
		if p.ResetRequired || p.Generation != 1 || p.Head != 5 || p.HasMore != (i < 2) || len(p.Rows) != 1 ||
			p.Rows[0].RowId != id || p.Rows[0].ServerSeq != int64(i+3) {
			t.Fatalf("after=%d: %+v", after, p)
		}
		row := p.Rows[0]
		if id == "x" && (row.Payload == nil || !bytes.Contains(*row.Payload, []byte("第二版"))) || id == "y" && (row.Payload != nil || row.DeletedAt == nil) {
			t.Fatalf("拉取内容不符：%+v", row)
		}
		after = row.ServerSeq
	}
	// 另一轮拉取刚读到第 3 行时发生换代，下一页必须从新基线起点返回。
	partial := pull(0, 1)
	if !partial.HasMore || len(partial.Rows) != 1 || partial.Rows[0].ServerSeq != 3 {
		t.Fatalf("换代前的第一页：%+v", partial)
	}
	var restored api.SyncRebaselineResult
	if code := h.json("POST", "/v2/sync/rebaseline", a, map[string]any{
		"expected_generation": 1, "expected_head": after, "rows": []any{plan("new", "恢复后", stamp)},
	}, &restored); code != http.StatusOK || restored.Generation != 2 || restored.Head != 1 {
		t.Fatalf("换代：%d %+v", code, restored)
	}
	if p := pull(partial.Rows[0].ServerSeq, 1); !p.ResetRequired || p.Generation != 2 || p.Head != 1 || p.HasMore ||
		len(p.Rows) != 1 || p.Rows[0].ServerSeq != 1 || p.Rows[0].RowId != "new" {
		t.Fatalf("换代后下一页：%+v", p)
	}
	// B 离线期间 A 清空云端。旧世代推送不能复活已清除的记录。
	if code := h.json("DELETE", "/v1/cloud", a, map[string]string{"password": "password1"}, nil); code != http.StatusNoContent {
		t.Fatal(code)
	}
	var conflict problem
	if code := h.json("POST", push, b, batch, &conflict); code != http.StatusConflict || conflict.Code != "conflict" ||
		conflict.Extra["reason"] != "generation_mismatch" || conflict.Extra["generation"] != float64(3) || conflict.Extra["head"] != float64(0) {
		t.Fatalf("离线后重试：%d %+v", code, conflict)
	}
	if p := pull(after, 1); !p.ResetRequired || p.Generation != 3 || p.Head != 0 || p.HasMore || p.Rows == nil || len(p.Rows) != 0 {
		t.Fatalf("旧世代拉取：%+v", p)
	}
	if p := pull(0, 3); p.ResetRequired || p.Generation != 3 || p.Head != 0 || p.HasMore || p.Rows == nil || len(p.Rows) != 0 {
		t.Fatalf("新世代核对：%+v", p)
	}
}
