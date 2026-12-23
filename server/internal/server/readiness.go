package server

import (
	"context"
	"sync"
	"time"
)

// Concurrent probes share one bounded dependency check, including failures.
func cachedReadiness(service context.Context, check func(context.Context) error) func(context.Context) error {
	type result struct {
		done    chan struct{}
		probe   context.Context
		expires time.Time
		err     error
	}
	var mu sync.Mutex
	var current *result
	return func(ctx context.Context) error {
		mu.Lock()
		r := current
		if r == nil || (!r.expires.IsZero() && !time.Now().Before(r.expires)) {
			probe, cancel := context.WithTimeout(service, 1500*time.Millisecond)
			r = &result{done: make(chan struct{}), probe: probe}
			current = r
			go func() {
				defer cancel()
				if check != nil {
					r.err = check(probe)
				}
				mu.Lock()
				r.expires = time.Now().Add(time.Second)
				close(r.done)
				mu.Unlock()
			}()
		}
		mu.Unlock()
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-r.done:
			return r.err
		case <-r.probe.Done():
			select {
			case <-r.done:
				return r.err
			default:
				return r.probe.Err()
			}
		}
	}
}
