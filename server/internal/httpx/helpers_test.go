package httpx

import (
	"strings"
	"testing"
)

func TestDerefReturnsPointedValueOrDefault(t *testing.T) {
	value := 7
	if got := Deref(&value, 0); got != 7 {
		t.Fatalf("应返回指针指向的值，得到 %d", got)
	}
	if got := Deref[int](nil, 0); got != 0 {
		t.Fatalf("空指针应返回兜底值，得到 %d", got)
	}
	if got := Deref[string](nil, "兜底"); got != "兜底" {
		t.Fatalf("空指针应返回兜底值，得到 %q", got)
	}
	empty := ""
	if got := Deref(&empty, "兜底"); got != "" {
		t.Fatalf("指向空值时应返回空值本身，得到 %q", got)
	}
}

func TestCleanDeviceName(t *testing.T) {
	overlong := strings.Repeat("备", MaxDeviceNameLength+6)
	cases := []struct {
		name string
		in   string
		want string
	}{
		{"去首尾空白", "  phone  ", "phone"},
		{"恰好上限", strings.Repeat("a", MaxDeviceNameLength), strings.Repeat("a", MaxDeviceNameLength)},
		{"超长截断", overlong, strings.Repeat("备", MaxDeviceNameLength)},
		{"空串", "", ""},
		{"非法 UTF-8 置空", "a\xffb", ""},
		{"含 NUL 的设备名置空", "手机\x00Pro", ""},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := CleanDeviceName(tc.in)
			if got != tc.want {
				t.Fatalf("CleanDeviceName(%q) = %q，want %q", tc.in, got, tc.want)
			}
		})
	}
}
