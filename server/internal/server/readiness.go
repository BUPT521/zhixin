package server

import (
	"context"
	"sync"
	"time"
)

// 并发请求共享一次有期限的依赖检查。调用方可以先离开，不取消其他人等待的检查。
func cachedReadiness(service context.Context, check func(context.Context) error) func(context.Context) error {
	type result struct {
		probe   context.Context
		expires time.Time
		err     error
	}
	var mu sync.Mutex
	var current *result
	return func(ctx context.Context) error {
		if err := service.Err(); err != nil {
			return err
		}
		mu.Lock()
		r := current
		if r == nil || (!r.expires.IsZero() && !time.Now().Before(r.expires)) {
			probe, cancel := context.WithTimeout(service, 1500*time.Millisecond)
			r = &result{probe: probe}
			current = r
			go func() {
				defer cancel()
				var err error
				if check != nil {
					err = check(probe)
				}
				mu.Lock()
				defer mu.Unlock()
				// 依赖可能没有及时响应取消。已超时的探测不能靠迟到的成功改变缓存结论。
				if err == nil {
					err = probe.Err()
				}
				r.err = err
				r.expires = time.Now().Add(time.Second)
			}()
		}
		mu.Unlock()
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-r.probe.Done():
			mu.Lock()
			defer mu.Unlock()
			// 正常完成时先发布结果再取消探测。到期仍未发布时，直接报告超时。
			if r.expires.IsZero() {
				return r.probe.Err()
			}
			return r.err
		}
	}
}
