package httpx

import (
	"strings"
	"unicode/utf8"
)

// MaxDeviceNameLength 是设备名保留的最大字符数，按 rune 计。
const MaxDeviceNameLength = 64

// Deref 返回指针指向的值，value 为空时返回 fallback。
func Deref[T any](value *T, fallback T) T {
	if value == nil {
		return fallback
	}
	return *value
}

// CleanDeviceName 清洗客户端上报的设备名：去掉首尾空白，超过 MaxDeviceNameLength
// 个字符时按字符截断；不是合法 UTF-8 的输入按空串处理。设备名只用于展示。
func CleanDeviceName(name string) string {
	name = strings.TrimSpace(name)
	if !utf8.ValidString(name) {
		return ""
	}
	if utf8.RuneCountInString(name) > MaxDeviceNameLength {
		name = string([]rune(name)[:MaxDeviceNameLength])
	}
	return name
}
