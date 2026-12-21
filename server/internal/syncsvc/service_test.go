package syncsvc

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
)

func TestServiceFutureClockLimit(t *testing.T) {
	now := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	limit := now.Add(24 * time.Hour)
	future := limit.Add(time.Nanosecond)
	svc := NewService(OpenTestStore(t, "u1"), 2, 42, 42).SetClock(func() time.Time { return now })
	ctx := t.Context()
	live := api.SyncRowInput{TableName: api.Memory, RowId: "m1", UpdatedAt: limit, Payload: rawPayload("{}")}
	deleted := api.SyncRowInput{TableName: api.Memory, RowId: "m2", UpdatedAt: now, DeletedAt: &limit}
	if _, err := svc.Push(ctx, "u1", 1, []api.SyncRowInput{live, deleted}, "dev"); err != nil {
		t.Fatalf("exactly 24 hours ahead: %v", err)
	}
	expected, err := svc.State(ctx, "u1")
	if err != nil {
		t.Fatal(err)
	}
	live.RowId = "m3"
	deleted.DeletedAt = &future
	if _, err := svc.Push(ctx, "u1", 1, []api.SyncRowInput{live, deleted}, "dev"); !errors.Is(err, ErrInvalid) {
		t.Fatalf("future deleted_at: %v", err)
	}
	live.UpdatedAt = future
	if _, err := svc.Rebaseline(ctx, "u1", expected, []api.SyncRowInput{live}, "dev"); !errors.Is(err, ErrInvalid) {
		t.Fatalf("future updated_at: %v", err)
	}
	if got, err := svc.State(ctx, "u1"); err != nil || got != expected {
		t.Fatalf("rejected batches changed state: %+v, %v", got, err)
	}
}

func TestServicePushLWWAndPullCursor(t *testing.T) {
	store := OpenTestStore(t, "u1")
	svc := NewService(store, 2, 37, 37)
	ctx := context.Background()

	t1 := time.Date(2026, 12, 15, 10, 0, 0, 0, time.UTC)
	t2 := t1.Add(time.Second)
	t0 := t1.Add(-time.Second)

	rawA := json.RawMessage(`{"id":"g1","title":"线代"}`)
	rawB := json.RawMessage(`{"id":"g1","title":"高等代数"}`)
	rawOld := json.RawMessage(`{"id":"g1","title":"旧标题"}`)

	res, err := svc.Push(ctx, "u1", 1, []api.SyncRowInput{
		{TableName: api.LearningGoal, RowId: "g1", UpdatedAt: t1, Payload: &rawA},
	}, "dev-a")
	if err != nil || res.Head != 1 || res.Generation != 1 || len(res.Results) != 1 || !res.Results[0].Applied {
		t.Fatalf("initial push: %+v %v", res, err)
	}

	// 旧时间戳和同时间戳不覆写，也不推进 head。
	res, err = svc.Push(ctx, "u1", 1, []api.SyncRowInput{
		{TableName: api.LearningGoal, RowId: "g1", UpdatedAt: t0, Payload: &rawOld},
		{TableName: api.LearningGoal, RowId: "g1", UpdatedAt: t1, Payload: &rawB},
	}, "dev-b")
	if err != nil || res.Head != 1 || res.Results[0].Applied || res.Results[1].Applied || res.Results[0].ServerSeq != 1 {
		t.Fatalf("stale/tie push should not overwrite: %+v %v", res, err)
	}

	// 更新时间胜出并推高 server_seq，删除行清空 payload 成轻量墓碑。
	res, err = svc.Push(ctx, "u1", 1, []api.SyncRowInput{
		{TableName: api.LearningGoal, RowId: "g1", UpdatedAt: t2, Payload: &rawB},
		{TableName: api.Memory, RowId: "m1", UpdatedAt: t2, DeletedAt: &t2, Payload: &rawA},
	}, "dev-a")
	if err != nil || res.Head != 3 || !res.Results[0].Applied || res.Results[0].ServerSeq != 2 || res.Results[1].ServerSeq != 3 {
		t.Fatalf("update + tombstone push: %+v %v", res, err)
	}

	// 拉取按游标分页，并且墓碑 payload 为 nil。
	limit := 1
	gen := int64(1)
	after := int64(0)
	p1, err := svc.Pull(ctx, "u1", &after, &gen, &limit)
	if err != nil || !p1.HasMore || p1.ResetRequired || len(p1.Rows) != 1 || p1.Rows[0].ServerSeq != 2 {
		t.Fatalf("pull page 1: %+v %v", p1, err)
	}
	after = p1.Rows[0].ServerSeq
	p2, err := svc.Pull(ctx, "u1", &after, &gen, &limit)
	if err != nil || p2.HasMore || len(p2.Rows) != 1 || p2.Rows[0].DeletedAt == nil || p2.Rows[0].Payload != nil {
		t.Fatalf("pull page 2 (tombstone): %+v %v", p2, err)
	}
}

func TestConcurrentRebaselineConsumesConfirmationOnce(t *testing.T) {
	svc := NewService(OpenTestStore(t, "u1"), 2, 37, 37)
	expected := State{Generation: 1, Head: 0}
	start := make(chan struct{})
	results := make(chan error, 2)
	for _, device := range []string{"dev-a", "dev-b"} {
		go func() {
			<-start
			_, err := svc.Rebaseline(t.Context(), "u1", expected, []api.SyncRowInput{}, device)
			results <- err
		}()
	}
	close(start)
	a, b := <-results, <-results
	if !((a == nil && errors.Is(b, ErrBaselineChanged)) || (b == nil && errors.Is(a, ErrBaselineChanged))) {
		t.Fatalf("same confirmation must succeed exactly once: %v, %v", a, b)
	}
}

func TestServiceRebaselineBumpsGenerationAndTriggersReset(t *testing.T) {
	store := OpenTestStore(t, "u1")
	svc := NewService(store, 2, 37, 37)
	ctx := context.Background()
	now := time.Date(2026, 12, 15, 12, 0, 0, 0, time.UTC)
	raw := json.RawMessage(`{"id":"g1","title":"旧"}`)
	rawNew := json.RawMessage(`{"id":"g2","title":"恢复后"}`)

	if _, err := svc.Push(ctx, "u1", 1, []api.SyncRowInput{
		{TableName: api.LearningGoal, RowId: "g1", UpdatedAt: now, Payload: &raw},
	}, "dev-1"); err != nil {
		t.Fatalf("push: %v", err)
	}
	for _, stale := range []State{{Generation: 1, Head: 0}, {Generation: 2, Head: 1}} {
		if _, err := svc.Rebaseline(ctx, "u1", stale, []api.SyncRowInput{}, "dev-2"); !errors.Is(err, ErrBaselineChanged) {
			t.Fatalf("stale confirmation %+v: %v", stale, err)
		}
	}
	rebased, err := svc.Rebaseline(ctx, "u1", State{Generation: 1, Head: 1}, []api.SyncRowInput{
		{TableName: api.LearningGoal, RowId: "g2", UpdatedAt: now.Add(time.Minute), Payload: &rawNew},
	}, "dev-1")
	if err != nil || rebased.Head != 1 || rebased.Generation != 2 {
		t.Fatalf("rebaseline: %+v %v", rebased, err)
	}

	if _, err := svc.Push(ctx, "u1", 1, []api.SyncRowInput{
		{TableName: api.LearningGoal, RowId: "g1", UpdatedAt: now.Add(time.Hour), Payload: &raw},
	}, "dev-2"); !errors.Is(err, ErrGenerationMismatch) {
		t.Fatalf("stale generation push should fail with ErrGenerationMismatch, got %v", err)
	}

	genOld := int64(1)
	afterOld := int64(5)
	page, err := svc.Pull(ctx, "u1", &afterOld, &genOld, nil)
	if err != nil || !page.ResetRequired || page.Generation != 2 || len(page.Rows) != 1 || page.Rows[0].RowID != "g2" {
		t.Fatalf("stale generation pull should force full re-pull from seq 0: %+v %v", page, err)
	}
}

func TestServicePullPageRespectsByteBudget(t *testing.T) {
	store := OpenTestStore(t, "u1")
	svc := NewService(store, 2, 37, 37).SetMaxPullBytes(MaxRowBytes)
	ctx := context.Background()
	now := time.Date(2026, 12, 15, 13, 0, 0, 0, time.UTC)

	bigText := strings.Repeat("x", MaxRowBytes-64)
	p1Raw := json.RawMessage(`{"id":"p1","content":"` + bigText + `"}`)
	p2Raw := json.RawMessage(`{"id":"p2","content":"` + bigText + `"}`)
	if _, err := svc.Push(ctx, "u1", 1, []api.SyncRowInput{
		{TableName: api.MaterialPage, RowId: "p1", UpdatedAt: now, Payload: &p1Raw},
		{TableName: api.MaterialPage, RowId: "p2", UpdatedAt: now, Payload: &p2Raw},
	}, "dev-1"); err != nil {
		t.Fatalf("push large rows: %v", err)
	}
	after := int64(0)
	gen := int64(1)
	page1, err := svc.Pull(ctx, "u1", &after, &gen, nil)
	if err != nil || !page1.HasMore || len(page1.Rows) != 1 || page1.Rows[0].RowID != "p1" {
		t.Fatalf("page 1 byte truncation: %+v %v", page1, err)
	}
	after = page1.Rows[0].ServerSeq
	page2, err := svc.Pull(ctx, "u1", &after, &gen, nil)
	if err != nil || page2.HasMore || len(page2.Rows) != 1 || page2.Rows[0].RowID != "p2" {
		t.Fatalf("page 2 byte truncation: %+v %v", page2, err)
	}
}
