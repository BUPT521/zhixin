package server

import (
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"testing"
)

// TestClientSchemaVersionMatchesDocs 守住服务端接受的同步协议版本、客户端库结构
// 版本与 docs/01 开头写明的版本号一致（ADR-0102）。
func TestClientSchemaVersionMatchesDocs(t *testing.T) {
	path := filepath.Join("..", "..", "..", "docs", "01-ER数据模型.md")
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("读取 %s：%v", path, err)
	}
	schemaMatch := regexp.MustCompile(`当前结构为 schema (\d+)`).FindSubmatch(raw)
	if schemaMatch == nil {
		t.Fatal("01 开头没有写“当前结构为 schema N”")
	}
	documentedSchema, err := strconv.Atoi(string(schemaMatch[1]))
	if err != nil {
		t.Fatalf("解析 01 的库结构版本号：%v", err)
	}
	if documentedSchema != ClientSchemaVersion {
		t.Fatalf("01 是 schema %d，ClientSchemaVersion 是 %d，两边要一起改", documentedSchema, ClientSchemaVersion)
	}
	syncMatch := regexp.MustCompile(`同步协议为 v(\d+)`).FindSubmatch(raw)
	if syncMatch == nil {
		t.Fatal("01 开头没有写“同步协议为 vN”")
	}
	documentedSync, err := strconv.Atoi(string(syncMatch[1]))
	if err != nil {
		t.Fatalf("解析 01 的同步协议版本号：%v", err)
	}
	if documentedSync != SyncProtocolVersion {
		t.Fatalf("01 同步协议是 v%d，SyncProtocolVersion 是 %d，两边要一起改", documentedSync, SyncProtocolVersion)
	}
	if MinClientSchemaVersion <= 0 || MinClientSchemaVersion > ClientSchemaVersion {
		t.Fatalf("最低结构版本 %d 必须落在 1 至 %d 之间，否则所有同步都会被拒绝", MinClientSchemaVersion, ClientSchemaVersion)
	}
}
