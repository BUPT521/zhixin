package pg

import (
	"context"
	"encoding/json"
	"reflect"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

// pullSyncRow 从游标 0 拉全量行，按 (table_name, row_id) 取当前版本。
func pullSyncRow(t *testing.T, st *Store, user string, table api.SyncTable, rowID string) syncsvc.Row {
	t.Helper()
	page, err := st.PullPage(context.Background(), user, 0, 0, 200, 4<<20)
	if err != nil {
		t.Fatalf("拉取 %s/%s：%v", table, rowID, err)
	}
	for _, row := range page.Rows {
		if row.TableName == table && row.RowID == rowID {
			return row
		}
	}
	t.Fatalf("拉取结果里没有 %s/%s：%+v", table, rowID, page.Rows)
	return syncsvc.Row{}
}

// payloadObject 把下发的 JSONB 解码成对象，便于按键断言写入结果；墓碑返回 nil。
func payloadObject(t *testing.T, row syncsvc.Row) map[string]any {
	t.Helper()
	if row.DeletedAt != nil {
		if len(row.Payload) != 0 {
			t.Fatalf("墓碑行的载荷应为空，得到 %s", row.Payload)
		}
		return nil
	}
	var obj map[string]any
	if err := json.Unmarshal(row.Payload, &obj); err != nil {
		t.Fatalf("载荷不是 JSON 对象：%s（%v）", row.Payload, err)
	}
	return obj
}

func mustPushRows(t *testing.T, st *Store, user string, rows ...syncsvc.RowInput) syncsvc.PushResult {
	t.Helper()
	res, err := st.Push(context.Background(), user, 1, rows, "test-device")
	if err != nil {
		t.Fatalf("推送失败：%v", err)
	}
	return res
}

func liveRow(table api.SyncTable, rowID string, at time.Time, payload string) syncsvc.RowInput {
	return syncsvc.RowInput{TableName: table, RowID: rowID, UpdatedAt: at, Payload: json.RawMessage(payload)}
}

func tombstoneRow(table api.SyncTable, rowID string, at time.Time) syncsvc.RowInput {
	deleted := at
	return syncsvc.RowInput{TableName: table, RowID: rowID, UpdatedAt: at, DeletedAt: &deleted}
}

func TestSyncReplacementAndTombstone(t *testing.T) {
	st := securityStore(t)
	now := time.Now().UTC()
	const table, id = api.Tag, "g1"
	mustPushRows(t, st, "u", liveRow(table, id, now, `{"id":"g1","name":"线代","description":"教材"}`))
	mustPushRows(t, st, "u", liveRow(table, id, now.Add(time.Second), `{"id":"g1","name":"代数"}`))
	stale := mustPushRows(t, st, "u", liveRow(table, id, now, `{"id":"g1","name":"过期"}`))
	if stale.Results[0].Applied || stale.Head != 2 || stale.Results[0].ServerSeq != 2 {
		t.Fatalf("旧时间戳不应胜出：%+v", stale)
	}
	got := payloadObject(t, pullSyncRow(t, st, "u", table, id))
	if !reflect.DeepEqual(got, map[string]any{"id": "g1", "name": "代数"}) {
		t.Fatalf("应只保留胜出行的字段：%+v", got)
	}
	mustPushRows(t, st, "u", tombstoneRow(table, id, now.Add(2*time.Second)))
	if obj := payloadObject(t, pullSyncRow(t, st, "u", table, id)); obj != nil {
		t.Fatalf("墓碑载荷应为空：%+v", obj)
	}
	restored := mustPushRows(t, st, "u", liveRow(table, id, now.Add(3*time.Second), `{"id":"g1","name":"恢复"}`))
	got = payloadObject(t, pullSyncRow(t, st, "u", table, id))
	if restored.Head != 4 || !reflect.DeepEqual(got, map[string]any{"id": "g1", "name": "恢复"}) {
		t.Fatalf("恢复行只应保留本次载荷：%+v", got)
	}
}

func TestSyncReplacementWithinBatch(t *testing.T) {
	ctx := context.Background()
	st := newTestStore(t)
	const user = "sync-replace-batch"
	if err := createAccount(ctx, st, auth.User{ID: user, PasswordHash: "h"}, "replace-batch@b.cn"); err != nil {
		t.Fatalf("建账号：%v", err)
	}
	base := time.Date(2026, 12, 20, 9, 0, 0, 0, time.UTC)

	res := mustPushRows(t, st, user,
		liveRow(api.Tag, "g2", base, `{"id":"g2","title":"第一版","a_only":1}`),
		liveRow(api.Tag, "g2", base.Add(time.Second), `{"id":"g2","title":"第二版","b_only":2}`),
	)
	if len(res.Results) != 2 || !res.Results[0].Applied || !res.Results[1].Applied || res.Head != 2 ||
		res.Results[0].ServerSeq != 1 || res.Results[1].ServerSeq != 2 {
		t.Fatalf("同批两次写入：%+v", res)
	}
	got := payloadObject(t, pullSyncRow(t, st, user, api.Tag, "g2"))
	want := map[string]any{
		"id":     "g2",
		"title":  "第二版",
		"b_only": float64(2),
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("同批写入应只保留最终载荷：\n得到 %+v\n期望 %+v", got, want)
	}
}

func TestSyncReplacementIsolatesAccounts(t *testing.T) {
	ctx := context.Background()
	st := newTestStore(t)
	for _, user := range []string{"sync-replace-a", "sync-replace-b"} {
		if err := createAccount(ctx, st, auth.User{ID: user, PasswordHash: "h"}, user+"@b.cn"); err != nil {
			t.Fatalf("建账号 %s：%v", user, err)
		}
	}
	base := time.Date(2026, 12, 20, 10, 0, 0, 0, time.UTC)
	const table = api.Memory
	const rowID = "shared-row"

	mustPushRows(t, st, "sync-replace-a", liveRow(table, rowID, base, `{"id":"shared-row","content":"账号 A","a_only":true}`))
	mustPushRows(t, st, "sync-replace-b", liveRow(table, rowID, base, `{"id":"shared-row","content":"账号 B","b_only":true}`))
	mustPushRows(t, st, "sync-replace-a", liveRow(table, rowID, base.Add(time.Minute), `{"id":"shared-row","a_extra":1}`))

	gotA := payloadObject(t, pullSyncRow(t, st, "sync-replace-a", table, rowID))
	wantA := map[string]any{"id": "shared-row", "a_extra": float64(1)}
	if !reflect.DeepEqual(gotA, wantA) {
		t.Fatalf("账号 A 的写入结果：\n得到 %+v\n期望 %+v", gotA, wantA)
	}
	gotB := payloadObject(t, pullSyncRow(t, st, "sync-replace-b", table, rowID))
	wantB := map[string]any{"id": "shared-row", "content": "账号 B", "b_only": true}
	if !reflect.DeepEqual(gotB, wantB) {
		t.Fatalf("账号 B 不应受账号 A 写入影响：\n得到 %+v\n期望 %+v", gotB, wantB)
	}

	// 一端的墓碑不改变另一端，也不把对方的键带进来。
	mustPushRows(t, st, "sync-replace-a", tombstoneRow(table, rowID, base.Add(2*time.Minute)))
	if tomb := pullSyncRow(t, st, "sync-replace-a", table, rowID); tomb.DeletedAt == nil || len(tomb.Payload) != 0 {
		t.Fatalf("账号 A 应为墓碑：%+v", tomb)
	}
	gotB = payloadObject(t, pullSyncRow(t, st, "sync-replace-b", table, rowID))
	if !reflect.DeepEqual(gotB, wantB) {
		t.Fatalf("账号 B 不应受账号 A 墓碑影响：%+v", gotB)
	}
}
