package pg

import (
	"context"
	"errors"
	"sync"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/llmproxy"
)

const ledgerDay = "2026-12-26"

func ledgerStore(t *testing.T) *Store {
	t.Helper()
	s := newTestStore(t)
	for _, id := range []string{"u1", "u2"} {
		if err := createAccount(t.Context(), s, auth.User{ID: id, PasswordHash: "h"}, id+"@example.invalid"); err != nil {
			t.Fatal(err)
		}
	}
	enablePaidQuota(t, s)
	s.SetNowPay(&fakeRecorder{perPoint: 10000})
	s.SetQuotaLimits(10000, 0, 0) // 使用默认的固定积分单位。
	if err := s.SaveBalance(t.Context(), "u1", 100, time.Now()); err != nil {
		t.Fatal(err)
	}
	return s
}

func ledgerAttempt(task, step, id string) llmproxy.Accounting {
	return llmproxy.Accounting{TaskID: task, StepID: step, AttemptID: id, RequestHash: "hash", Model: "study",
		Purpose: "chat", ProviderID: id, Route: "upstream", AttemptNo: 1, PriceVersion: "v1", ProcurementVersion: "p1",
		ProviderReserved: 10000, ProviderActual: 9000, Outcome: "success", CostStatus: "reported", AllowPaid: true}
}

func ledgerSettle(t *testing.T, s *Store, a llmproxy.Accounting, reserved, actual int64) {
	t.Helper()
	result := llmproxy.SettleAttempt{Attempts: 1}
	if a.Outcome == "failed" {
		result.Failures = 1
	}
	if err := s.Settle(llmproxy.WithAccounting(t.Context(), a), "u1", ledgerDay, llmproxy.KindChat, "", reserved, actual, llmproxy.Usage{Input: 123, Output: 67}, result); err != nil {
		t.Fatal(err)
	}
}

func TestAccountingFallbackBilledOnce(t *testing.T) {
	s := ledgerStore(t)
	ctx := t.Context()
	s.SetProviderBudget(13000)
	primary := ledgerAttempt("task", "1", "A")
	primary.Outcome = "failed"
	primary.ProviderActual = 3000
	backup := ledgerAttempt("task", "1", "B")
	backup.Priority = 1
	backup.IsBackup = true
	backup.RouteWeight = 7
	backup.CacheSavedMicroYuan = 123
	backup.AttemptNo = 2
	reserve := func(a llmproxy.Accounting) error {
		_, err := s.Reserve(llmproxy.WithAccounting(ctx, a), "u1", ledgerDay, llmproxy.KindChat, "", 24000)
		return err
	}
	if err := reserve(primary); err != nil {
		t.Fatal(err)
	}
	if err := reserve(backup); !errors.Is(err, llmproxy.ErrTaskConflict) {
		t.Fatalf("concurrent task: %v", err)
	}
	ledgerSettle(t, s, primary, 24000, 0)
	if usage, err := s.AccountUsage(ctx, "u1", ledgerDay); err != nil || usage.ReservedPoints != 0 || usage.FreeRemaining != 1 || len(usage.Tasks) != 1 || usage.Tasks[0].Outcome != "failed" {
		t.Fatalf("discarded attempt: %+v %v", usage, err)
	}
	changed := backup
	changed.RequestHash = "different"
	if err := reserve(changed); !errors.Is(err, llmproxy.ErrTaskConflict) {
		t.Fatalf("changed request reused ID: %v", err)
	}
	denied := backup
	denied.ProviderReserved++
	if err := reserve(denied); !errors.Is(err, llmproxy.ErrQuotaExceeded) {
		t.Fatalf("provider cap: %v", err)
	}
	if err := reserve(backup); err != nil {
		t.Fatal(err)
	}
	backup.RouteWeight = 8 // 结算期间变更权重，不得覆盖选中时的值。
	ledgerSettle(t, s, backup, 24000, 24000)
	ledgerSettle(t, s, backup, 24000, 24000)
	if err := reserve(ledgerAttempt("task", "2", "C")); !errors.Is(err, llmproxy.ErrTaskConflict) {
		t.Fatalf("changed step after final: %v", err)
	}
	usage, err := s.AccountUsageForTask(ctx, "u1", "2026-12-27", "task")
	if err != nil || len(usage.Tasks) != 1 {
		t.Fatalf("cross-day receipt: %+v %v", usage, err)
	}
	r := usage.Tasks[0]
	if r.Points != 2.4 || r.FreePoints != 1 || r.PaidPoints != 1.4 || r.Outcome != "success" || r.SettledAt == nil || r.IsKey || r.DurationMS < 0 {
		t.Fatalf("task receipt %+v", r)
	}
	usage, err = s.AccountUsage(ctx, "u1", ledgerDay)
	if err != nil || usage.FreeRemaining != 0 || usage.PaidUsedPoints != 1.4 || usage.ReservedPoints != 0 {
		t.Fatalf("account usage %+v %v", usage, err)
	}
	var weight, saved int64
	if err = s.pool.QueryRow(ctx, `SELECT route_weight,cache_saved_micro_yuan FROM llm_attempt WHERE attempt_id='B'`).Scan(&weight, &saved); err != nil || weight != 7 || saved != 123 {
		t.Fatalf("route snapshot or cache saving lost: weight=%d saving=%d err=%v", weight, saved, err)
	}
	var rows, billed, procurement int64
	if err = s.pool.QueryRow(ctx, "SELECT count(*),sum(billed_units),sum(provider_actual) FROM llm_attempt").Scan(&rows, &billed, &procurement); err != nil || rows != 2 || billed != 24000 || procurement != 12000 {
		t.Fatalf("attempts=%d points=%d provider=%d err=%v", rows, billed, procurement, err)
	}
	if used, err := s.InstanceUsed(ctx, ledgerDay); err != nil || used != 12000 {
		t.Fatalf("procurement: %d %v", used, err)
	}
	if err = s.DeleteUser(ctx, "u1"); err != nil {
		t.Fatal(err)
	}
	if err = s.pool.QueryRow(ctx, "SELECT count(*) FROM llm_attempt WHERE user_id IS NULL").Scan(&rows); err != nil || rows != 2 {
		t.Fatalf("anonymous attempts=%d err=%v", rows, err)
	}
	var anonymousTasks, anonymousSteps, identifiers int64
	err = s.pool.QueryRow(ctx, `SELECT count(distinct task_id), count(distinct step_id),
        count(*) FILTER (WHERE task_id='task' OR step_id='1' OR request_hash<>'' OR api_key_id<>'')
        FROM llm_attempt`).Scan(&anonymousTasks, &anonymousSteps, &identifiers)
	if err != nil || anonymousTasks != 1 || anonymousSteps != 1 || identifiers != 0 {
		t.Fatalf("deleted account lost task grouping or leaked identifiers: tasks=%d steps=%d identifiers=%d err=%v", anonymousTasks, anonymousSteps, identifiers, err)
	}
	stats, err := s.ModelStatistics(ctx, llmproxy.ReportFilter{From: ledgerDay, To: ledgerDay})
	if err != nil {
		t.Fatal(err)
	}
	tasks, _ := stats["tasks"].(map[string]any)
	cost, _ := stats["procurement"].(map[string]any)
	points, _ := stats["points"].(map[string]any)
	if tasks["total"] != float64(1) || tasks["rescued"] != float64(1) || cost["total"] != float64(12000) || cost["standby"] != float64(9000) || points["total"] != 2.4 {
		t.Fatalf("anonymized report lost fallback or double counted: tasks=%+v procurement=%+v points=%+v", tasks, cost, points)
	}
}

func TestAccountingSpendingControls(t *testing.T) {
	s := ledgerStore(t)
	ctx := t.Context()
	p, err := s.SpendingPolicy(ctx, "u1")
	if err != nil || p.Mode != "ask" || p.KeyLimits == nil || p.BackgroundPaid {
		t.Fatalf("default: %+v %v", p, err)
	}
	check := func(a llmproxy.Accounting, key string, want int64, reason llmproxy.QuotaReason) {
		t.Helper()
		got, err := s.Reserve(llmproxy.WithAccounting(ctx, a), "u1", ledgerDay, llmproxy.KindChat, key, want)
		if reason == "" {
			if err != nil || got != want {
				t.Fatalf("reserve=%d %v", got, err)
			}
			return
		}
		var qe *llmproxy.QuotaExceededError
		if !errors.As(err, &qe) || qe.Reason != reason {
			t.Fatalf("want %s got %v", reason, err)
		}
	}
	a := ledgerAttempt("first", "1", "a")
	a.MaxPoints = 1
	check(a, "", 10001, llmproxy.QuotaReasonConsent)
	a.MaxPoints = 0
	a.AllowPaid = false
	check(a, "", 10001, llmproxy.QuotaReasonConsent)
	a.Background = true
	a.AllowPaid = true
	check(a, "", 10001, llmproxy.QuotaReasonPolicy)
	p.Mode = "never"
	p.ForegroundReserve = 1
	p.DailyPaidLimit = 2
	if err = s.SaveSpendingPolicy(ctx, "u1", p); err != nil {
		t.Fatal(err)
	}
	check(a, "", 1, llmproxy.QuotaReasonPolicy)
	a.Background = false
	check(a, "", 10001, llmproxy.QuotaReasonPolicy)
	check(a, "", 10000, "")
	ledgerSettle(t, s, a, 10000, 15000)
	if used, err := s.Used(ctx, "u1", ledgerDay, ""); err != nil || used != 10000 {
		t.Fatalf("overestimate leaked into paid balance: %d %v", used, err)
	}
	if _, err = s.pool.Exec(ctx, `INSERT INTO api_key (id, user_id, key_hash, prefix) VALUES ('mine','u1','h1','p1'), ('theirs','u2','h2','p2')`); err != nil {
		t.Fatal(err)
	}
	p.Mode = "auto"
	p.BackgroundPaid = true
	p.KeyLimits = map[string]int64{"theirs": 1}
	if err = s.SaveSpendingPolicy(ctx, "u1", p); !errors.Is(err, llmproxy.ErrInvalidPolicy) {
		t.Fatalf("foreign key: %v", err)
	}
	p.KeyLimits = map[string]int64{"mine": 1}
	if err = s.SaveSpendingPolicy(ctx, "u1", p); err != nil {
		t.Fatal(err)
	}
	if saved, err := s.SpendingPolicy(ctx, "u1"); err != nil || saved.KeyLimits["mine"] != 1 || !saved.BackgroundPaid {
		t.Fatalf("saved: %+v %v", saved, err)
	}
	b := ledgerAttempt("second", "1", "b")
	check(b, "mine", 10001, llmproxy.QuotaReasonPolicy)
	check(b, "mine", 10000, "")
	c := ledgerAttempt("third", "1", "c")
	check(c, "mine", 1, llmproxy.QuotaReasonPolicy)
	c.Background = true
	check(c, "", 10001, llmproxy.QuotaReasonPolicy)
	c.MaxPoints = 1
	check(c, "", 10000, "")
	ledgerSettle(t, s, c, 10000, 15000)
	if used, err := s.Used(ctx, "u1", ledgerDay, ""); err != nil || used != 20000 {
		t.Fatalf("daily ceiling: %d %v", used, err)
	}
	if _, err := s.pool.Exec(ctx, `UPDATE api_key SET revoked_at=now() WHERE id='mine'`); err != nil {
		t.Fatal(err)
	}
	saved, err := s.SpendingPolicy(ctx, "u1")
	if err != nil || len(saved.KeyLimits) != 0 {
		t.Fatalf("retired key still blocking updates: %+v %v", saved, err)
	}
	if err := s.SaveSpendingPolicy(ctx, "u1", saved); err != nil {
		t.Fatal(err)
	}
	s.SetQuotaLimits(0, 0, 10000)
	if usage, err := s.AccountUsage(ctx, "u2", ledgerDay); err != nil || !usage.FreeUnlimited {
		t.Fatalf("unlimited daily allowance: %+v %v", usage, err)
	}
}

func TestAccountingConcurrentReplayAndCompensation(t *testing.T) {
	s := ledgerStore(t)
	ctx := t.Context()
	a := ledgerAttempt("first", "1", "a")
	b := ledgerAttempt("first", "1", "b")
	var wg sync.WaitGroup
	errs := make([]error, 2)
	for i, candidate := range []llmproxy.Accounting{a, b} {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, errs[i] = s.Reserve(llmproxy.WithAccounting(ctx, candidate), "u1", ledgerDay, llmproxy.KindChat, "", 500)
		}()
	}
	wg.Wait()
	if errs[0] != nil {
		errs[0], errs[1] = errs[1], errs[0]
		a = b
	}
	if errs[0] != nil || !errors.Is(errs[1], llmproxy.ErrTaskConflict) {
		t.Fatalf("expected exactly one reservation: %v", errs)
	}
	canceled, cancel := context.WithCancel(llmproxy.WithAccounting(ctx, a))
	cancel()
	if err := s.Settle(canceled, "u1", ledgerDay, llmproxy.KindChat, "", 500, 350, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err == nil {
		t.Fatal("canceled transaction succeeded")
	}
	usage, err := s.AccountUsage(ctx, "u1", ledgerDay)
	if err != nil || usage.FreeRemaining != 1 || usage.ReservedPoints != 0 || len(usage.Tasks) != 1 || usage.Tasks[0].Outcome != "failed" {
		t.Fatalf("compensation %+v %v", usage, err)
	}
	if got, err := s.InstanceUsed(ctx, ledgerDay); err != nil || got != 9000 {
		t.Fatalf("provider spend lost: %d %v", got, err)
	}
}

func TestAccountingTaskLimitAcrossStepsAndPolicyChange(t *testing.T) {
	s := ledgerStore(t)
	ctx := t.Context()
	paid := &fakeRecorder{perPoint: 10000}
	s.SetNowPay(paid)
	a := ledgerAttempt("index", "1", "batch1")
	a.AllowPaid = false
	a.MaxPoints = 2
	b := a
	b.StepID, b.AttemptID = "2", "batch2"
	reserve := func(a llmproxy.Accounting, units int64) error {
		_, err := s.Reserve(llmproxy.WithAccounting(ctx, a), "u1", ledgerDay, llmproxy.KindEmbedding, "", units)
		return err
	}
	settle := func(a llmproxy.Accounting, units int64) {
		t.Helper()
		if err := s.Settle(llmproxy.WithAccounting(ctx, a), "u1", ledgerDay, llmproxy.KindEmbedding, "", units, units, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
			t.Fatal(err)
		}
	}
	if err := s.SaveSpendingPolicy(ctx, "u1", llmproxy.SpendingPolicy{Mode: "auto"}); err != nil {
		t.Fatal(err)
	}
	if err := reserve(a, 12500); err != nil {
		t.Fatal(err)
	}
	if err := reserve(b, 7501); !errors.Is(err, llmproxy.ErrQuotaExceeded) {
		t.Fatalf("task reservation exceeded by concurrent batch: %v", err)
	}
	settle(a, 12500)
	if err := reserve(b, 7501); !errors.Is(err, llmproxy.ErrQuotaExceeded) {
		t.Fatalf("task limit exceeded by later batch: %v", err)
	}
	if err := reserve(b, 7500); err != nil {
		t.Fatal(err)
	}
	if err := s.SaveSpendingPolicy(ctx, "u1", llmproxy.SpendingPolicy{Mode: "never"}); err != nil {
		t.Fatal(err)
	}
	settle(b, 7500)
	usage, err := s.AccountUsage(ctx, "u1", ledgerDay)
	if err != nil || usage.PaidUsedPoints != 1 || len(usage.Tasks) != 1 || usage.Tasks[0].PaidPoints != 1 || usage.Tasks[0].FreePoints != 1 {
		t.Fatalf("changed policy modified reserved split: %+v %v", usage, err)
	}
	if len(paid.charged) == 0 || paid.charged[len(paid.charged)-1] != 10000 {
		t.Fatalf("outstanding charge lost: %v", paid.charged)
	}
	if err := reserve(ledgerAttempt("new", "1", "batch3"), 1); !errors.Is(err, llmproxy.ErrQuotaExceeded) {
		t.Fatalf("new policy ignored: %v", err)
	}
}

func TestAccountingFreeReservationSurvivesReverseSettlement(t *testing.T) {
	s := ledgerStore(t)
	ctx := t.Context()
	free := ledgerAttempt("free", "1", "first")
	free.AllowPaid = false
	paid := ledgerAttempt("paid", "1", "second")
	for _, a := range []llmproxy.Accounting{free, paid} {
		if _, err := s.Reserve(llmproxy.WithAccounting(ctx, a), "u1", ledgerDay, llmproxy.KindChat, "", 10000); err != nil {
			t.Fatal(err)
		}
	}
	ledgerSettle(t, s, paid, 10000, 9000)
	ledgerSettle(t, s, free, 10000, 7500)
	usage, err := s.AccountUsage(ctx, "u1", ledgerDay)
	if err != nil || usage.PaidUsedPoints != 0.65 || len(usage.Tasks) != 2 {
		t.Fatalf("account usage: %+v %v", usage, err)
	}
	for _, task := range usage.Tasks {
		if (task.TaskID == "free" && task.PaidPoints != 0) || (task.TaskID == "paid" && task.PaidPoints != 0.65) {
			t.Fatalf("unauthorized paid amount after out-of-order settlement: %+v", usage)
		}
	}
}

func TestAccountingLimitChangeDoesNotReprice(t *testing.T) {
	for _, change := range []string{"reserved", "settled"} {
		t.Run(change, func(t *testing.T) {
			s := ledgerStore(t)
			ctx := t.Context()
			paid := &fakeRecorder{perPoint: 10000}
			s.SetNowPay(paid)
			if err := s.SaveSpendingPolicy(ctx, "u1", llmproxy.SpendingPolicy{Mode: "never", DailyPaidLimit: 1}); err != nil {
				t.Fatal(err)
			}
			limit := int64(40)
			if err := s.SetQuotaOverride(ctx, "u1", &limit, ""); err != nil {
				t.Fatal(err)
			}
			a := ledgerAttempt("original", "1", "original")
			a.AllowPaid = false
			if _, err := s.Reserve(llmproxy.WithAccounting(ctx, a), "u1", ledgerDay, llmproxy.KindChat, "", 20000); err != nil {
				t.Fatal(err)
			}
			if change == "settled" {
				ledgerSettle(t, s, a, 20000, 20000)
			}
			if err := s.ClearQuotaOverride(ctx, "u1"); err != nil {
				t.Fatal(err)
			}
			for _, day := range []string{ledgerDay, "2026-12-27"} {
				points, err := s.Points(ctx, "u1", day)
				if err != nil || !points.RemainingKnown || points.Remaining != 100 {
					t.Fatalf("free request held purchased points on %s: %+v %v", day, points, err)
				}
			}
			if change == "reserved" {
				ledgerSettle(t, s, a, 20000, 20000)
			}
			usage, err := s.AccountUsage(ctx, "u1", ledgerDay)
			if err != nil || usage.FreeRemaining != 0 || usage.PaidUsedPoints != 0 || len(usage.Tasks) != 1 || usage.Tasks[0].FreePoints != 2 || len(paid.charged) != 0 {
				t.Errorf("lowered limit repriced a free task: %+v calls=%v err=%v", usage, paid.charged, err)
			}
			newTask := ledgerAttempt("new", "1", "new")
			if _, err = s.Reserve(llmproxy.WithAccounting(ctx, newTask), "u1", ledgerDay, llmproxy.KindChat, "", 1); !errors.Is(err, llmproxy.ErrQuotaExceeded) {
				t.Fatalf("new request ignored lower limit: %v", err)
			}
			key := ledgerAttempt("key", "1", "key")
			keyCtx := llmproxy.WithAccounting(ctx, key)
			if _, err = s.Reserve(keyCtx, "u1", ledgerDay, llmproxy.KindChat, "mine", 10000); err != nil {
				t.Fatalf("paid limit consumed retroactively: %v", err)
			}
			for _, day := range []string{ledgerDay, "2026-12-27"} {
				points, err := s.Points(ctx, "u1", day)
				if err != nil || !points.RemainingKnown || points.Remaining != 99 {
					t.Fatalf("key reservation must hold exactly one point on %s: %+v %v", day, points, err)
				}
			}
			if err = s.Settle(keyCtx, "u1", ledgerDay, llmproxy.KindChat, "mine", 10000, 10000, llmproxy.Usage{}, llmproxy.SettleAttempt{Attempts: 1}); err != nil {
				t.Fatal(err)
			}
			if len(paid.charged) != 1 || paid.charged[0] != 10000 {
				t.Fatalf("key followed by an extra charge: %v", paid.charged)
			}
			rows, err := s.DailyChargeReconciliation(ctx, ledgerDay)
			if err != nil || len(rows) != 1 || rows[0].ChargeableMicroYuan != 10000 {
				t.Fatalf("reconciliation: %+v %v", rows, err)
			}
		})
	}
}

func TestAccountingRaisedLimitAppliesOnlyToFollowingCalls(t *testing.T) {
	s := ledgerStore(t)
	ctx := t.Context()
	first := ledgerAttempt("first", "1", "first")
	if _, err := s.Reserve(llmproxy.WithAccounting(ctx, first), "u1", ledgerDay, llmproxy.KindChat, "", 20000); err != nil {
		t.Fatal(err)
	}
	ledgerSettle(t, s, first, 20000, 20000)
	limit := int64(2)
	if err := s.SetQuotaOverride(ctx, "u1", &limit, ""); err != nil {
		t.Fatal(err)
	}
	usage, err := s.AccountUsage(ctx, "u1", ledgerDay)
	if err != nil || usage.PaidUsedPoints != 1 || usage.FreeRemaining != 1 {
		t.Fatalf("old charge disappeared: %+v %v", usage, err)
	}
	points, err := s.Points(ctx, "u1", "2026-12-27")
	if err != nil || !points.RemainingKnown || points.Remaining != 99 {
		t.Fatalf("old charge no longer held after increase: %+v %v", points, err)
	}
	second := ledgerAttempt("second", "1", "second")
	second.AllowPaid = false
	if _, err = s.Reserve(llmproxy.WithAccounting(ctx, second), "u1", ledgerDay, llmproxy.KindChat, "", 10000); err != nil {
		t.Fatal(err)
	}
	ledgerSettle(t, s, second, 10000, 10000)
	usage, err = s.AccountUsage(ctx, "u1", ledgerDay)
	if err != nil || usage.PaidUsedPoints != 1 || usage.FreeRemaining != 0 || len(usage.Tasks) != 2 {
		t.Fatalf("new allowance: %+v %v", usage, err)
	}
	for _, task := range usage.Tasks {
		if (task.TaskID == "first" && task.PaidPoints != 1) || (task.TaskID == "second" && task.PaidPoints != 0) {
			t.Fatalf("changed receipt: %+v", task)
		}
	}
}

func TestAccountingStaleAndDeletedTask(t *testing.T) {
	s := ledgerStore(t)
	ctx := t.Context()
	a := ledgerAttempt("stale", "1", "a")
	if _, err := s.pool.Exec(ctx, `INSERT INTO llm_task(user_id,api_key_id,task_id,purpose,model,day,price_version)
		VALUES ('u1','','stale','chat','study',$1::text::date,'v1')`, ledgerDay); err != nil {
		t.Fatal(err)
	}
	if _, err := s.Reserve(llmproxy.WithAccounting(ctx, a), "u1", ledgerDay, llmproxy.KindChat, "", 500); err != nil {
		t.Fatal(err)
	}
	cutoff := time.Date(2026, 12, 27, 0, 0, 0, 0, time.UTC)
	if n, err := s.ClearReservationsBefore(ctx, cutoff); err != nil || n != 1 {
		t.Fatalf("stale reservations: %d %v", n, err)
	}
	ledgerSettle(t, s, a, 500, 500)
	usage, err := s.AccountUsage(ctx, "u1", ledgerDay)
	if err != nil || usage.ReservedPoints != 0 || usage.FreeRemaining != 1 || len(usage.Tasks) != 1 || usage.Tasks[0].Outcome != "interrupted" {
		t.Fatalf("interrupted task: %+v %v", usage, err)
	}
	if err := s.DeleteUser(ctx, "u1"); err != nil {
		t.Fatal(err)
	}
	var tasks, linked, anonymous int64
	if err := s.pool.QueryRow(ctx, `SELECT (SELECT count(*) FROM llm_task), count(user_id), count(*) FROM llm_attempt`).Scan(&tasks, &linked, &anonymous); err != nil || tasks != 0 || linked != 0 || anonymous != 1 {
		t.Fatalf("tasks=%d linked=%d anonymous=%d err=%v", tasks, linked, anonymous, err)
	}
}

func TestAccountingTaskTariffSnapshot(t *testing.T) {
	s := ledgerStore(t)
	ctx := t.Context()
	const tomorrow = "2026-12-27"
	original, day, peak, err := s.TaskTariff(ctx, "u1", "", "a", "study", "chat", ledgerDay, true)
	if err != nil || day != ledgerDay || !peak || original.Version == "" {
		t.Fatalf("first task: tariff=%+v day=%s peak=%v err=%v", original, day, peak, err)
	}
	next := original
	next.InputPoints += 100
	next.CachedInputPoints += 1
	next.PeakMultiplier = 3
	next.PdfPagePoints = 1.25
	published, err := s.PublishTariff(ctx, next)
	if err != nil || published.Version == original.Version {
		t.Fatalf("new tariff: %+v %v", published, err)
	}
	if _, err := s.PublishTariff(ctx, next); !errors.Is(err, llmproxy.ErrTaskConflict) {
		t.Fatalf("stale publication accepted: %v", err)
	}
	found, day, foundPeak, err := s.TaskTariff(ctx, "u1", "", "a", "study", "chat", tomorrow, false)
	if err != nil || day != ledgerDay || !foundPeak || found.Version != original.Version || found.InputPoints != original.InputPoints || found.CachedInputPoints != original.CachedInputPoints || found.PeakMultiplier != original.PeakMultiplier || found.PdfPagePoints != original.PdfPagePoints {
		t.Fatalf("overnight retry lost original tariff: %+v day=%s peak=%v err=%v", found, day, foundPeak, err)
	}
	for _, mismatch := range []struct{ model, purpose string }{{"study", "grade"}, {"other", "chat"}} {
		if _, _, _, err := s.TaskTariff(ctx, "u1", "", "a", mismatch.model, mismatch.purpose, tomorrow, false); !errors.Is(err, llmproxy.ErrTaskConflict) {
			t.Fatalf("reused task with %+v: %v", mismatch, err)
		}
	}
	for _, fresh := range []struct{ user, key, task string }{{"u1", "", "b"}, {"u2", "", "a"}, {"u1", "key1", "a"}} {
		got, day, gotPeak, err := s.TaskTariff(ctx, fresh.user, fresh.key, fresh.task, "study", "chat", tomorrow, false)
		if err != nil || day != tomorrow || gotPeak || got.Version != published.Version || got.InputPoints != next.InputPoints || got.CachedInputPoints != next.CachedInputPoints || got.PeakMultiplier != next.PeakMultiplier || got.PdfPagePoints != next.PdfPagePoints {
			t.Fatalf("fresh task %+v did not get current tariff: %+v day=%s peak=%v err=%v", fresh, got, day, gotPeak, err)
		}
	}
	if _, err := s.pool.Exec(ctx, `UPDATE llm_task SET created_at=now()-interval '25 hours' WHERE user_id='u1' AND api_key_id='' AND task_id='a'`); err != nil {
		t.Fatal(err)
	}
	if _, _, _, err := s.TaskTariff(ctx, "u1", "", "a", "study", "chat", tomorrow, false); !errors.Is(err, llmproxy.ErrTaskConflict) {
		t.Fatalf("expired task could replay the old tariff: %v", err)
	}
}
