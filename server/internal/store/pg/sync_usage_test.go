package pg

import (
	"errors"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

func checkUsageCounter(t *testing.T, st *Store, user string) {
	t.Helper()
	acc, err := st.q.SyncAccount(t.Context(), user)
	if err != nil {
		t.Fatal(err)
	}
	want, err := st.q.SyncRowBytes(t.Context(), user)
	if err != nil || acc.UsedBytes != want {
		t.Fatalf("counter=%d full sum=%d: %v", acc.UsedBytes, want, err)
	}
}

func TestSyncFinalUsage(t *testing.T) {
	ctx := t.Context()
	st := newTestStore(t)
	const user = "sync-quota"
	if err := createAccount(ctx, st, auth.User{ID: user, PasswordHash: "h"}, "quota@b.cn"); err != nil {
		t.Fatal(err)
	}
	base := time.Date(2026, 12, 15, 8, 0, 0, 0, time.UTC)
	row := syncsvc.RowInput{TableName: api.Tag, RowID: "a", UpdatedAt: base, Payload: []byte(`{"title":"original"}`)}
	if _, err := st.Push(ctx, user, 1, []syncsvc.RowInput{row}, "first"); err != nil {
		t.Fatal(err)
	}
	limit, err := st.q.SyncRowBytes(ctx, user)
	if err != nil || limit <= 0 {
		t.Fatalf("usage %d: %v", limit, err)
	}
	push := func(rows ...syncsvc.RowInput) syncsvc.PushResult {
		t.Helper()
		result, err := st.pushWithLimit(ctx, user, 1, rows, "first", limit)
		if err != nil {
			t.Fatal(err)
		}
		checkUsageCounter(t, st, user)
		return result
	}
	if r := push(row); r.Head != 1 || r.Results[0].Applied {
		t.Fatalf("replay: %+v", r)
	}
	row.UpdatedAt = base.Add(time.Second)
	if r := push(row); r.Head != 2 || !r.Results[0].Applied {
		t.Fatalf("replace: %+v", r)
	}

	// 中间版本超出限额，最终只留下墓碑。重放时间戳较早的行应返回墓碑的游标。
	large := row
	large.UpdatedAt = base.Add(2 * time.Second)
	large.Payload = []byte(`{"title":"longer than the original"}`)
	deleted := row
	at := base.Add(3 * time.Second)
	deleted.DeletedAt = &at
	r := push(large, deleted, large)
	if r.Head != 4 || !r.Results[0].Applied || r.Results[0].ServerSeq != 3 || !r.Results[1].Applied || r.Results[2].Applied || r.Results[2].ServerSeq != 4 {
		t.Fatalf("versions: %+v", r)
	}
	want := int64(len(row.TableName) + len(row.RowID) + 128)
	if used, err := st.q.SyncRowBytes(ctx, user); err != nil || used != want {
		t.Fatalf("tombstone: %d want %d, %v", used, want, err)
	}

	row.UpdatedAt = base.Add(4 * time.Second)
	extra := row
	extra.RowID = "b"
	failed, err := st.pushWithLimit(ctx, user, 1, []syncsvc.RowInput{row, extra}, "other", limit)
	if !errors.Is(err, syncsvc.ErrStorageFull) || failed.Head != 4 || failed.Generation != 1 || len(failed.Results) != 0 {
		t.Fatalf("overflow: %+v %v", failed, err)
	}
	checkUsageCounter(t, st, user)
	page, err := st.PullPage(ctx, user, 0, 1, 10, 1<<20)
	if err != nil || page.Head != 4 || len(page.Rows) != 1 || page.Rows[0].DeletedAt == nil || len(page.Rows[0].Payload) != 0 {
		t.Fatalf("rollback: %+v %v", page, err)
	}
	if r := push(row); r.Head != 5 || !r.Results[0].Applied {
		t.Fatalf("restore: %+v", r)
	}
}

func TestSyncRebaselineBatchRollback(t *testing.T) {
	ctx := t.Context()
	st := newTestStore(t)
	const user = "sync-restore"
	if err := createAccount(ctx, st, auth.User{ID: user, PasswordHash: "h"}, "restore@b.cn"); err != nil {
		t.Fatal(err)
	}
	row := syncsvc.RowInput{TableName: api.Tag, RowID: "old", UpdatedAt: time.Date(2026, 12, 15, 8, 0, 0, 0, time.UTC), Payload: []byte(`{"title":"a"}`)}
	if _, err := st.Push(ctx, user, 1, []syncsvc.RowInput{row}, "first"); err != nil {
		t.Fatal(err)
	}
	if err := st.TouchDevice(ctx, user, "first", 1, 1, syncsvc.ClientSchemaVersion); err != nil {
		t.Fatal(err)
	}
	expected := syncsvc.State{Generation: 1, Head: 1}
	rows := make([]syncsvc.RowInput, 501)
	for i := range rows {
		rows[i] = row
		rows[i].RowID = fmt.Sprintf("g%03d", i)
	}
	checkRollback := func() {
		t.Helper()
		checkUsageCounter(t, st, user)
		page, err := st.PullPage(ctx, user, 0, 1, 10, 1<<20)
		if err != nil || page.Generation != 1 || page.Head != 1 || len(page.Rows) != 1 || page.Rows[0].RowID != "old" {
			t.Fatalf("old baseline: %+v %v", page, err)
		}
		devices, err := st.Devices(ctx, user, 10)
		if err != nil || len(devices) != 1 || devices[0].SyncedSeq != 1 || devices[0].DeviceID != "first" {
			t.Fatalf("devices: %+v %v", devices, err)
		}
	}
	if _, err := st.rebaselineWithLimit(ctx, user, expected, rows, "other", 1000); !errors.Is(err, syncsvc.ErrStorageFull) {
		t.Fatalf("quota: %v", err)
	}
	checkRollback()
	last := rows[500]
	rows[500] = liveRow(api.Material, "new", row.UpdatedAt, `{"source_file_hash":"`+strings.Repeat("a", 64)+`"}`)
	if _, err := st.Rebaseline(ctx, user, expected, rows, "other"); !errors.Is(err, syncsvc.ErrAttachmentNotReady) {
		t.Fatalf("最后一批缺少原件时应拒绝整库替换：%v", err)
	}
	checkRollback()
	rows[500] = last
	// 最后一批的数据库写入错误也必须撤销前面已经执行的语句。
	rows[500].Payload = []byte(`{"bad":"\u0000"}`)
	if _, err := st.Rebaseline(ctx, user, expected, rows, "other"); err == nil {
		t.Fatal("invalid jsonb accepted")
	}
	checkRollback()
	rows[500].Payload = row.Payload
	result, err := st.Rebaseline(ctx, user, expected, rows, "other")
	if err != nil || result.Generation != 2 || result.Head != 501 {
		t.Fatalf("retry: %+v %v", result, err)
	}
	checkUsageCounter(t, st, user)
	page, err := st.PullPage(ctx, user, 499, 2, 10, 1<<20)
	if err != nil || len(page.Rows) != 2 || page.Rows[0].RowID != "g499" || page.Rows[1].RowID != "g500" {
		t.Fatalf("batch boundary: %+v %v", page, err)
	}
	if err := st.Reset(ctx, user); err != nil {
		t.Fatal(err)
	}
	checkUsageCounter(t, st, user)
}
