package pg

import (
	"context"
	"encoding/json"
	"errors"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

// TestSyncStoreContract 针对真实 PostgreSQL 运行 Sync v2 契约用例。
func TestSyncStoreContract(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u-contract", PasswordHash: "h"}, "contract@b.cn"); err != nil {
		t.Fatalf("create user: %v", err)
	}
	base := time.Date(2026, 12, 15, 8, 0, 0, 0, time.UTC)

	res, err := st.Push(ctx, "u-contract", 1, []syncsvc.RowInput{
		{
			TableName: api.LearningGoal,
			RowID:     "g1",
			UpdatedAt: base,
			Payload:   json.RawMessage(`{"id":"g1","title":"高数"}`),
		},
	}, "dev-1")
	if err != nil || res.Head != 1 || res.Generation != 1 || !res.Results[0].Applied {
		t.Fatalf("initial push: %+v %v", res, err)
	}

	// 同时间戳重放应幂等不覆写、不递增 head。
	replay, err := st.Push(ctx, "u-contract", 1, []syncsvc.RowInput{
		{
			TableName: api.LearningGoal,
			RowID:     "g1",
			UpdatedAt: base,
			Payload:   json.RawMessage(`{"id":"g1","title":"高数"}`),
		},
	}, "dev-1")
	if err != nil || replay.Head != 1 || replay.Results[0].Applied || replay.Results[0].ServerSeq != 1 {
		t.Fatalf("idempotent replay: %+v %v", replay, err)
	}

	// 仅严格更晚的软删除生成永久轻量墓碑且清空 payload。
	delTime := base.Add(time.Second)
	delRes, err := st.Push(ctx, "u-contract", 1, []syncsvc.RowInput{
		{
			TableName: api.LearningGoal,
			RowID:     "g1",
			UpdatedAt: delTime,
			DeletedAt: &delTime,
		},
	}, "dev-2")
	if err != nil || delRes.Head != 2 || !delRes.Results[0].Applied || delRes.Results[0].ServerSeq != 2 {
		t.Fatalf("tombstone push: %+v %v", delRes, err)
	}
	page, err := st.PullPage(ctx, "u-contract", 0, 1, 200, 4<<20)
	if err != nil || len(page.Rows) != 1 || page.Rows[0].DeletedAt == nil || page.Rows[0].Payload != nil {
		t.Fatalf("tombstone pull: %+v %v", page, err)
	}

	// generation 不一致返回 ErrGenerationMismatch。
	if _, err := st.Push(ctx, "u-contract", 2, []syncsvc.RowInput{
		{TableName: api.Memory, RowID: "m1", UpdatedAt: delTime, Payload: json.RawMessage(`{}`)},
	}, "dev-1"); !errors.Is(err, syncsvc.ErrGenerationMismatch) {
		t.Fatalf("future gen push should fail, got %v", err)
	}
}

func TestDedupeRebaselineRows(t *testing.T) {
	t1 := time.Date(2026, 12, 20, 8, 0, 0, 0, time.UTC)
	t2 := t1.Add(time.Second)
	del := t2
	rows := []syncsvc.RowInput{
		{TableName: api.LearningGoal, RowID: "g1", UpdatedAt: t2, Payload: json.RawMessage(`{"v":2}`)},
		{TableName: api.LearningGoal, RowID: "g1", UpdatedAt: t1, Payload: json.RawMessage(`{"v":1}`)},
		{TableName: api.LearningGoal, RowID: "g1", UpdatedAt: t2, DeletedAt: &del},
		{TableName: api.Memory, RowID: "m1", UpdatedAt: t1, Payload: json.RawMessage(`{"m":1}`)},
	}
	got := dedupeRebaselineRows(rows)
	if len(got) != 2 {
		t.Fatalf("want 2 deduped rows, got %d: %+v", len(got), got)
	}
	if got[0].RowID != "g1" || got[0].DeletedAt == nil {
		t.Fatalf("同时间戳墓碑应胜出: %+v", got[0])
	}
	if got[1].RowID != "m1" || string(got[1].Payload) != `{"m":1}` {
		t.Fatalf("另一主键应原样保留: %+v", got[1])
	}
}

func TestTouchDeviceUpdatesLastSeenWithoutAdvancingSeq(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u-touch", PasswordHash: "h"}, "touch@b.cn"); err != nil {
		t.Fatalf("create user: %v", err)
	}
	if err := st.TouchDevice(ctx, "u-touch", "dev-1", 0, 0); err != nil {
		t.Fatalf("initial touch: %v", err)
	}
	oldTime := time.Now().UTC().Add(-10 * time.Minute)
	if _, err := st.pool.Exec(ctx,
		`UPDATE sync_device SET last_seen = $1 WHERE user_id = $2 AND device_id = $3`,
		oldTime, "u-touch", "dev-1"); err != nil {
		t.Fatalf("backdate last_seen: %v", err)
	}
	// Repeat touch with same synced_seq (0) must still refresh last_seen.
	if err := st.TouchDevice(ctx, "u-touch", "dev-1", 0, 0); err != nil {
		t.Fatalf("repeat touch: %v", err)
	}
	devices, err := st.Devices(ctx, "u-touch", 10)
	if err != nil || len(devices) != 1 {
		t.Fatalf("list devices: %+v %v", devices, err)
	}
	if !devices[0].LastSeen.After(oldTime.Add(5 * time.Minute)) {
		t.Fatalf("expected last_seen to refresh even when synced_seq did not advance, old=%v got=%v", oldTime, devices[0].LastSeen)
	}
}

// TestTouchDeviceRecordsSchemaVersion 核对设备名册记下各设备最近上报的库结构
// 版本（ADR-0159）：上报 0 表示这次请求没有带版本，保留已经记下的值；上报新
// 版本时覆盖，服务端据此判断能否提高 min_client_schema_version。
func TestTouchDeviceRecordsSchemaVersion(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u-schema", PasswordHash: "h"}, "schema@b.cn"); err != nil {
		t.Fatalf("create user: %v", err)
	}
	if err := st.TouchDevice(ctx, "u-schema", "dev-1", 0, 42); err != nil {
		t.Fatalf("touch with 42: %v", err)
	}
	devices, err := st.Devices(ctx, "u-schema", 10)
	if err != nil || len(devices) != 1 || devices[0].SchemaVersion != 42 {
		t.Fatalf("记录 42：%+v %v", devices, err)
	}

	// 推送与重建不带版本，不能把已经记下的版本抹成 0。
	if err := st.TouchDevice(ctx, "u-schema", "dev-1", 0, 0); err != nil {
		t.Fatalf("touch without version: %v", err)
	}
	devices, err = st.Devices(ctx, "u-schema", 10)
	if err != nil || len(devices) != 1 || devices[0].SchemaVersion != 42 {
		t.Fatalf("缺失版本时应保留 42：%+v %v", devices, err)
	}

	if err := st.TouchDevice(ctx, "u-schema", "dev-1", 0, 43); err != nil {
		t.Fatalf("touch with 43: %v", err)
	}
	devices, err = st.Devices(ctx, "u-schema", 10)
	if err != nil || len(devices) != 1 || devices[0].SchemaVersion != 43 {
		t.Fatalf("升级后应记录 43：%+v %v", devices, err)
	}
}
