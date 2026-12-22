package objectstore

import (
	"testing"
	"time"
)

// TestParseQuarantineKeyRejectsMalformedKeys 核对隔离区对象键的解析边界：不是
// 隔离前缀、缺日期或原键、日期不是 YYYY-MM-DD 时都返回 false，调用方据此跳过
// 而不是把格式不符的对象当成可清理对象。
func TestParseQuarantineKeyRejectsMalformedKeys(t *testing.T) {
	for _, key := range []string{
		"",
		"attachments/u1/aa",
		"quarantine/",
		"quarantine/junk",
		"quarantine/2026-12-01",
		"quarantine/2026-12-01/",
		"quarantine/not-a-date/attachments/u1/aa",
		"quarantine/2026-13-01/attachments/u1/aa",
	} {
		if _, _, ok := ParseQuarantineKey(key); ok {
			t.Fatalf("ParseQuarantineKey(%q) 应返回 false", key)
		}
	}
}

// TestParseQuarantineKeyReturnsDateAndOriginal 核对解析出的隔离日期是 UTC 零点，
// 原键完整返回，嵌套层级不丢。
func TestParseQuarantineKeyReturnsDateAndOriginal(t *testing.T) {
	original := AttachmentKey("u1", "abcdef")
	day, got, ok := ParseQuarantineKey(QuarantineKey("2026-12-01", original))
	if !ok {
		t.Fatal("QuarantineKey 造出来的键应能解析回来")
	}
	want := time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)
	if !day.Equal(want) || day.Location() != time.UTC {
		t.Fatalf("隔离日期 = %v，期望 %v（UTC）", day, want)
	}
	if got != original {
		t.Fatalf("原键 = %q，期望 %q", got, original)
	}
}
