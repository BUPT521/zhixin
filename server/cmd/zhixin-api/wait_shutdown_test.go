package main

import (
	"context"
	"errors"
	"sync"
	"testing"
	"time"
)

// TestWaitShutdownReportsBackgroundFailureAndTimeout 核对停机等待的两条告警路径：
// server 的后台任务返回错误时只记日志，main 启动的辅助协程超过总时限时不再等待。
func TestWaitShutdownReportsBackgroundFailureAndTimeout(t *testing.T) {
	var auxWG sync.WaitGroup
	auxWG.Add(1)
	defer auxWG.Done()
	var called bool
	waitBG := func(context.Context) error {
		called = true
		return errors.New("background tasks stuck")
	}

	start := time.Now()
	waitShutdown(waitBG, &auxWG, 80*time.Millisecond, quietLog())
	elapsed := time.Since(start)
	if !called {
		t.Fatal("应等待 server 的后台任务")
	}
	if elapsed < 60*time.Millisecond {
		t.Fatalf("辅助协程没有退出时应等到时限，实际只等了 %v", elapsed)
	}
	if elapsed > 2*time.Second {
		t.Fatalf("等待时间不应超过总时限太多：%v", elapsed)
	}

	// 后台任务已经退出、辅助协程也已退出时立即返回。
	var done sync.WaitGroup
	start = time.Now()
	waitShutdown(func(context.Context) error { return nil }, &done, time.Second, quietLog())
	if elapsed = time.Since(start); elapsed > time.Second {
		t.Fatalf("都已经退出时不应等待：%v", elapsed)
	}
}
