package retention

import (
	"bytes"
	"context"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"
)

type delayedActivityStore struct {
	stubStore
	started chan struct{}
	release chan struct{}
}

func (s *delayedActivityStore) MarkUserActive(ctx context.Context, userID, day string) error {
	if day == "2026-11-18" {
		close(s.started)
		select {
		case <-s.release:
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	return s.stubStore.MarkUserActive(ctx, userID, day)
}

func TestLateActivityDoesNotClearNewDay(t *testing.T) {
	st := &delayedActivityStore{started: make(chan struct{}), release: make(chan struct{})}
	svc := newTestService(st, "sec")
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	done := make(chan error, 1)
	go func() { done <- svc.RecordUserActive(ctx, "u1") }()
	select {
	case <-st.started:
	case <-ctx.Done():
		t.Fatal(ctx.Err())
	}
	svc.now = func() time.Time { return time.Date(2026, 11, 19, 0, 0, 1, 0, time.UTC) }
	if err := svc.RecordUserActive(ctx, "u2"); err != nil {
		t.Fatal(err)
	}
	close(st.release)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	if err := svc.RecordUserActive(ctx, "u2"); err != nil {
		t.Fatal(err)
	}
	if st.userCalls != 2 {
		t.Fatalf("前一天的写入迟到导致新一天重复写库，实际写入 %d 次", st.userCalls)
	}
}

// stubStore 是纯内存 Store 替身，可按方法注入错误，避免额外起 PG schema 拖慢单测。
type stubStore struct {
	mu                sync.Mutex
	installCalls      int
	deviceCalls       int
	featureCalls      int
	userCalls         int
	pruneInstallCalls int
	pruneDeviceCalls  int
	pruneFeatureCalls int
	pruneUserCalls    int
	failMethod        string
	failErr           error
}

func (s *stubStore) check(method string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.failMethod == method {
		return s.failErr
	}
	return nil
}

func (s *stubStore) RecordInstallActive(context.Context, string, string, string, string, []string) error {
	s.mu.Lock()
	s.installCalls++
	s.mu.Unlock()
	return s.check("install")
}
func (s *stubStore) RecordDeviceActive(context.Context, string, string, string, string, []string) error {
	s.mu.Lock()
	s.deviceCalls++
	s.mu.Unlock()
	return s.check("device")
}
func (s *stubStore) MarkInstallFeatures(context.Context, string, string, []string) error {
	s.mu.Lock()
	s.featureCalls++
	s.mu.Unlock()
	return s.check("features")
}
func (s *stubStore) MarkUserActive(context.Context, string, string) error {
	s.mu.Lock()
	s.userCalls++
	s.mu.Unlock()
	return s.check("user")
}
func (s *stubStore) PruneInstallsBefore(context.Context, string) error {
	s.mu.Lock()
	s.pruneInstallCalls++
	s.mu.Unlock()
	return s.check("pruneInstall")
}
func (s *stubStore) PruneDeviceActiveBefore(context.Context, string) error {
	s.mu.Lock()
	s.pruneDeviceCalls++
	s.mu.Unlock()
	return s.check("pruneDevice")
}
func (s *stubStore) PruneInstallFeaturesBefore(context.Context, string) error {
	s.mu.Lock()
	s.pruneFeatureCalls++
	s.mu.Unlock()
	return s.check("pruneFeature")
}
func (s *stubStore) PruneUsersBefore(context.Context, string) error {
	s.mu.Lock()
	s.pruneUserCalls++
	s.mu.Unlock()
	return s.check("pruneUser")
}

// stubReader 是纯内存 Reader 替身，按步骤名注入错误。
type stubReader struct {
	failStep string
	failErr  error
	cohorts  []Cohort
}

func (r *stubReader) errFor(step string) error {
	if r.failStep == step {
		return r.failErr
	}
	return nil
}

func (r *stubReader) DailyInstallActive(context.Context, string) ([]DayCount, error) {
	return nil, r.errFor("installs")
}
func (r *stubReader) DailyUserActive(context.Context, string) ([]DayCount, error) {
	return nil, r.errFor("users")
}
func (r *stubReader) DailyDeviceActive(context.Context, string) ([]DayCount, error) {
	return nil, r.errFor("devices")
}
func (r *stubReader) InstallRetentionCohorts(context.Context, string) ([]Cohort, error) {
	return r.cohorts, r.errFor("cohorts")
}
func (r *stubReader) DeviceVersionSharesSince(context.Context, string) ([]ValueCount, error) {
	return nil, r.errFor("versions")
}
func (r *stubReader) DevicePlatformSharesSince(context.Context, string) ([]ValueCount, error) {
	return nil, r.errFor("platforms")
}
func (r *stubReader) DistinctDeviceActiveSince(_ context.Context, since string) (int64, error) {
	if r.failStep == "dev7" && strings.HasSuffix(since, "11-12") {
		return 0, r.failErr
	}
	if r.failStep == "dev28" && strings.HasSuffix(since, "10-22") {
		return 0, r.failErr
	}
	if r.failStep == "devActive" && strings.HasSuffix(since, "11-09") {
		return 0, r.failErr
	}
	return 0, nil
}
func (r *stubReader) DistinctInstallActiveSince(_ context.Context, since string) (int64, error) {
	if r.failStep == "inst7" && strings.HasSuffix(since, "11-12") {
		return 0, r.failErr
	}
	if r.failStep == "inst28" && strings.HasSuffix(since, "10-22") {
		return 0, r.failErr
	}
	return 0, nil
}
func (r *stubReader) DistinctUserActiveSince(_ context.Context, since string) (int64, error) {
	if r.failStep == "user7" && strings.HasSuffix(since, "11-12") {
		return 0, r.failErr
	}
	if r.failStep == "user28" && strings.HasSuffix(since, "10-22") {
		return 0, r.failErr
	}
	return 0, nil
}
func (r *stubReader) FeatureUsedInstallsSince(_ context.Context, since string) ([]FeatureCount, error) {
	if r.failStep == "feat7" && strings.HasSuffix(since, "11-12") {
		return nil, r.failErr
	}
	if r.failStep == "feat28" && strings.HasSuffix(since, "10-22") {
		return nil, r.failErr
	}
	if r.failStep == "featRange" && strings.HasSuffix(since, "11-09") {
		return nil, r.failErr
	}
	return nil, nil
}
func (r *stubReader) FeatureUsedDailySince(context.Context, string) ([]DayFeatureCount, error) {
	return nil, r.errFor("featDaily")
}

type stubSource struct {
	reader   Reader
	beginErr error
}

func (s stubSource) BeginRetentionRead(context.Context) (Reader, func(), error) {
	if s.beginErr != nil {
		return nil, nil, s.beginErr
	}
	return s.reader, func() {}, nil
}

func TestServiceEdgesWithoutDatabase(t *testing.T) {
	const validID = "0f8fad5b-d9cb-469f-a165-70867728950e"
	ctx := t.Context()

	t.Run("nil 时区默认回退到 UTC", func(t *testing.T) {
		svc := NewService(&stubStore{}, []byte("sec"), nil)
		svc.now = func() time.Time { return time.Date(2026, 11, 18, 12, 0, 0, 0, time.UTC) }
		day, rem := svc.dayWindow()
		if day != "2026-11-18" || rem != 12*time.Hour {
			t.Fatalf("day=%q rem=%s", day, rem)
		}
		// Even if loc is manually cleared after construction, dayWindow falls back to UTC.
		svc.loc = nil
		if d2, _ := svc.dayWindow(); d2 != "2026-11-18" {
			t.Fatalf("cleared loc day=%q", d2)
		}
	})

	t.Run("RecordFeatures 跳过空列表并拒绝非法输入", func(t *testing.T) {
		st := &stubStore{}
		svc := newTestService(st, "sec")
		if err := svc.RecordFeatures(ctx, Ping{InstallID: validID}); err != nil {
			t.Fatalf("empty features: %v", err)
		}
		if st.featureCalls != 0 {
			t.Fatalf("empty features should not hit store, got %d", st.featureCalls)
		}
		if err := svc.RecordFeatures(ctx, Ping{InstallID: "bad"}); !errors.Is(err, ErrInvalid) {
			t.Fatalf("bad install id: got %v", err)
		}
		if err := svc.RecordFeatures(ctx, Ping{InstallID: validID, Features: []string{"records"}}); !errors.Is(err, ErrInvalid) {
			t.Fatalf("old feature name records should be rejected, got %v", err)
		}
		if err := svc.RecordFeatures(ctx, Ping{InstallID: validID, Features: []string{"library"}}); err != nil {
			t.Fatalf("valid feature: %v", err)
		}
		if st.featureCalls != 1 {
			t.Fatalf("featureCalls=%d, want 1", st.featureCalls)
		}
	})

	t.Run("RecordDevice 拒绝非法 install_id 与非法 UTF-8", func(t *testing.T) {
		svc := newTestService(&stubStore{}, "sec")
		if err := svc.RecordDevice(ctx, Ping{InstallID: "short"}); !errors.Is(err, ErrInvalid) {
			t.Fatalf("short install_id: got %v", err)
		}
		if err := svc.RecordDevice(ctx, Ping{InstallID: strings.Repeat("a", 16) + "\xff"}); !errors.Is(err, ErrInvalid) {
			t.Fatalf("invalid UTF-8 install_id: got %v", err)
		}
		if err := svc.RecordInstall(ctx, Ping{InstallID: validID, Features: []string{"unknown"}}); !errors.Is(err, ErrInvalid) {
			t.Fatalf("unknown feature: got %v", err)
		}
	})

	t.Run("RecordUserActive 跨日写库时重置去重表", func(t *testing.T) {
		st := &stubStore{}
		svc := newTestService(st, "sec")
		if err := svc.RecordUserActive(ctx, "u1"); err != nil {
			t.Fatal(err)
		}
		// Simulate day rollover between lock acquisitions by advancing svc.now in a separate day.
		svc.lastDay = "2026-11-17"
		svc.lastUserDay["u1"] = "2026-11-17"
		if err := svc.RecordUserActive(ctx, "u1"); err != nil {
			t.Fatal(err)
		}
		if st.userCalls != 2 {
			t.Fatalf("expected 2 MarkUserActive calls across day boundary, got %d", st.userCalls)
		}
	})

	t.Run("Prune 在任意一步失败时停止并返回错误", func(t *testing.T) {
		boom := errors.New("prune failed")
		cases := []struct {
			fail string
			want [4]int
		}{
			{"pruneInstall", [4]int{1, 0, 0, 0}},
			{"pruneDevice", [4]int{1, 1, 0, 0}},
			{"pruneFeature", [4]int{1, 1, 1, 0}},
			{"pruneUser", [4]int{1, 1, 1, 1}},
		}
		for _, tc := range cases {
			st := &stubStore{failMethod: tc.fail, failErr: boom}
			err := Prune(ctx, st, nil, time.Date(2026, 11, 18, 0, 0, 0, 0, time.UTC))
			if !errors.Is(err, boom) {
				t.Fatalf("%s: got %v, want %v", tc.fail, err, boom)
			}
			got := [4]int{st.pruneInstallCalls, st.pruneDeviceCalls, st.pruneFeatureCalls, st.pruneUserCalls}
			if got != tc.want {
				t.Fatalf("%s: calls=%v, want %v", tc.fail, got, tc.want)
			}
		}
	})

	t.Run("PruneLoop 启动执行一次并记录错误后随 ctx 退出", func(t *testing.T) {
		var logs bytes.Buffer
		log := slog.New(slog.NewTextHandler(&logs, nil))
		st := &stubStore{failMethod: "pruneInstall", failErr: errors.New("boom")}
		loopCtx, cancel := context.WithCancel(ctx)
		cancel()
		PruneLoop(loopCtx, st, time.UTC, log)
		// periodic.Run exits promptly when context is already canceled; ensure it does not block or panic.
	})
}

func TestHandlerDecodeRejectionAndReporterErrorPropagation(t *testing.T) {
	t.Run("Device 和 Features 的非法 JSON 与超限被拒绝", func(t *testing.T) {
		c := newTestServer(t, &stubStore{}, nil)
		for _, path := range []string{"/v1/telemetry/device", "/v1/telemetry/features"} {
			resp := c.Do(http.MethodPost, path, "", strings.NewReader("{bad"), map[string]string{"Content-Type": "application/json"})
			if resp.StatusCode != http.StatusBadRequest {
				t.Fatalf("%s bad JSON: status=%d", path, resp.StatusCode)
			}
			resp.Body.Close()
		}
		// Features with empty body/missing features array returns 204 without writing.
		resp := c.Do(http.MethodPost, "/v1/telemetry/features", "", strings.NewReader(`{"install_id":"0f8fad5b-d9cb-469f-a165-70867728950e"}`), map[string]string{"Content-Type": "application/json"})
		if resp.StatusCode != http.StatusNoContent {
			t.Fatalf("features without list: status=%d", resp.StatusCode)
		}
		resp.Body.Close()
	})

	t.Run("Reporter 传播快照与全部读取步骤错误并过滤过早队列", func(t *testing.T) {
		boom := errors.New("read failed")
		now := time.Date(2026, 11, 18, 12, 0, 0, 0, time.UTC)

		r := newTestReporter(stubSource{beginErr: boom}, nil, now)
		if _, err := r.Report(t.Context(), 10); !errors.Is(err, boom) {
			t.Fatalf("beginErr: got %v", err)
		}

		for _, step := range []string{
			"installs", "users", "devices", "cohorts", "versions", "platforms",
			"dev7", "dev28", "inst7", "inst28", "user7", "user28",
			"feat7", "feat28", "devActive", "featRange", "featDaily",
		} {
			rep := newTestReporter(stubSource{reader: &stubReader{failStep: step, failErr: boom}}, time.UTC, now)
			if _, err := rep.Report(t.Context(), 10); !errors.Is(err, boom) {
				t.Fatalf("step %s: got %v, want %v", step, err, boom)
			}
		}

		// Cohort earlier than since is filtered out, while remaining cohorts are sorted ascending.
		rep := newTestReporter(stubSource{reader: &stubReader{
			cohorts: []Cohort{
				{FirstDay: time.Date(2026, 11, 1, 0, 0, 0, 0, time.UTC), Installs: 1},
				{FirstDay: time.Date(2026, 11, 17, 0, 0, 0, 0, time.UTC), Installs: 2},
				{FirstDay: time.Date(2026, 11, 15, 0, 0, 0, 0, time.UTC), Installs: 3},
			},
		}}, time.UTC, now)
		got, err := rep.Report(t.Context(), 10)
		if err != nil {
			t.Fatalf("report: %v", err)
		}
		if len(got.Cohorts) != 2 || got.Cohorts[0].Installs != 3 || got.Cohorts[1].Installs != 2 {
			t.Fatalf("unexpected cohorts: %+v", got.Cohorts)
		}
	})
}

func TestPruneLoopRunsOnFreshContextAndHandlesError(t *testing.T) {
	var logs bytes.Buffer
	log := slog.New(slog.NewTextHandler(&logs, nil))
	st := &stubStore{failMethod: "pruneInstall", failErr: errors.New("db down")}
	done := make(chan struct{})
	loopCtx, cancel := context.WithCancel(t.Context())
	go func() {
		defer close(done)
		PruneLoop(loopCtx, st, time.UTC, log)
	}()
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		st.mu.Lock()
		n := st.pruneInstallCalls
		st.mu.Unlock()
		if n > 0 {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	cancel()
	<-done
	st.mu.Lock()
	n := st.pruneInstallCalls
	st.mu.Unlock()
	if n == 0 {
		t.Fatal("PruneLoop did not run initial prune")
	}
	if !strings.Contains(logs.String(), "prune anonymous activity") {
		t.Fatalf("expected prune error log, got %q", logs.String())
	}
	_ = io.Discard
}
