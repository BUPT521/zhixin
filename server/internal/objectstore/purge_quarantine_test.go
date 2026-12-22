package objectstore

import (
	"errors"
	"fmt"
	"strings"
	"testing"
	"time"
)

// purgeFixtures 造一批隔离区对象：n 个过期的附件对象，加上备份对象、未满 7 天的
// 对象与一个键格式不符的对象，覆盖清理时的三种跳过原因。
func purgeFixtures(t *testing.T, store *Memory, n int, day time.Time) {
	t.Helper()
	seedObjects(t, store, day, fmt.Sprintf("%s2026-12-01/backups/u1/%s.zip", QuarantinePrefix, strings.Repeat("b", 32)))
	for i := 0; i < n; i++ {
		key := QuarantineKey("2026-12-01", AttachmentKey("u1", fmt.Sprintf("%064x", i)))
		seedObjects(t, store, day, key)
	}
	seedObjects(t, store, day, QuarantineKey("2026-12-20", AttachmentKey("u1", strings.Repeat("e", 64))))
	seedObjects(t, store, day, QuarantinePrefix+"junk")
}

// TestPurgeQuarantinePaginatesAndSkipsOtherPrefixes 核对隔离区清理的三件事：分页
// 扫完整个前缀、只删原键属于给定前缀且满 7 天的对象、格式不符的对象不动。
func TestPurgeQuarantinePaginatesAndSkipsOtherPrefixes(t *testing.T) {
	day := time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)
	now := time.Date(2026, 12, 20, 12, 0, 0, 0, time.UTC)
	mem := NewMemory()
	const expired = 1001
	purgeFixtures(t, mem, expired, day)
	store := &faultStore{Memory: mem}

	purged, err := PurgeQuarantine(t.Context(), store, []string{AttachmentObjectPrefix}, now, discardLog())
	if err != nil {
		t.Fatalf("清理: %v", err)
	}
	if purged != expired {
		t.Fatalf("应删掉 %d 个过期附件对象，实际 %d 个", expired, purged)
	}
	if store.listPageCalls < 2 {
		t.Fatalf("超过一页时应当分页列举，实际调用 %d 次", store.listPageCalls)
	}
	kept := []string{
		QuarantinePrefix + "2026-12-01/backups/u1/" + strings.Repeat("b", 32) + ".zip",
		QuarantineKey("2026-12-20", AttachmentKey("u1", strings.Repeat("e", 64))),
		QuarantinePrefix + "junk",
	}
	for _, key := range kept {
		if _, err := mem.Stat(t.Context(), key); err != nil {
			t.Fatalf("对象 %q 不应被清理: %v", key, err)
		}
	}
}

// TestPurgeQuarantineReturnsListError 核对隔离区列举失败时直接返回错误，不删任何
// 对象。
func TestPurgeQuarantineReturnsListError(t *testing.T) {
	now := time.Date(2026, 12, 20, 12, 0, 0, 0, time.UTC)
	listErr := errors.New("quarantine listing failed")
	store := &faultStore{Memory: NewMemory(), listPageErr: listErr}
	if _, err := PurgeQuarantine(t.Context(), store, []string{AttachmentObjectPrefix}, now, nil); !errors.Is(err, listErr) {
		t.Fatalf("列举失败应原样返回: %v", err)
	}
}

// TestPurgeQuarantineStopsOnEmptyPage 核对隔离区为空时列举一次就结束，不把空页
// 当成还有后续。
func TestPurgeQuarantineStopsOnEmptyPage(t *testing.T) {
	now := time.Date(2026, 12, 20, 12, 0, 0, 0, time.UTC)
	store := &faultStore{Memory: NewMemory(), listedPages: [][]Object{{}}}
	purged, err := PurgeQuarantine(t.Context(), store, []string{AttachmentObjectPrefix}, now, discardLog())
	if err != nil || purged != 0 {
		t.Fatalf("隔离区为空时应返回零: purged=%d err=%v", purged, err)
	}
	if store.listPageCalls != 1 {
		t.Fatalf("空页之后应停止列举，实际调用 %d 次", store.listPageCalls)
	}
}

// TestPurgeQuarantineJoinsRemoveAndPagingErrors 核对同一轮里的两类错误都上报：
// 第一页有对象删不掉时先记下错误继续清理，翻到第二页列举失败时把两个错误一起
// 返回，调用方据此知道这一轮只完成了一部分。
func TestPurgeQuarantineJoinsRemoveAndPagingErrors(t *testing.T) {
	day := time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)
	now := time.Date(2026, 12, 20, 12, 0, 0, 0, time.UTC)
	mem := NewMemory()
	const expired = 1001
	purgeFixtures(t, mem, expired, day)
	firstKey := QuarantineKey("2026-12-01", AttachmentKey("u1", fmt.Sprintf("%064x", 0)))
	removeErr := errors.New("delete rejected")
	listErr := errors.New("second page failed")
	store := &faultStore{
		Memory:        mem,
		removeErr:     map[string]error{firstKey: removeErr},
		listPageErr:   listErr,
		listPageErrAt: 2,
	}

	purged, err := PurgeQuarantine(t.Context(), store, []string{AttachmentObjectPrefix}, now, discardLog())
	if !errors.Is(err, removeErr) || !errors.Is(err, listErr) {
		t.Fatalf("两个错误都应上报: %v", err)
	}
	if purged != expired-2 {
		t.Fatalf("第一页应删掉 %d 个对象，实际 %d 个", expired-2, purged)
	}
	if _, err := mem.Stat(t.Context(), firstKey); err != nil {
		t.Fatalf("删除失败的对象应保留: %v", err)
	}
}
