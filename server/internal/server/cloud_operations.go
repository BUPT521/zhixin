package server

import (
	"context"
	"net/http"
	"sync"

	"github.com/BUPT521/zhixin/server/internal/admin"
	"github.com/BUPT521/zhixin/server/internal/api"
	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/httpx"
	"github.com/BUPT521/zhixin/server/internal/routepolicy"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

// cloudOps lets writes for an account coexist and gives bulk deletion exclusive
// access for the full request, including object storage operations.
//
// 会写设备名册的读接口也算在内：它们持有与写请求相同的计数，清除因此不能与
// 一次名册写入交错；清除已经进行时它们照常返回，只是让处理器跳过名册更新，
// 写入不会落在提交序列清空之后。
//
// 管理后台注销账号也走同一把互斥（exclusiveAccount）：那条路由带着目标账号的
// 编号而不带账号本人的令牌，中间件认不出它，但注销同样要按前缀删对象存储里的
// 字节，与推送并发时两边锁的顺序相反（推送先锁 sync_state 再插子行，注销先锁
// 账号行再级联删子行），会死锁；同时放行会让清理之后到达的写入留下孤儿字节。
//
// 互斥状态只保存在进程内存里，当前服务端按单实例部署；横向扩容前须改用数据库锁
// 或持久化清除标记，见 server/运维手册.md §4.21。
type cloudOps struct {
	requireVerified bool
	mu              sync.Mutex
	// 正数是并行的写与名册更新，-1 是独占的清除或注销。
	inflight map[string]int
}

func newCloudOperations(requireVerified bool) *cloudOps {
	return &cloudOps{requireVerified: requireVerified, inflight: map[string]int{}}
}

func (o *cloudOps) middleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		policy, write := routepolicy.CloudWritePolicy(r.Pattern)
		roster := routepolicy.WritesRoster(r.Pattern)
		if !write && !roster {
			next.ServeHTTP(w, r)
			return
		}
		principal := auth.MustPrincipal(r.Context())
		// 门槛覆盖全部云端写入，不只是按账号限流的上传：快照登记、命名版本
		// 与设备名册同样是账号的云端数据（ADR-0038、S11）。
		if roster && o.requireVerified && !principal.ContactVerified {
			next.ServeHTTP(w, r.WithContext(syncsvc.SuppressRosterWrite(r.Context())))
			return
		}
		if policy.RequireVerified && o.requireVerified && !principal.ContactVerified {
			httpx.WriteProblem(w, r, http.StatusForbidden, httpx.CodeContactUnverified, "verify one of your sign-in identities before writing cloud data")
			return
		}
		release, ok := o.enter(principal.UserID, policy.Exclusive)
		if !ok {
			if roster {
				// 清除正在进行：这一次读取不更新名册，结果照常返回。
				next.ServeHTTP(w, r.WithContext(syncsvc.SuppressRosterWrite(r.Context())))
				return
			}
			httpx.WriteProblem(w, r, http.StatusConflict, httpx.CodeConflict, "another cloud operation is in progress")
			return
		}
		defer release()
		next.ServeHTTP(w, r)
	})
}

// enter 记下一个在途操作。独占操作要求同账号当前没有别的写与名册更新，已经有
// 在途操作时返回 false；返回的 release 可以重复调用。
func (o *cloudOps) enter(userID string, exclusive bool) (func(), bool) {
	o.mu.Lock()
	defer o.mu.Unlock()
	count := o.inflight[userID]
	if count < 0 || (exclusive && count != 0) {
		return nil, false
	}
	if exclusive {
		o.inflight[userID] = -1
	} else {
		o.inflight[userID]++
	}
	return func() {
		o.mu.Lock()
		defer o.mu.Unlock()
		if exclusive || o.inflight[userID] <= 1 {
			delete(o.inflight, userID)
		} else {
			o.inflight[userID]--
		}
	}, true
}

// exclusiveAccount 包住管理后台的账号注销：整个清理期间独占这个账号的云端写入，
// 已经有写在途时返回 ErrAccountBusy，处理器据此回 409，管理员稍后重试。
func (o *cloudOps) exclusiveAccount(fn func(context.Context, string) error) func(context.Context, string) error {
	return func(ctx context.Context, userID string) error {
		release, ok := o.enter(userID, true)
		if !ok {
			return admin.ErrAccountBusy
		}
		defer release()
		return fn(ctx, userID)
	}
}

// cloudOperations 保留按账号互斥的中间件入口，装配处用 newCloudOperations 拿到
// 同一个对象，再把账号注销也挂上去。
func cloudOperations(requireVerified bool) api.MiddlewareFunc {
	return newCloudOperations(requireVerified).middleware
}
