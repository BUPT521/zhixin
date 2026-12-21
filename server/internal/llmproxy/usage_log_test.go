package llmproxy

import (
	"bytes"
	"encoding/json"
	"strings"
	"sync"
	"testing"
)

// usageLog 收集测试期间写出的结构化日志。路由用量已经改走 slog（ADR-0156
// 决定 2），用例按 JSON 行核对字段，与原来的 llm_route_usage 列一一对应。
type usageLog struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (l *usageLog) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.buf.Write(p)
}

// routeUsage 返回全部 llm route usage 记录，按写出的顺序。
func (l *usageLog) routeUsage(t *testing.T) []map[string]any {
	t.Helper()
	l.mu.Lock()
	text := l.buf.String()
	l.mu.Unlock()
	var out []map[string]any
	for _, line := range strings.Split(strings.TrimSpace(text), "\n") {
		if !strings.Contains(line, `"msg":"llm route usage"`) {
			continue
		}
		var record map[string]any
		if err := json.Unmarshal([]byte(line), &record); err != nil {
			t.Fatalf("解析路由用量日志失败: %v（%s）", err, line)
		}
		out = append(out, record)
	}
	return out
}

// usageInt 读一条日志记录里的整数字段。
func usageInt(t *testing.T, record map[string]any, key string) int64 {
	t.Helper()
	value, ok := record[key]
	if !ok {
		t.Fatalf("路由用量日志缺少字段 %q：%+v", key, record)
	}
	number, ok := value.(float64)
	if !ok {
		t.Fatalf("路由用量日志字段 %q 不是数字：%+v", key, record)
	}
	return int64(number)
}

// usageString 读一条日志记录里的字符串字段。
func usageString(t *testing.T, record map[string]any, key string) string {
	t.Helper()
	value, ok := record[key].(string)
	if !ok {
		t.Fatalf("路由用量日志缺少字符串字段 %q：%+v", key, record)
	}
	return value
}

// usageBool 读一条日志记录里的布尔字段。
func usageBool(t *testing.T, record map[string]any, key string) bool {
	t.Helper()
	value, ok := record[key].(bool)
	if !ok {
		t.Fatalf("路由用量日志缺少布尔字段 %q：%+v", key, record)
	}
	return value
}
