package pg

import (
	"context"
	"errors"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
)

func TestTransferReservations(t *testing.T) {
	s := newTestStore(t)
	ctx := context.Background()
	day := time.Date(2026, 12, 24, 0, 0, 0, 0, time.UTC)
	for _, id := range []string{"a", "b"} {
		if err := createAccount(ctx, s, auth.User{ID: id, PasswordHash: "h"}, id+"@b.cn"); err != nil {
			t.Fatal(err)
		}
	}
	check := func(user, dir string, n int64, want bool) {
		t.Helper()
		ok, err := s.ReserveTransfer(ctx, user, dir, day, n, 6, 10)
		if err != nil || ok != want {
			t.Fatalf("%s %s %d: %v %v", user, dir, n, ok, err)
		}
	}
	check("a", "upload", 7, false)
	check("a", "upload", 6, true)
	check("a", "upload", 1, false)
	check("b", "upload", 4, true)
	check("b", "upload", 1, false)
	if err := s.ReleaseTransfer(ctx, "a", "upload", day, 2); err != nil {
		t.Fatal(err)
	}
	check("b", "upload", 2, true)
	var successes atomic.Int32
	var wg sync.WaitGroup
	for i := 0; i < 24; i++ {
		user := []string{"a", "b"}[i%2]
		wg.Go(func() {
			ok, err := s.ReserveTransfer(ctx, user, "download", day, 1, 6, 10)
			if err != nil {
				t.Error(err)
			}
			if ok {
				successes.Add(1)
			}
		})
	}
	wg.Wait()
	if successes.Load() != 10 {
		t.Fatalf("global download reservations: %d", successes.Load())
	}
	if err := s.DeleteUser(ctx, "a"); err != nil {
		t.Fatal(err)
	}
	check("b", "download", 1, false)
	day = day.AddDate(0, 0, 1)
	check("b", "download", 6, true)
	if err := s.PruneTransfers(ctx, day); err != nil {
		t.Fatal(err)
	}
	check("b", "download", 1, false)
	day = day.AddDate(0, 0, -1)
	check("b", "upload", 6, true)
}

func TestTransferWaitCancellationAndDirections(t *testing.T) {
	s := newTestStore(t)
	ctx := t.Context()
	if err := createAccount(ctx, s, auth.User{ID: "wait", PasswordHash: "h"}, "wait@b.cn"); err != nil {
		t.Fatal(err)
	}
	day := time.Now().UTC()
	for range cap(s.transferUpload) {
		leave, err := s.enterTransfer(ctx, "upload")
		if err != nil {
			t.Fatal(err)
		}
		defer leave()
	}
	canceled, cancel := context.WithCancel(ctx)
	cancel()
	if ok, err := s.ReserveTransfer(canceled, "wait", "upload", day, 1, 1, 1); ok || !errors.Is(err, context.Canceled) {
		t.Fatalf("reserve: %v %v", ok, err)
	}
	if err := s.ReleaseTransfer(canceled, "wait", "upload", day, 1); !errors.Is(err, context.Canceled) {
		t.Fatalf("refund: %v", err)
	}
	other, stop := context.WithTimeout(ctx, 2*time.Second)
	defer stop()
	if ok, err := s.ReserveTransfer(other, "wait", "download", day, 1, 1, 1); !ok || err != nil {
		t.Fatalf("download: %v %v", ok, err)
	}
}
