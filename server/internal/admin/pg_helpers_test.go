package admin_test

import (
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/admin"
	"github.com/BUPT521/zhixin/server/internal/testutil/pgtest"
)

// 本文件是 admin_test 外部包的公共辅助。真实 PostgreSQL 的存储实现了
// admin.SettingStore，管理包本身又引用着它，所以带库的用例只能放在外部测试包，
// 通过导出的组装函数与处理器覆盖。

// discardLog 是测试用的静默日志，处理器的审计与失败日志不写进测试输出。
func discardLog() *slog.Logger { return slog.New(slog.NewTextHandler(io.Discard, nil)) }

// newPGAccountAdmin 用真实 PostgreSQL 存储组装账号管理接口；注销方法留空，
// 注销的前置结果由内部测试包的用例覆盖。
func newPGAccountAdmin(f pgtest.Fixture, dailyDefault int64) *admin.AccountAdmin {
	return admin.NewAccountAdmin(f.DB, f.DB, f.DB, f.DB, f.DB,
		func(context.Context, string) error { return nil }, dailyDefault, time.UTC, discardLog(), 1<<20)
}

// decodeBody 把处理器的 JSON 响应解成 v，解不开时让用例失败并给出响应原文。
func decodeBody[T any](t *testing.T, rec *httptest.ResponseRecorder) T {
	t.Helper()
	var v T
	if err := json.Unmarshal(rec.Body.Bytes(), &v); err != nil {
		t.Fatalf("响应不是合法 JSON：%v，正文为 %s", err, rec.Body.String())
	}
	return v
}

// problemCodeOf 返回 problem+json 响应里的 code。
func problemCodeOf(t *testing.T, rec *httptest.ResponseRecorder) string {
	t.Helper()
	var problem struct {
		Code string `json:"code"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &problem); err != nil {
		t.Fatalf("problem 响应不是合法 JSON：%v，正文为 %s", err, rec.Body.String())
	}
	return problem.Code
}

func ptr[T any](v T) *T { return &v }

// timeOf 返回 UTC 的确定时刻，避免用例依赖本机时区。
func timeOf(year int, month time.Month, day, hour int) time.Time {
	return time.Date(year, month, day, hour, 0, 0, 0, time.UTC)
}
