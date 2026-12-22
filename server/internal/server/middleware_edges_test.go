package server

import (
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"golang.org/x/time/rate"

	"github.com/BUPT521/zhixin/server/internal/httpx"
)

// TestCloudOperationsReleaseCountsConcurrentWrites 核对按账号计数的释放：同账号
// 两次写入同时在途时清除被拒；两次都结束之后计数归零，清除可以进入。计数漏减
// 会让账号此后的清除一直被 409 挡住，所以这里不用单请求覆盖。
func TestCloudOperationsReleaseCountsConcurrentWrites(t *testing.T) {
	started := make(chan struct{}, 2)
	finish := make(chan struct{})
	handler := cloudOperations(true)(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodPost {
			started <- struct{}{}
			<-finish
		}
		w.WriteHeader(http.StatusNoContent)
	}))
	serve := newCloudOperationsServer(handler)

	done := make(chan int, 2)
	go func() { done <- serve(http.MethodPost, "/v2/sync/push", "user", true) }()
	<-started
	go func() { done <- serve(http.MethodPost, "/v2/sync/push", "user", true) }()
	<-started

	if status := serve(http.MethodDelete, "/v1/cloud", "user", true); status != http.StatusConflict {
		t.Fatalf("两次写入在途时清除应回 409，得到 %d", status)
	}
	close(finish)
	for range 2 {
		if status := <-done; status != http.StatusNoContent {
			t.Fatalf("并行写入应成功，得到 %d", status)
		}
	}
	// 计数已归零：清除不再被拒。
	if status := serve(http.MethodDelete, "/v1/cloud", "user", true); status != http.StatusNoContent {
		t.Fatalf("写入结束之后清除应放行，得到 %d", status)
	}
}

// TestUploadLimitPanicsWithoutPrincipal 守住中间件顺序：限流必须排在鉴权之后。
// 装配顺序写反时宁可 panic 被恢复成 500 并留下日志，也不能悄悄放过一次上传。
func TestUploadLimitPanicsWithoutPrincipal(t *testing.T) {
	limiter := httpx.New(rate.Limit(1), 1, time.Minute, 8)
	next := http.HandlerFunc(func(http.ResponseWriter, *http.Request) {
		t.Fatal("缺少鉴权时不应进入处理器")
	})
	req := httptest.NewRequest(http.MethodPost, "/v1/backups", nil)
	req.Pattern = "POST /v1/backups"
	defer func() {
		if recover() == nil {
			t.Fatal("上传限流在鉴权之前运行时应 panic")
		}
	}()
	uploadLimit(limiter)(next).ServeHTTP(httptest.NewRecorder(), req)
}

// TestUploadLimitSkipsNonUploadRoutes 核对限流只作用于写云端数据的路由：读接口
// 不消耗上传额度，未匹配路由直接放过。
func TestUploadLimitSkipsNonUploadRoutes(t *testing.T) {
	limiter := httpx.New(rate.Limit(0.0001), 1, time.Minute, 8)
	calls := 0
	next := http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		calls++
		w.WriteHeader(http.StatusOK)
	})
	serve := uploadLimit(limiter)(next)
	for _, pattern := range []string{"GET /v1/backups", "GET /v2/sync/pull", "GET /v1/me"} {
		req := httptest.NewRequest(http.MethodGet, "/x", nil)
		req.Pattern = pattern
		rec := httptest.NewRecorder()
		serve.ServeHTTP(rec, req)
		if rec.Code != http.StatusOK {
			t.Fatalf("%s 不应被上传限流拦下，得到 %d", pattern, rec.Code)
		}
	}
	if calls != 3 {
		t.Fatalf("读路由应直接进入处理器，实际 %d 次", calls)
	}
}
