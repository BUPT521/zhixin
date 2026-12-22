package pg

import (
	"context"
	"testing"
)

// TestAppSettingRoundTrip 核对运维键值的读写：没有的键返回“不存在”而不是错误，
// 写入之后原样读回，同一个键再写一次是覆盖而不是新增，空串值也照原样保存。
func TestAppSettingRoundTrip(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()

	if value, ok, err := st.GetSetting(ctx, "missing"); err != nil || ok || value != "" {
		t.Fatalf("缺失的键应为空且 ok=false：value=%q ok=%v err=%v", value, ok, err)
	}
	for _, tc := range []struct{ key, value string }{
		{"maintenance_mode", "off"},
		{"announcement", ""},
		{"announcement", "周末维护"},
	} {
		if err := st.SetSetting(ctx, tc.key, tc.value); err != nil {
			t.Fatalf("写入 %q=%q: %v", tc.key, tc.value, err)
		}
		value, ok, err := st.GetSetting(ctx, tc.key)
		if err != nil || !ok || value != tc.value {
			t.Fatalf("读回 %q：value=%q ok=%v err=%v", tc.key, value, ok, err)
		}
	}
	var rows int
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM app_setting`).Scan(&rows); err != nil || rows != 2 {
		t.Fatalf("覆盖写不应新增行：rows=%d err=%v", rows, err)
	}
}
