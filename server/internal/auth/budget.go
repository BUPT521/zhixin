package auth

import (
	"context"
	"errors"
	"time"
)

var errPasswordBusy = errors.New("auth: password verification busy")

const passwordQueueTimeout = 2 * time.Second

// passwordMemoryMiB 是一次 Argon2 哈希占用的内存，按 MiB 向上取整，由 password.go
// 的 argonMemoryKiB 换算；并发数由内存预算除以它得到，单次占用因此只在一处声明。
const passwordMemoryMiB = (argonMemoryKiB + 1023) / 1024

// PasswordBudget 限制同时进行的 Argon2 计算数。
//
// 每次哈希占用的内存由哈希参数换算出整 MiB 数，若不加限制，一批并发登录就能把
// 实例的内存占满，注册、登录、重设密码与删号都会被拖垮。容量由内存预算除以单次
// 占用算出，至少为 1，否则预算配得比单次占用还小时所有密码操作都会永远排队。
type PasswordBudget struct {
	slots   chan struct{}
	waiters chan struct{}
}

// NewPasswordBudget 按内存预算（MiB）建预算器。
func NewPasswordBudget(mib int) *PasswordBudget {
	n := mib / passwordMemoryMiB
	if n < 1 {
		n = 1
	}
	return &PasswordBudget{slots: make(chan struct{}, n), waiters: make(chan struct{}, 2*n)}
}

// Capacity 报告并发上限，供装配检查与测试核对。
func (b *PasswordBudget) Capacity() int { return cap(b.slots) }

// Acquire 取一个名额；ctx 先结束时返回 ctx.Err()，调用方此时不应再计算哈希。
// 预算器为零值时直接放行，未配置预算的装配与单元测试因此不用额外分支。
func (b *PasswordBudget) Acquire(ctx context.Context) error {
	if b == nil {
		return nil
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	select {
	case b.slots <- struct{}{}:
		return nil
	default:
	}
	// 最多等待两批计算，避免请求协程及其请求体无限积压。
	select {
	case b.waiters <- struct{}{}:
		defer func() { <-b.waiters }()
	default:
		return errPasswordBusy
	}
	timer := time.NewTimer(passwordQueueTimeout)
	defer timer.Stop()
	select {
	case b.slots <- struct{}{}:
		if err := ctx.Err(); err != nil {
			b.Release()
			return err
		}
		return nil
	case <-timer.C:
		return errPasswordBusy
	case <-ctx.Done():
		return ctx.Err()
	}
}

// Release 归还名额，只能与成功的 Acquire 配对。
func (b *PasswordBudget) Release() {
	if b == nil {
		return
	}
	<-b.slots
}
