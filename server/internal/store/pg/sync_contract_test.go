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
			TableName: api.Tag,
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
			TableName: api.Tag,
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
			TableName: api.Tag,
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
		{TableName: api.Tag, RowID: "g1", UpdatedAt: t2, Payload: json.RawMessage(`{"v":2}`)},
		{TableName: api.Tag, RowID: "g1", UpdatedAt: t1, Payload: json.RawMessage(`{"v":1}`)},
		{TableName: api.Tag, RowID: "g1", UpdatedAt: t2, DeletedAt: &del},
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
	if err := st.TouchDevice(ctx, "u-touch", "dev-1", 0, 0, syncsvc.ClientSchemaVersion); err != nil {
		t.Fatalf("initial touch: %v", err)
	}
	oldTime := time.Now().UTC().Add(-10 * time.Minute)
	if _, err := st.pool.Exec(ctx,
		`UPDATE sync_device SET last_seen = $1 WHERE user_id = $2 AND device_id = $3`,
		oldTime, "u-touch", "dev-1"); err != nil {
		t.Fatalf("backdate last_seen: %v", err)
	}
	// Repeat touch with same synced_seq (0) must still refresh last_seen.
	if err := st.TouchDevice(ctx, "u-touch", "dev-1", 0, 0, syncsvc.ClientSchemaVersion); err != nil {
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

func TestTouchDeviceRecordsSchemaVersion(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u-schema", PasswordHash: "h"}, "schema@b.cn"); err != nil {
		t.Fatalf("create user: %v", err)
	}
	if _, err := st.Push(ctx, "u-schema", 1, nil, "dev-1"); err != nil {
		t.Fatal(err)
	}
	devices, err := st.Devices(ctx, "u-schema", 10)
	if err != nil || len(devices) != 1 || devices[0].SchemaVersion != syncsvc.ClientSchemaVersion {
		t.Fatalf("推送后应记录当前结构版本：%+v %v", devices, err)
	}
}

func TestTouchDeviceFastPath(t *testing.T) {
	st := newTestStore(t)
	ctx := t.Context()
	const user = "touch-fast"
	if err := createAccount(ctx, st, auth.User{ID: user, PasswordHash: "h"}, "fast@b.cn"); err != nil {
		t.Fatal(err)
	}
	row := syncsvc.RowInput{TableName: api.Tag, RowID: "a", UpdatedAt: time.Now(), Payload: []byte(`{}`)}
	if _, err := st.Push(ctx, user, 1, []syncsvc.RowInput{row}, "phone"); err != nil {
		t.Fatal(err)
	}
	if err := st.TouchDevice(ctx, user, "phone", 1, 1, 43); err != nil {
		t.Fatal(err)
	}
	tx, err := st.pool.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback(ctx)
	if _, err := st.q.WithTx(tx).LockSyncAccount(ctx, user); err != nil {
		t.Fatal(err)
	}
	// 同一游标、旧游标与超出 head 的游标都不会改变已同步位置。
	quick, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	for _, seq := range []int64{1, 0, 2} {
		if err := st.TouchDevice(quick, user, "phone", seq, 1, 43); err != nil {
			t.Fatalf("seq=%d: %v", seq, err)
		}
	}
	if err := tx.Rollback(ctx); err != nil {
		t.Fatal(err)
	}
	if err := st.TouchDevice(ctx, user, "phone", 1, 1, 44); err != nil {
		t.Fatal(err)
	}
	devices, err := st.Devices(ctx, user, 10)
	if err != nil || len(devices) != 1 || devices[0].SyncedSeq != 1 || devices[0].SchemaVersion != 44 {
		t.Fatalf("devices: %+v %v", devices, err)
	}
}
