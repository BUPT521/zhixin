package server

import (
	"context"
	"errors"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"
)

func TestReadinessRejectsLateSuccessUntilNextProbe(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		release := make(chan struct{})
		var calls atomic.Int32
		ready := cachedReadiness(t.Context(), func(context.Context) error {
			if calls.Add(1) == 1 {
				<-release
			}
			return nil
		})

		if err := ready(t.Context()); !errors.Is(err, context.DeadlineExceeded) {
			t.Fatalf("first caller got %v, want a dependency timeout", err)
		}
		close(release)
		synctest.Wait()
		if err := ready(t.Context()); !errors.Is(err, context.DeadlineExceeded) || calls.Load() != 1 {
			t.Fatalf("a late reply changed the cached failure: err=%v calls=%d", err, calls.Load())
		}
		time.Sleep(time.Second)
		if err := ready(t.Context()); err != nil || calls.Load() != 2 {
			t.Fatalf("fresh check failed: err=%v calls=%d", err, calls.Load())
		}
	})
}

func TestReadinessStopsServingCachedSuccessAtShutdown(t *testing.T) {
	service, stop := context.WithCancel(t.Context())
	ready := cachedReadiness(service, nil)
	if err := ready(t.Context()); err != nil {
		t.Fatal(err)
	}
	stop()
	if err := ready(t.Context()); !errors.Is(err, context.Canceled) {
		t.Fatalf("service stopped, cached health result returned %v", err)
	}
}

func TestReadinessCallerCanLeaveSharedProbe(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		started := make(chan struct{})
		release := make(chan struct{})
		var calls atomic.Int32
		ready := cachedReadiness(t.Context(), func(probe context.Context) error {
			if calls.Add(1) == 1 {
				close(started)
				<-release
			}
			return probe.Err()
		})
		caller, cancel := context.WithCancel(t.Context())
		result := make(chan error)
		go func() { result <- ready(caller) }()
		<-started
		cancel()
		if err := <-result; !errors.Is(err, context.Canceled) {
			t.Fatalf("caller got %v after cancel", err)
		}

		close(release)
		if err := ready(t.Context()); err != nil || calls.Load() != 1 {
			t.Fatalf("shared probe failed: err=%v calls=%d", err, calls.Load())
		}
	})
}
