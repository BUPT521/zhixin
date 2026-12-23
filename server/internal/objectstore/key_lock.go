package objectstore

import (
	"context"
	"sync"
)

// 单实例内，同一对象的预留、写入、回滚与对账不能交错。只为在途对象保留记录。
var activeKeys = struct {
	sync.Mutex
	held map[string]chan struct{}
}{held: make(map[string]chan struct{})}

func LockKey(ctx context.Context, key string) (func(), error) {
	for {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		activeKeys.Lock()
		done := activeKeys.held[key]
		if done == nil {
			done = make(chan struct{})
			activeKeys.held[key] = done
			activeKeys.Unlock()
			return func() {
				activeKeys.Lock()
				delete(activeKeys.held, key)
				close(done)
				activeKeys.Unlock()
			}, nil
		}
		activeKeys.Unlock()
		select {
		case <-done:
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
}
