package main

import (
	"context"
	"io"
	"net"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/metrics"
)

// freeAddr 返回一个刚释放的回环地址，供内部监听端口使用。
func freeAddr(t *testing.T) string {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("找空闲端口：%v", err)
	}
	addr := ln.Addr().String()
	if err := ln.Close(); err != nil {
		t.Fatalf("释放端口：%v", err)
	}
	return addr
}

// getStatus 请求内部端口并返回状态码。
func getStatus(t *testing.T, url string) int {
	t.Helper()
	client := &http.Client{Timeout: 2 * time.Second}
	resp, err := client.Get(url)
	if err != nil {
		t.Fatalf("请求 %s：%v", url, err)
	}
	defer func() { _ = resp.Body.Close() }()
	_, _ = io.Copy(io.Discard, resp.Body)
	return resp.StatusCode
}

// TestStartInternalServersSkipsSetupAndEmptyConfig 核对后台装配模式与没配端口时
// 不启动内部监听。
func TestStartInternalServersSkipsSetupAndEmptyConfig(t *testing.T) {
	servers, err := startInternalServers(config.Config{MetricsAddr: ":9091"}, nil, quietLog(), true)
	if err != nil || servers != nil {
		t.Fatalf("后台装配模式不应启动内部端口：%v %v", servers, err)
	}
	servers, err = startInternalServers(config.Config{}, nil, quietLog(), false)
	if err != nil || servers != nil {
		t.Fatalf("没配内部端口时不应启动监听：%v %v", servers, err)
	}
}

// TestStartInternalServersServesMetricsAndPprof 覆盖内部端口的两种组合：指标与
// pprof 分两个端口，以及合并到同一个端口；请求都能拿到 200。
func TestStartInternalServersServesMetricsAndPprof(t *testing.T) {
	reg := metrics.New(metrics.BuildInfo{GoVersion: "test"})
	t.Run("分端口", func(t *testing.T) {
		metricsAddr, pprofAddr := freeAddr(t), freeAddr(t)
		servers, err := startInternalServers(config.Config{MetricsAddr: metricsAddr, PprofAddr: pprofAddr},
			reg, quietLog(), false)
		if err != nil {
			t.Fatalf("启动内部端口：%v", err)
		}
		defer shutdownServers(t, servers)
		if len(servers) != 2 {
			t.Fatalf("分端口应启动两个监听，得到 %d", len(servers))
		}
		if code := getStatus(t, "http://"+metricsAddr+"/metrics"); code != http.StatusOK {
			t.Fatalf("/metrics 应回 200，得到 %d", code)
		}
		if code := getStatus(t, "http://"+pprofAddr+"/debug/pprof/"); code != http.StatusOK {
			t.Fatalf("pprof 应回 200，得到 %d", code)
		}
	})

	t.Run("同一端口", func(t *testing.T) {
		addr := freeAddr(t)
		servers, err := startInternalServers(config.Config{MetricsAddr: addr, PprofAddr: addr},
			reg, quietLog(), false)
		if err != nil {
			t.Fatalf("启动内部端口：%v", err)
		}
		defer shutdownServers(t, servers)
		if len(servers) != 1 {
			t.Fatalf("同一端口应只启动一个监听，得到 %d", len(servers))
		}
		for _, path := range []string{"/metrics", "/debug/pprof/"} {
			if code := getStatus(t, "http://"+addr+path); code != http.StatusOK {
				t.Fatalf("%s 应回 200，得到 %d", path, code)
			}
		}
	})
}

// TestStartInternalServersReportsListenFailure 核对端口已被占用时回带角色与地址
// 的错误，而不是静默跳过；已经启动的监听会被关闭。
func TestStartInternalServersReportsListenFailure(t *testing.T) {
	busy, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("占用端口：%v", err)
	}
	defer func() { _ = busy.Close() }()
	_, err = startInternalServers(config.Config{MetricsAddr: busy.Addr().String()}, nil, quietLog(), false)
	if err == nil || !strings.Contains(err.Error(), "listen metrics") {
		t.Fatalf("端口占用时应报监听失败，得到 %v", err)
	}

	// 第一个监听已经启动、第二个端口被占用时同样失败，并且关掉已启动的那个。
	_, err = startInternalServers(config.Config{
		MetricsAddr: freeAddr(t), PprofAddr: busy.Addr().String(),
	}, nil, quietLog(), false)
	if err == nil || !strings.Contains(err.Error(), "listen pprof") {
		t.Fatalf("第二个端口占用时应报监听失败，得到 %v", err)
	}
}

// shutdownServers 关闭测试启动的内部监听。
func shutdownServers(t *testing.T, servers []*http.Server) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	for _, srv := range servers {
		_ = srv.Shutdown(ctx)
	}
}
