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

// payloadObject 把下发的 JSONB 解码成对象，便于按键断言合并结果；墓碑返回 nil。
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

// TestSyncPayloadKeyMerge 核对写入胜出时载荷按顶层键合并：同键以来行为准，来行
// 没有的旧键与未知键保留；墓碑整行置空且不与历史载荷合并，复活后只保留下发端
// 本次携带的键。它对应 ADR-0154 决定 5 的服务端部分，使 schema 42 之后只加不改，
// 旧客户端少列写入不会抹掉新客户端写入的新列。
func TestSyncPayloadKeyMerge(t *testing.T) {
	ctx := context.Background()
	st := newTestStore(t)
	const user = "sync-merge"
	if err := createAccount(ctx, st, auth.User{ID: user, PasswordHash: "h"}, "merge@b.cn"); err != nil {
		t.Fatalf("建账号：%v", err)
	}

	base := time.Date(2026, 12, 20, 8, 0, 0, 0, time.UTC)
	at := func(minute int) time.Time { return base.Add(time.Duration(minute) * time.Minute) }
	const table = api.LearningGoal
	const rowID = "g1"

	// 1. 旧客户端（schema 41 列集合）首次写入整行。
	res := mustPushRows(t, st, user, liveRow(table, rowID, at(0),
		`{"id":"g1","title":"线代","description":"旧客户端列","created_at":"2026-12-20T08:00:00.000Z","updated_at":"2026-12-20T08:00:00.000Z"}`))
	if !res.Results[0].Applied || res.Head != 1 || res.Results[0].ServerSeq != 1 {
		t.Fatalf("旧客户端首次写入：%+v", res)
	}

	// 2. 新客户端（schema 42 列集合）带新列写入：新增 tags 与 origin_link，且不再
	// 携带 description。按键合并后 description 应保留，新列应出现。
	res = mustPushRows(t, st, user, liveRow(table, rowID, at(1),
		`{"id":"g1","title":"高等代数","tags":"[\"特征值\"]","origin_link":"zhixin://question/q1","created_at":"2026-12-20T08:00:00.000Z","updated_at":"2026-12-20T08:01:00.000Z"}`))
	if !res.Results[0].Applied || res.Head != 2 || res.Results[0].ServerSeq != 2 {
		t.Fatalf("新客户端写入：%+v", res)
	}
	got := payloadObject(t, pullSyncRow(t, st, user, table, rowID))
	want := map[string]any{
		"id":          "g1",
		"title":       "高等代数",
		"tags":        `["特征值"]`,
		"origin_link": "zhixin://question/q1",
		"description": "旧客户端列",
		"created_at":  "2026-12-20T08:00:00.000Z",
		"updated_at":  "2026-12-20T08:01:00.000Z",
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("两次写入不同键集合应按键合并：\n得到 %+v\n期望 %+v", got, want)
	}

	// 3. 较早时间戳不参与合并，也不推进游标与 head。
	stale := mustPushRows(t, st, user, liveRow(table, rowID, at(0), `{"id":"g1","title":"过期写入","stale_only":true}`))
	if stale.Results[0].Applied || stale.Head != 2 || stale.Results[0].ServerSeq != 2 {
		t.Fatalf("旧时间戳不应胜出：%+v", stale)
	}
	got = payloadObject(t, pullSyncRow(t, st, user, table, rowID))
	if got["title"] != "高等代数" || got["stale_only"] != nil {
		t.Fatalf("旧时间戳载荷不应合并进来：%+v", got)
	}

	// 4. 旧客户端再次写少列（只有老列），时间更晚：合并保留新列，新客户端读取仍完整。
	res = mustPushRows(t, st, user, liveRow(table, rowID, at(2),
		`{"id":"g1","title":"旧端再改","created_at":"2026-12-20T08:00:00.000Z","updated_at":"2026-12-20T08:02:00.000Z"}`))
	if !res.Results[0].Applied || res.Head != 3 {
		t.Fatalf("旧客户端少列写入：%+v", res)
	}
	got = payloadObject(t, pullSyncRow(t, st, user, table, rowID))
	if got["title"] != "旧端再改" || got["tags"] != `["特征值"]` || got["origin_link"] != "zhixin://question/q1" {
		t.Fatalf("旧客户端少列写入不应抹掉新列：%+v", got)
	}

	// 5. 未知键不被拒绝，原样保留；同键更新仍生效。
	res = mustPushRows(t, st, user, liveRow(table, rowID, at(3),
		`{"id":"g1","title":"未来键","future_column":{"nested":true,"list":[1,2]}}`))
	if !res.Results[0].Applied || res.Head != 4 {
		t.Fatalf("未知键写入：%+v", res)
	}
	got = payloadObject(t, pullSyncRow(t, st, user, table, rowID))
	wantFuture := map[string]any{"nested": true, "list": []any{float64(1), float64(2)}}
	if got["title"] != "未来键" || !reflect.DeepEqual(got["future_column"], wantFuture) {
		t.Fatalf("未知键应原样保留：%+v", got)
	}
	if got["tags"] != `["特征值"]` {
		t.Fatalf("未知键写入也不应丢掉既有键：%+v", got)
	}

	// 6. 墓碑整行置空：旧键值不能残留在墓碑里。
	res = mustPushRows(t, st, user, tombstoneRow(table, rowID, at(4)))
	if !res.Results[0].Applied || res.Head != 5 || res.Results[0].ServerSeq != 5 {
		t.Fatalf("墓碑写入：%+v", res)
	}
	tomb := pullSyncRow(t, st, user, table, rowID)
	if tomb.DeletedAt == nil {
		t.Fatalf("墓碑行应有 deleted_at：%+v", tomb)
	}
	if obj := payloadObject(t, tomb); obj != nil {
		t.Fatalf("墓碑行载荷应为空：%+v", obj)
	}

	// 7. 墓碑之后严格更晚的活跃行可以复活，但只保留本次载荷的键，不能把墓碑前
	// 的 tags/description/future_column 合并回来。
	res = mustPushRows(t, st, user, liveRow(table, rowID, at(5), `{"id":"g1","title":"复活"}`))
	if !res.Results[0].Applied || res.Head != 6 || res.Results[0].ServerSeq != 6 {
		t.Fatalf("复活写入：%+v", res)
	}
	revived := pullSyncRow(t, st, user, table, rowID)
	if revived.DeletedAt != nil {
		t.Fatalf("复活行不应再是墓碑：%+v", revived)
	}
	if got := payloadObject(t, revived); !reflect.DeepEqual(got, map[string]any{"id": "g1", "title": "复活"}) {
		t.Fatalf("复活行只应保留本次载荷：%+v", got)
	}

	// 8. 再次删除后，载荷仍为空且游标继续单调推进。
	res = mustPushRows(t, st, user, tombstoneRow(table, rowID, at(6)))
	if !res.Results[0].Applied || res.Head != 7 || res.Results[0].ServerSeq != 7 {
		t.Fatalf("二次墓碑写入：%+v", res)
	}
	if obj := payloadObject(t, pullSyncRow(t, st, user, table, rowID)); obj != nil {
		t.Fatalf("二次墓碑载荷应为空：%+v", obj)
	}
}

// TestSyncPayloadKeyMergeWithinBatch 核对同一批里对同一行的多次胜出写入也按顺序
// 按键合并：前一条写入的键保留，后一条同名键覆盖。
func TestSyncPayloadKeyMergeWithinBatch(t *testing.T) {
	ctx := context.Background()
	st := newTestStore(t)
	const user = "sync-merge-batch"
	if err := createAccount(ctx, st, auth.User{ID: user, PasswordHash: "h"}, "merge-batch@b.cn"); err != nil {
		t.Fatalf("建账号：%v", err)
	}
	base := time.Date(2026, 12, 20, 9, 0, 0, 0, time.UTC)

	res := mustPushRows(t, st, user,
		liveRow(api.LearningGoal, "g2", base, `{"id":"g2","title":"第一版","a_only":1}`),
		liveRow(api.LearningGoal, "g2", base.Add(time.Second), `{"id":"g2","title":"第二版","b_only":2}`),
	)
	if len(res.Results) != 2 || !res.Results[0].Applied || !res.Results[1].Applied || res.Head != 2 ||
		res.Results[0].ServerSeq != 1 || res.Results[1].ServerSeq != 2 {
		t.Fatalf("同批两次写入：%+v", res)
	}
	got := payloadObject(t, pullSyncRow(t, st, user, api.LearningGoal, "g2"))
	want := map[string]any{
		"id":     "g2",
		"title":  "第二版",
		"a_only": float64(1),
		"b_only": float64(2),
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("同批写入应按顺序按键合并：\n得到 %+v\n期望 %+v", got, want)
	}
}

// TestSyncPayloadKeyMergeIsolatesAccounts 核对按键合并只发生在同一账号的行上：
// 不同账号的同名表与同名主键各自保留自己的键，一端的删除不影响另一端。
func TestSyncPayloadKeyMergeIsolatesAccounts(t *testing.T) {
	ctx := context.Background()
	st := newTestStore(t)
	for _, user := range []string{"sync-merge-a", "sync-merge-b"} {
		if err := createAccount(ctx, st, auth.User{ID: user, PasswordHash: "h"}, user+"@b.cn"); err != nil {
			t.Fatalf("建账号 %s：%v", user, err)
		}
	}
	base := time.Date(2026, 12, 20, 10, 0, 0, 0, time.UTC)
	const table = api.Memory
	const rowID = "shared-row"

	mustPushRows(t, st, "sync-merge-a", liveRow(table, rowID, base, `{"id":"shared-row","content":"账号 A","a_only":true}`))
	mustPushRows(t, st, "sync-merge-b", liveRow(table, rowID, base, `{"id":"shared-row","content":"账号 B","b_only":true}`))
	mustPushRows(t, st, "sync-merge-a", liveRow(table, rowID, base.Add(time.Minute), `{"id":"shared-row","a_extra":1}`))

	gotA := payloadObject(t, pullSyncRow(t, st, "sync-merge-a", table, rowID))
	wantA := map[string]any{"id": "shared-row", "content": "账号 A", "a_only": true, "a_extra": float64(1)}
	if !reflect.DeepEqual(gotA, wantA) {
		t.Fatalf("账号 A 的合并结果：\n得到 %+v\n期望 %+v", gotA, wantA)
	}
	gotB := payloadObject(t, pullSyncRow(t, st, "sync-merge-b", table, rowID))
	wantB := map[string]any{"id": "shared-row", "content": "账号 B", "b_only": true}
	if !reflect.DeepEqual(gotB, wantB) {
		t.Fatalf("账号 B 不应受账号 A 写入影响：\n得到 %+v\n期望 %+v", gotB, wantB)
	}

	// 一端的墓碑不改变另一端，也不把对方的键带进来。
	mustPushRows(t, st, "sync-merge-a", tombstoneRow(table, rowID, base.Add(2*time.Minute)))
	if tomb := pullSyncRow(t, st, "sync-merge-a", table, rowID); tomb.DeletedAt == nil || len(tomb.Payload) != 0 {
		t.Fatalf("账号 A 应为墓碑：%+v", tomb)
	}
	gotB = payloadObject(t, pullSyncRow(t, st, "sync-merge-b", table, rowID))
	if !reflect.DeepEqual(gotB, wantB) {
		t.Fatalf("账号 B 不应受账号 A 墓碑影响：%+v", gotB)
	}
}
