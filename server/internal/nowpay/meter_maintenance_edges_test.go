package nowpay

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/metrics"
)

type errLedger struct {
	fakeLedger
	unsettledErr       error
	unsettledGlobalErr error
	noteAttemptErr     error
	setStatusErr       error
	saveBalanceErr     error
}

func (e *errLedger) Unsettled(ctx context.Context, userID string, limit int) ([]Charge, error) {
	if e.unsettledErr != nil {
		return nil, e.unsettledErr
	}
	return e.fakeLedger.Unsettled(ctx, userID, limit)
}

func (e *errLedger) UnsettledGlobal(ctx context.Context, before time.Time, limit int) ([]Charge, error) {
	if e.unsettledGlobalErr != nil {
		return nil, e.unsettledGlobalErr
	}
	return e.fakeLedger.UnsettledGlobal(ctx, before, limit)
}

func (e *errLedger) NoteAttempt(ctx context.Context, id string, maxAttempts int) (string, error) {
	if e.noteAttemptErr != nil {
		return "", e.noteAttemptErr
	}
	return e.fakeLedger.NoteAttempt(ctx, id, maxAttempts)
}

func (e *errLedger) SetStatus(ctx context.Context, id, status, note string) (time.Time, error) {
	if e.setStatusErr != nil {
		return time.Time{}, e.setStatusErr
	}
	return e.fakeLedger.SetStatus(ctx, id, status, note)
}

func (e *errLedger) SaveBalance(ctx context.Context, userID string, remaining int64, asOf time.Time) error {
	if e.saveBalanceErr != nil {
		return e.saveBalanceErr
	}
	return e.fakeLedger.SaveBalance(ctx, userID, remaining, asOf)
}

type errMaintenance struct {
	fakeMaintenance
	countsErr   error
	instanceErr error
	accountsErr error
	deleteErr   error
}

func (e *errMaintenance) ChargeStatusCounts(ctx context.Context) (map[string]int64, error) {
	if e.countsErr != nil {
		return nil, e.countsErr
	}
	return e.fakeMaintenance.ChargeStatusCounts(ctx)
}

func (e *errMaintenance) InstanceUsed(ctx context.Context, day string) (int64, error) {
	if e.instanceErr != nil {
		return 0, e.instanceErr
	}
	return e.fakeMaintenance.InstanceUsed(ctx, day)
}

func (e *errMaintenance) DailyChargeReconciliation(ctx context.Context, day string) ([]AccountCharges, error) {
	if e.accountsErr != nil {
		return nil, e.accountsErr
	}
	return e.fakeMaintenance.DailyChargeReconciliation(ctx, day)
}

type pendingStoreFunc func(context.Context, time.Time, int) (int, error)

func (f pendingStoreFunc) SweepPendingCharges(ctx context.Context, before time.Time, limit int) (int, error) {
	return f(ctx, before, limit)
}

func TestMeterHelpersMetricsAndErrorPaths(t *testing.T) {
	t.Run("defaults metrics QueueStats and empty inFlight IDs", func(t *testing.T) {
		ledger := &fakeLedger{}
		meter, err := NewMeter(newTestClient(t, &fakeCaller{}), ledger, 2500, nil)
		if err != nil {
			t.Fatal(err)
		}
		if meter.MicroYuanPerPoint() != 2500 {
			t.Fatalf("MicroYuanPerPoint = %d, want 2500", meter.MicroYuanPerPoint())
		}
		reg := metrics.New(metrics.BuildInfo{})
		meter.SetMetrics(reg)
		if !meter.markInFlight("") || meter.isInFlight("") {
			t.Fatal("empty charge ID should bypass inFlight tracking")
		}
		meter.forgetInFlight("")
		meter.enqueue(job{charge: Charge{ID: "nc_q", UserID: "u1", Points: 1}, verify: true})
		cDepth, cCap, rDepth, rCap, inFlight := meter.QueueStats()
		if cDepth != 1 || cCap != chargeQueueSize || rDepth != 0 || rCap != refreshQueueSize || inFlight != 1 {
			t.Fatalf("QueueStats = (%d,%d,%d,%d,%d)", cDepth, cCap, rDepth, rCap, inFlight)
		}
	})

	t.Run("Record and Resume tolerate ledger errors", func(t *testing.T) {
		ledger := &errLedger{
			fakeLedger:   fakeLedger{reserveErr: errors.New("reserve failed")},
			unsettledErr: errors.New("unsettled failed"),
		}
		meter, err := NewMeter(newTestClient(t, &fakeCaller{}), ledger, 1000, slog.New(slog.NewTextHandler(io.Discard, nil)))
		if err != nil {
			t.Fatal(err)
		}
		meter.Record(t.Context(), "u1", "2026-12-01", 5000)
		meter.Resume(t.Context(), "u1")
		if len(meter.queue) != 0 {
			t.Fatalf("errors must not enqueue charges, got %d", len(meter.queue))
		}
	})

	t.Run("markRefresh prunes expired entries when map grows large", func(t *testing.T) {
		meter := newTestMeter(t, &fakeLedger{}, &fakeCaller{})
		old := time.Now().Add(-2 * refreshInterval)
		for i := 0; i <= 1024; i++ {
			meter.refreshAt[fmt.Sprintf("user_%d", i)] = old
		}
		if !meter.markRefresh("fresh_user", false) {
			t.Fatal("fresh user should be accepted")
		}
		if len(meter.refreshAt) != 1 {
			t.Fatalf("expected expired refreshAt entries to be pruned, remaining=%d", len(meter.refreshAt))
		}
	})

	t.Run("QueryBalance and saveBalance handle errors and empty userID", func(t *testing.T) {
		caller := &fakeCaller{replies: map[string]string{
			methodQuota: `{"code":"10000","quota_unit":"POINT","total":10,"used":2,"remaining":8}`,
		}}
		ledger := &errLedger{saveBalanceErr: errors.New("write failed")}
		meter, err := NewMeter(newTestClient(t, caller), ledger, 1000, slog.New(slog.NewTextHandler(io.Discard, nil)))
		if err != nil {
			t.Fatal(err)
		}
		if err := meter.QueryBalance(t.Context(), "u1"); err == nil || !strings.Contains(err.Error(), "保存余额副本失败") {
			t.Fatalf("QueryBalance() err = %v", err)
		}
		meter.saveBalance(t.Context(), "", 5, time.Now())
		meter.saveBalance(t.Context(), "u1", 5, time.Now())
	})

	t.Run("apply stops on SetStatus failure", func(t *testing.T) {
		ledger := &errLedger{setStatusErr: errors.New("status write failed")}
		meter, err := NewMeter(newTestClient(t, &fakeCaller{}), ledger, 1000, slog.New(slog.NewTextHandler(io.Discard, nil)))
		if err != nil {
			t.Fatal(err)
		}
		charge := Charge{ID: "nc_1", UserID: "u1", Points: 1, Status: StatusPending}
		meter.apply(t.Context(), charge, Consume{Status: ConsumeSucceeded, Remaining: 10, RemainingKnown: true}, nil, time.Now())
		meter.apply(t.Context(), charge, Consume{Status: ConsumeFailed}, nil, time.Now())
		meter.apply(t.Context(), charge, Consume{}, errors.New("timeout"), time.Now())
		if len(meter.refreshQueue) != 0 || len(ledger.balances) != 0 {
			t.Fatalf("SetStatus failure must not save balance or enqueue refresh: refresh=%d balances=%v", len(meter.refreshQueue), ledger.balances)
		}
	})
}

func TestSweepAndMaintenanceErrorPaths(t *testing.T) {
	discard := slog.New(slog.NewTextHandler(io.Discard, nil))

	t.Run("loops return immediately on nil dependencies", func(t *testing.T) {
		SweepLoop(t.Context(), nil, discard)
		ChargeSweepLoop(t.Context(), nil, discard)
		MaintenanceLoop(t.Context(), nil, nil, 1000, discard)
	})

	t.Run("SweepLoop runs once on canceled context", func(t *testing.T) {
		ctx, cancel := context.WithCancel(t.Context())
		cancel()
		var buf bytes.Buffer
		log := slog.New(slog.NewTextHandler(&buf, nil))

		ledger := &errLedger{fakeLedger: fakeLedger{unsettledGlobal: []Charge{{ID: "nc_1", Status: StatusPending}}}}
		meter, err := NewMeter(newTestClient(t, &fakeCaller{}), ledger, 1000, log)
		if err != nil {
			t.Fatal(err)
		}
		SweepLoop(ctx, meter, log)
		if !strings.Contains(buf.String(), "enqueued unsettled nowpay charges") {
			t.Fatalf("expected enqueue log, got %q", buf.String())
		}

		buf.Reset()
		ledger.unsettledGlobalErr = errors.New("sweep db down")
		SweepLoop(ctx, meter, log)
		if !strings.Contains(buf.String(), "sweep unsettled nowpay charges") {
			t.Fatalf("expected sweep error log, got %q", buf.String())
		}
	})

	t.Run("ChargeSweepLoop runs once for count and error", func(t *testing.T) {
		ctx, cancel := context.WithCancel(t.Context())
		cancel()
		var buf bytes.Buffer
		log := slog.New(slog.NewTextHandler(&buf, nil))

		ChargeSweepLoop(ctx, pendingStoreFunc(func(context.Context, time.Time, int) (int, error) {
			return 3, nil
		}), log)
		if !strings.Contains(buf.String(), "renewed the pending nowpay charges") {
			t.Fatalf("expected renewed log, got %q", buf.String())
		}

		buf.Reset()
		ChargeSweepLoop(ctx, pendingStoreFunc(func(context.Context, time.Time, int) (int, error) {
			return 0, errors.New("pending db down")
		}), log)
		if !strings.Contains(buf.String(), "sweep the pending nowpay charges") {
			t.Fatalf("expected pending error log, got %q", buf.String())
		}
	})

	t.Run("Sweep handles store errors NoteAttempt errors and full queue", func(t *testing.T) {
		ledger := &errLedger{unsettledGlobalErr: errors.New("query failed")}
		meter, _ := NewMeter(newTestClient(t, &fakeCaller{}), ledger, 1000, discard)
		if _, err := meter.Sweep(t.Context(), time.Now(), 10); err == nil {
			t.Fatal("Sweep must return UnsettledGlobal error")
		}

		ledger.unsettledGlobalErr = nil
		ledger.unsettledGlobal = []Charge{{ID: "nc_1", Status: StatusPending}, {ID: "nc_2", Status: StatusPending}}
		ledger.noteAttemptErr = errors.New("note failed")
		if count, err := meter.Sweep(t.Context(), time.Now(), 10); err != nil || count != 0 {
			t.Fatalf("NoteAttempt errors should skip charges: count=%d err=%v", count, err)
		}

		ledger.noteAttemptErr = nil
		for i := 0; i < cap(meter.queue); i++ {
			meter.queue <- job{}
		}
		if count, err := meter.Sweep(t.Context(), time.Now(), 10); err != nil || count != 0 {
			t.Fatalf("full queue should stop Sweep early: count=%d err=%v", count, err)
		}
		if len(ledger.attemptIDs) != 1 {
			t.Fatalf("full queue should stop after first failed enqueue, attempts=%v", ledger.attemptIDs)
		}
	})

	t.Run("MaintenanceLoop defaults nil location and logs helper errors", func(t *testing.T) {
		ctx, cancel := context.WithCancel(t.Context())
		cancel()
		store := &fakeMaintenance{counts: map[string]int64{}}
		MaintenanceLoop(ctx, store, nil, 1000, discard)
		if store.reconcileCalls != 1 {
			t.Fatalf("expected 1 reconcile call, got %d", store.reconcileCalls)
		}

		var buf bytes.Buffer
		log := slog.New(slog.NewTextHandler(&buf, nil))
		errStore := &errMaintenance{countsErr: errors.New("counts down")}
		reconcile(t.Context(), errStore, "2026-12-01", log)
		if !strings.Contains(buf.String(), "read the nowpay charge counts") {
			t.Fatalf("expected counts error log, got %q", buf.String())
		}

		buf.Reset()
		errStore.countsErr = nil
		errStore.instanceErr = errors.New("instance down")
		reconcile(t.Context(), errStore, "2026-12-01", log)
		if !strings.Contains(buf.String(), "read the instance cost") {
			t.Fatalf("expected instance error log, got %q", buf.String())
		}

		buf.Reset()
		errStore.accountsErr = errors.New("accounts down")
		reconcileAccounts(t.Context(), errStore, "2026-11-30", 1000, log)
		if !strings.Contains(buf.String(), "read the nowpay account charges") {
			t.Fatalf("expected account error log, got %q", buf.String())
		}

		buf.Reset()
		calls := 0
		deleted := deleteInBatches(t.Context(), log, "nowpay_charge", func(context.Context, int) (int64, error) {
			calls++
			if calls == 1 {
				return retentionBatch, nil
			}
			return 0, errors.New("delete failed")
		})
		if deleted != retentionBatch || !strings.Contains(buf.String(), "prune the nowpay rows") {
			t.Fatalf("deleteInBatches deleted=%d log=%q", deleted, buf.String())
		}
	})
}
