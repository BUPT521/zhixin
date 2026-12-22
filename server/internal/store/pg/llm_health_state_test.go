package pg

import (
	"context"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/llmproxy"
)

// TestLLMHealthReadWrite 核对模型来源健康状态的读写：只返回请求过的键，
// UpdateHealth 先补行再在同一事务里改，回调改过的字段落库，没请求的键不会建行；
// 冷却与探测时间留零值时写成 NULL，读回来仍是零值时间。
func TestLLMHealthReadWrite(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()

	if records, err := st.ReadHealth(ctx, []string{"route-a"}); err != nil || len(records) != 0 {
		t.Fatalf("空库读取应为空：%+v %v", records, err)
	}

	var calls int
	var now time.Time
	if err := st.UpdateHealth(ctx, []string{"route-a", "route-b"}, func(at time.Time, records map[string]llmproxy.HealthRecord) {
		calls++
		now = at
		if len(records) != 2 {
			t.Fatalf("回调应拿到两行，得到 %+v", records)
		}
		a := records["route-a"]
		if a.Failures != 0 || !a.CoolingUntil.IsZero() || !a.LastSuccessAt.IsZero() {
			t.Fatalf("新行的健康字段应为零值：%+v", a)
		}
		a.Failures = 2
		a.CoolingUntil = at.Add(time.Minute)
		a.LastError = "上游 502"
		a.LastErrorAt = at
		records["route-a"] = a
	}); err != nil {
		t.Fatalf("首次更新: %v", err)
	}
	if calls != 1 || now.IsZero() {
		t.Fatalf("回调应被调用一次并拿到数据库时钟：calls=%d now=%v", calls, now)
	}

	records, err := st.ReadHealth(ctx, []string{"route-a", "route-b"})
	if err != nil || len(records) != 2 {
		t.Fatalf("读回健康状态：%+v %v", records, err)
	}
	a := records["route-a"]
	if a.Failures != 2 || a.LastError != "上游 502" {
		t.Fatalf("失败次数与最近错误应落库：%+v", a)
	}
	if d := a.CoolingUntil.Sub(now); d < 55*time.Second || d > 65*time.Second {
		t.Fatalf("冷却截止时间应约为调用时刻加一分钟，实际相差 %v", d)
	}
	if a.LastErrorAt.IsZero() || !a.LastSuccessAt.IsZero() || a.Generation != 0 {
		t.Fatalf("未改动的字段不应被写入：%+v", a)
	}
	b := records["route-b"]
	if b.Failures != 0 || !b.CoolingUntil.IsZero() || !b.ProbeUntil.IsZero() || b.LastError != "" {
		t.Fatalf("回调没改的行应保持零值：%+v", b)
	}

	// 第二次更新只改 route-b，route-a 保持原值；没有请求的键不建行。
	if err := st.UpdateHealth(ctx, []string{"route-b"}, func(at time.Time, records map[string]llmproxy.HealthRecord) {
		if len(records) != 1 {
			t.Fatalf("第二次回调只应拿到 route-b：%+v", records)
		}
		row := records["route-b"]
		row.Failures = 1
		row.ProbeUntil = at.Add(30 * time.Second)
		row.Generation = 7
		row.LastSuccessAt = at
		records["route-b"] = row
	}); err != nil {
		t.Fatalf("第二次更新: %v", err)
	}
	records, err = st.ReadHealth(ctx, []string{"route-a", "route-b", "route-unused"})
	if err != nil || len(records) != 2 {
		t.Fatalf("没请求过的键不应出现在结果里：%+v %v", records, err)
	}
	if a = records["route-a"]; a.Failures != 2 || a.LastError != "上游 502" {
		t.Fatalf("另一次更新不应改动 route-a：%+v", a)
	}
	if b = records["route-b"]; b.Failures != 1 || b.Generation != 7 || b.ProbeUntil.IsZero() || b.LastSuccessAt.IsZero() {
		t.Fatalf("route-b 的新值应落库：%+v", b)
	}
	var rows int
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM llm_health`).Scan(&rows); err != nil || rows != 2 {
		t.Fatalf("健康表应正好两行：rows=%d err=%v", rows, err)
	}

	// 回调什么都不改时事务照常提交，已有的值不变。
	if err := st.UpdateHealth(ctx, []string{"route-a"}, func(time.Time, map[string]llmproxy.HealthRecord) {}); err != nil {
		t.Fatalf("空更新: %v", err)
	}
	if records, err = st.ReadHealth(ctx, []string{"route-a"}); err != nil || records["route-a"].Failures != 2 {
		t.Fatalf("空更新不应清掉原值：%+v %v", records, err)
	}
}
