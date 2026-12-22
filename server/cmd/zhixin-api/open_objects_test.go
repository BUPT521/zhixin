package main

import (
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/config"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

// TestOpenObjectsFallsBackToLocalDirectory 核对字节存放位置的选择：没有配置对象
// 存储时用本地目录，目录可用时 Ping 通过，空目录与不完整的 S3 配置在启动时拒绝。
func TestOpenObjectsFallsBackToLocalDirectory(t *testing.T) {
	dir := t.TempDir()
	store, err := openObjects(config.Config{BlobDir: dir}, quietLog())
	if err != nil {
		t.Fatalf("本地目录应可用：%v", err)
	}
	if _, ok := store.(*objectstore.Dir); !ok {
		t.Fatalf("没有 S3 配置时应使用本地目录，得到 %T", store)
	}
	if err := store.Ping(t.Context()); err != nil {
		t.Fatalf("本地目录应能通过就绪检查：%v", err)
	}

	if _, err := openObjects(config.Config{}, quietLog()); err == nil ||
		!strings.Contains(err.Error(), "本地目录为空") {
		t.Fatalf("本地目录为空时应报错，得到 %v", err)
	}
}

// TestOpenObjectsUsesConfiguredS3 核对配置了 S3 兼容存储时优先使用它，参数不全
// 与端点带协议都在建客户端时拒绝。
func TestOpenObjectsUsesConfiguredS3(t *testing.T) {
	cfg := config.Config{S3: objectstore.S3Config{
		Endpoint: "127.0.0.1:9000", Bucket: "zhixin", AccessKey: "ak", SecretKey: "sk",
	}}
	store, err := openObjects(cfg, quietLog())
	if err != nil {
		t.Fatalf("完整的 S3 配置应可用：%v", err)
	}
	if _, ok := store.(*objectstore.S3); !ok {
		t.Fatalf("配置了 S3 时应使用对象存储，得到 %T", store)
	}

	// 参数不全时拒绝启动，不悄悄退回本地目录。
	broken := config.Config{S3: objectstore.S3Config{Endpoint: "127.0.0.1:9000"}}
	if _, err := openObjects(broken, quietLog()); err == nil ||
		!strings.Contains(err.Error(), "S3 需要") {
		t.Fatalf("S3 参数不全时应报错，得到 %v", err)
	}
}
