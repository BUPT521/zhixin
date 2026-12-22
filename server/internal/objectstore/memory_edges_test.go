package objectstore

import (
	"bytes"
	"errors"
	"io"
	"strings"
	"testing"
	"time"
)

// errReader 在读取时返回给定错误，用来构造“请求体读到一半失败”。
type errReader struct{ err error }

func (r errReader) Read([]byte) (int, error) { return 0, r.err }

// TestMemoryPutValidatesKeySizeAndReader 核对内存实现的三道写入检查：键为空、
// 声明长度与实际不符、请求体读不出来；失败时都不留下对象。
func TestMemoryPutValidatesKeySizeAndReader(t *testing.T) {
	ctx := t.Context()
	m := NewMemory()
	at := time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC)

	if err := m.PutAt(ctx, "", strings.NewReader("x"), Info{Size: 1}, at); err == nil {
		t.Fatal("空键应被拒绝")
	}
	if err := m.PutAt(ctx, "attachments/u1/aa", strings.NewReader("x"), Info{Size: 2}, at); err == nil {
		t.Fatal("声明长度与实际不符应被拒绝")
	}
	readErr := errors.New("body reset")
	if err := m.Put(ctx, "attachments/u1/bb", errReader{err: readErr}, Info{Size: 4}); !errors.Is(err, readErr) {
		t.Fatalf("读请求体失败应原样返回: %v", err)
	}
	for _, key := range []string{"attachments/u1/aa", "attachments/u1/bb"} {
		if _, err := m.Stat(ctx, key); !errors.Is(err, ErrNotFound) {
			t.Fatalf("失败的写入不应留下对象 %q: %v", key, err)
		}
	}
}

// TestMemoryCopyRequiresDestinationAndCopiesBytes 核对 Copy 的边界：目标键为空时
// 拒绝、源不存在时返回 ErrNotFound；复制出的对象是独立的一份字节，源对象删掉
// 之后目标仍然读得出来。
func TestMemoryCopyRequiresDestinationAndCopiesBytes(t *testing.T) {
	ctx := t.Context()
	m := NewMemory()
	body := []byte("zip-bytes")
	if err := m.Put(ctx, "attachments/u1/aa", bytes.NewReader(body), Info{Size: int64(len(body))}); err != nil {
		t.Fatalf("Put: %v", err)
	}
	if err := m.Copy(ctx, "attachments/u1/aa", ""); err == nil {
		t.Fatal("目标键为空时 Copy 应失败")
	}
	if err := m.Copy(ctx, "attachments/u1/missing", "quarantine/2026-12-01/x"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("源不存在时 Copy 应返回 ErrNotFound: %v", err)
	}

	dst := "quarantine/2026-12-01/attachments/u1/aa"
	if err := m.Copy(ctx, "attachments/u1/aa", dst); err != nil {
		t.Fatalf("Copy: %v", err)
	}
	rc, info, err := m.Open(ctx, dst)
	if err != nil || info.Size != int64(len(body)) {
		t.Fatalf("复制出的对象 = %+v, %v", info, err)
	}
	got, err := io.ReadAll(rc)
	_ = rc.Close()
	if err != nil || !bytes.Equal(got, body) {
		t.Fatalf("复制内容 = %q, %v", got, err)
	}
	if err := m.Remove(ctx, "attachments/u1/aa"); err != nil {
		t.Fatalf("Remove 源对象: %v", err)
	}
	if rc, _, err = m.Open(ctx, dst); err != nil {
		t.Fatalf("源对象删掉后目标应保留: %v", err)
	}
	got, _ = io.ReadAll(rc)
	_ = rc.Close()
	if !bytes.Equal(got, body) {
		t.Fatalf("目标内容 = %q", got)
	}
}

// TestMemoryListPageAndRemovePrefixRejectEmptyPrefix 核对空输入的两道拒绝：空前缀
// 列举会返回整个存储，空清理前缀会删掉全部对象，二者都直接报错；limit 不大于 0
// 时返回空页。
func TestMemoryListPageAndRemovePrefixRejectEmptyPrefix(t *testing.T) {
	ctx := t.Context()
	m := NewMemory()
	if err := m.Put(ctx, "backups/u1/b1.zip", strings.NewReader("zip"), Info{Size: 3}); err != nil {
		t.Fatalf("Put: %v", err)
	}
	if _, err := m.ListPage(ctx, "", "", 10); err == nil {
		t.Fatal("列举空前缀应被拒绝")
	}
	if err := m.RemovePrefix(ctx, ""); err == nil {
		t.Fatal("清理空前缀应被拒绝")
	}
	if _, err := m.Stat(ctx, "backups/u1/b1.zip"); err != nil {
		t.Fatalf("被拒绝的清理不应删除对象: %v", err)
	}
	for _, limit := range []int{0, -5} {
		page, err := m.ListPage(ctx, "backups/", "", limit)
		if err != nil || page != nil {
			t.Fatalf("limit=%d 应返回空页: %+v, %v", limit, page, err)
		}
	}
}

// TestMemoryOpenMissingKey 核对打开不存在的键返回 ErrNotFound 而不是空内容，
// 调用方据此回 404 而不是把空字节交给下载方。
func TestMemoryOpenMissingKey(t *testing.T) {
	m := NewMemory()
	rc, info, err := m.Open(t.Context(), "attachments/u1/missing")
	if !errors.Is(err, ErrNotFound) {
		t.Fatalf("不存在的键应返回 ErrNotFound: %v", err)
	}
	if rc != nil || info.Size != 0 {
		t.Fatalf("不存在的键不应返回内容: %+v", info)
	}
}
