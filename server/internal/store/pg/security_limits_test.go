package pg

import (
	"context"
	"errors"
	"fmt"
	"io"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/backup"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

func securityStore(t *testing.T) *Store {
	t.Helper()
	st := newTestStore(t)
	if err := createAccount(t.Context(), st, auth.User{ID: "u", PasswordHash: "h"}, "security@b.cn"); err != nil {
		t.Fatal(err)
	}
	return st
}

func TestReplacementPayloadBudgetRollback(t *testing.T) {
	st := securityStore(t)
	ctx := t.Context()
	now := time.Now().UTC()
	row := syncsvc.RowInput{TableName: api.Memory, RowID: "m", UpdatedAt: now,
		Payload: []byte(fmt.Sprintf("{%q:%q}", "a", strings.Repeat("x", syncsvc.MaxRowBytes/2)))}
	if _, err := st.Push(ctx, "u", 1, []syncsvc.RowInput{row}, ""); err != nil {
		t.Fatal(err)
	}
	row.UpdatedAt = now.Add(time.Second)
	row.Payload = []byte(fmt.Sprintf("{%q:%q}", "b", strings.Repeat("x", syncsvc.MaxRowBytes)))
	if _, err := st.Push(ctx, "u", 1, []syncsvc.RowInput{row}, ""); !errors.Is(err, syncsvc.ErrPushTooLarge) {
		t.Fatalf("oversize replacement: %v", err)
	}
	page, err := st.PullPage(ctx, "u", 0, 1, 10, syncsvc.MaxRowBytes)
	if err != nil || page.Head != 1 || len(page.Rows) != 1 || page.Rows[0].Payload[2] != 'a' {
		t.Fatalf("incorrect rollback: %v head=%d", err, page.Head)
	}
	used, err := st.q.SyncRowBytes(ctx, "u")
	if err != nil || used < syncsvc.MaxRowBytes/2 {
		t.Fatalf("compressed size used for account quota: %d %v", used, err)
	}
}

func TestRebaselineSlotsAndExpiry(t *testing.T) {
	st := securityStore(t)
	ctx := t.Context()
	now := time.Now().UTC()
	start := func(at time.Time) error {
		_, err := st.RebaselineStart(ctx, "u", syncsvc.State{Generation: 1}, at.Add(syncsvc.RebaselineSessionTTL))
		return err
	}
	results := make(chan error, 4)
	for range 4 {
		go func() { results <- start(now) }()
	}
	accepted := 0
	for range 4 {
		err := <-results
		if err == nil {
			accepted++
		} else if !errors.Is(err, syncsvc.ErrStorageFull) {
			t.Fatal(err)
		}
	}
	if accepted != 2 {
		t.Fatalf("accepted %d", accepted)
	}
	if err := start(now.Add(syncsvc.RebaselineSessionTTL)); err != nil {
		t.Fatal(err)
	}
	if n, err := st.q.CountRebaselineSessions(ctx, "u"); err != nil || n != 1 {
		t.Fatalf("sessions %d: %v", n, err)
	}
}

func TestRosterCapacityAndPruning(t *testing.T) {
	st := securityStore(t)
	ctx := t.Context()
	touch := func(id string) {
		t.Helper()
		if err := st.TouchDevice(ctx, "u", id, 0, 0, 43); err != nil {
			t.Fatal(err)
		}
	}
	for i := range 12 {
		touch(fmt.Sprint(i))
	}
	touch("0")
	if devices, err := st.Devices(ctx, "u", 100); err != nil || len(devices) != 10 {
		t.Fatalf("hourly cap %d %v", len(devices), err)
	}
	for batch := 1; batch <= 5; batch++ {
		if _, err := st.pool.Exec(ctx, "UPDATE sync_device SET first_seen=now()-interval '2 hours' WHERE user_id='u'"); err != nil {
			t.Fatal(err)
		}
		for i := range 10 {
			touch(fmt.Sprint(batch*10 + i))
		}
	}
	if devices, err := st.Devices(ctx, "u", 100); err != nil || len(devices) != 50 {
		t.Fatalf("roster cap %d %v", len(devices), err)
	}
	if _, err := st.pool.Exec(ctx, "UPDATE sync_device SET last_seen=now()-interval '181 days' WHERE user_id='u'"); err != nil {
		t.Fatal(err)
	}
	touch("0")
	if err := st.PruneInactiveSyncDevices(ctx); err != nil {
		t.Fatal(err)
	}
	if devices, err := st.Devices(ctx, "u", 100); err != nil || len(devices) != 1 || devices[0].DeviceID != "0" {
		t.Fatalf("pruning: %+v %v", devices, err)
	}
}

type cancelAfterBackupWrite struct {
	objectstore.Store
	cancel context.CancelFunc
}

func (s cancelAfterBackupWrite) Put(ctx context.Context, key string, data io.Reader, info objectstore.Info) error {
	if err := s.Store.Put(ctx, key, data, info); err != nil {
		return err
	}
	s.cancel()
	return nil
}

func (s cancelAfterBackupWrite) Remove(ctx context.Context, key string) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	return s.Store.Remove(ctx, key)
}

func TestCancelledBackupRegistrationRemovesNewObject(t *testing.T) {
	st := securityStore(t)
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	st.objects = cancelAfterBackupWrite{Store: st.objects, cancel: cancel}
	m := backup.Meta{ID: "cancelled", SHA256: "sha", Size: 3, CreatedAt: time.Now().UTC()}
	if err := st.Put(ctx, "u", m, strings.NewReader("zip"), 1); !errors.Is(err, context.Canceled) {
		t.Fatalf("register with cancelled context: %v", err)
	}
	if list, err := st.List(t.Context(), "u"); err != nil || len(list) != 0 {
		t.Fatalf("metadata after cancellation: %v %v", list, err)
	}
	if _, err := st.objects.Stat(t.Context(), objectstore.BackupKey("u", m.ID)); !errors.Is(err, objectstore.ErrNotFound) {
		t.Fatalf("orphan after cancellation: %v", err)
	}
}

func TestBackupTrimFailureRollsBackRegistration(t *testing.T) {
	st := securityStore(t)
	ctx := t.Context()
	base := time.Now().UTC()
	put := func(id string, at time.Time) error {
		return st.Put(ctx, "u", backup.Meta{ID: id, SHA256: "sha", Size: 3, CreatedAt: at}, strings.NewReader("zip"), 1)
	}
	if err := put("first", base); err != nil {
		t.Fatal(err)
	}
	if _, err := st.pool.Exec(ctx, `CREATE OR REPLACE FUNCTION fail_trim() RETURNS trigger LANGUAGE plpgsql AS $$
 BEGIN RAISE EXCEPTION 'test trim failure'; END $$;
 CREATE TRIGGER fail_trim_trigger BEFORE DELETE ON backup FOR EACH ROW EXECUTE FUNCTION fail_trim()`); err != nil {
		t.Fatal(err)
	}
	if err := put("second", base.Add(time.Minute)); err == nil {
		t.Fatal("trim failure reported success")
	}
	if got, err := st.List(ctx, "u"); err != nil || len(got) != 1 || got[0].ID != "first" {
		t.Fatalf("list after failure: %v %v", got, err)
	}
	if _, err := st.objects.Stat(ctx, objectstore.BackupKey("u", "second")); !errors.Is(err, objectstore.ErrNotFound) {
		t.Fatalf("orphan backup: %v", err)
	}
	if _, err := st.pool.Exec(ctx, "DROP TRIGGER fail_trim_trigger ON backup; DROP FUNCTION fail_trim()"); err != nil {
		t.Fatal(err)
	}
	if err := put("second", base.Add(time.Minute)); err != nil {
		t.Fatal(err)
	}
	if got, err := st.List(ctx, "u"); err != nil || len(got) != 1 || got[0].ID != "second" {
		t.Fatalf("retry: %v %v", got, err)
	}
}
