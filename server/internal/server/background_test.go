package server

import (
	"context"
	"errors"
	"sync"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"
)

func TestShutdownCanResumeAfterTimeout(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		var jobs sync.WaitGroup
		stopJobs := make(chan struct{})
		jobs.Go(func() { <-stopJobs })
		var waits atomic.Int32
		sent := make(chan struct{})
		wait := waitForShutdown(&jobs, func() {
			waits.Add(1)
			<-sent
		})

		expectTimeout := func() {
			t.Helper()
			ctx, cancel := context.WithTimeout(t.Context(), time.Second)
			defer cancel()
			if err := wait(ctx); !errors.Is(err, context.DeadlineExceeded) {
				t.Fatalf("wait returned %v before the server drained", err)
			}
		}
		expectTimeout()
		close(stopJobs)
		expectTimeout()
		expectTimeout()
		close(sent)
		if err := wait(t.Context()); err != nil || waits.Load() != 1 {
			t.Fatalf("shutdown error=%v, mail waiters=%d", err, waits.Load())
		}
	})
}
