package objectstore

import (
	"bytes"
	"errors"
	"io"
	"strings"
	"testing"
)

// TestS3RoundTrip 核对 S3 实现在本地点上的读写链路：写入后能取回字节与大小、
// 复制出的对象可读、列目录带回写入时间、分页按上次的最后一个键继续、删除与按
// 前缀清理都落到服务端。
func TestS3RoundTrip(t *testing.T) {
	client := newStubS3(t)
	ctx := t.Context()
	key := AttachmentKey("u1", strings.Repeat("a", 64))
	other := AttachmentKey("u2", strings.Repeat("b", 64))
	missing := AttachmentKey("u3", strings.Repeat("c", 64))
	body := []byte("s3-body")

	if err := client.Ping(ctx); err != nil {
		t.Fatalf("Ping: %v", err)
	}
	if err := client.Put(ctx, key, bytes.NewReader(body), Info{Size: int64(len(body)), ContentType: "application/octet-stream"}); err != nil {
		t.Fatalf("Put: %v", err)
	}
	if err := client.Put(ctx, other, bytes.NewReader(body), Info{Size: int64(len(body))}); err != nil {
		t.Fatalf("Put other: %v", err)
	}
	info, err := client.Stat(ctx, key)
	if err != nil || info.Size != int64(len(body)) {
		t.Fatalf("Stat = %+v, %v", info, err)
	}
	rc, info, err := client.Open(ctx, key)
	if err != nil || info.Size != int64(len(body)) {
		t.Fatalf("Open = %+v, %v", info, err)
	}
	got, err := io.ReadAll(rc)
	_ = rc.Close()
	if err != nil || !bytes.Equal(got, body) {
		t.Fatalf("Open 内容 = %q, %v", got, err)
	}

	// 对象不存在时映射成 ErrNotFound，而不是把服务端错误原样当“没有”。
	if _, err := client.Stat(ctx, missing); !errors.Is(err, ErrNotFound) {
		t.Fatalf("Stat 不存在对象应返回 ErrNotFound: %v", err)
	}
	if rc, _, err := client.Open(ctx, missing); !errors.Is(err, ErrNotFound) {
		if rc != nil {
			_ = rc.Close()
		}
		t.Fatalf("Open 不存在对象应返回 ErrNotFound: %v", err)
	}
	if err := client.Copy(ctx, missing, QuarantineKey("2026-12-21", missing)); !errors.Is(err, ErrNotFound) {
		t.Fatalf("Copy 不存在对象应返回 ErrNotFound: %v", err)
	}

	dst := QuarantineKey("2026-12-21", key)
	if err := client.Copy(ctx, key, dst); err != nil {
		t.Fatalf("Copy: %v", err)
	}
	if info, err := client.Stat(ctx, dst); err != nil || info.Size != int64(len(body)) {
		t.Fatalf("复制出的对象 = %+v, %v", info, err)
	}

	objects, err := client.List(ctx, AttachmentObjectPrefix)
	if err != nil || len(objects) != 2 {
		t.Fatalf("List = %+v, %v", objects, err)
	}
	for _, obj := range objects {
		if obj.ModTime.IsZero() {
			t.Fatalf("列出的对象应带写入时间: %+v", obj)
		}
	}
	page, err := client.ListPage(ctx, AttachmentObjectPrefix, "", 1)
	if err != nil || len(page) != 1 || page[0].Key != key {
		t.Fatalf("ListPage 第一页 = %+v, %v", page, err)
	}
	page, err = client.ListPage(ctx, AttachmentObjectPrefix, page[0].Key, 1)
	if err != nil || len(page) != 1 || page[0].Key != other {
		t.Fatalf("ListPage 第二页 = %+v, %v", page, err)
	}
	if page, err = client.ListPage(ctx, AttachmentObjectPrefix, page[0].Key, 1); err != nil || len(page) != 0 {
		t.Fatalf("ListPage 末页之后 = %+v, %v", page, err)
	}

	if err := client.Remove(ctx, key); err != nil {
		t.Fatalf("Remove: %v", err)
	}
	if _, err := client.Stat(ctx, key); !errors.Is(err, ErrNotFound) {
		t.Fatalf("删除之后对象应不存在: %v", err)
	}
	if err := client.RemovePrefix(ctx, AttachmentPrefix("u2")); err != nil {
		t.Fatalf("RemovePrefix: %v", err)
	}
	if _, err := client.Stat(ctx, other); !errors.Is(err, ErrNotFound) {
		t.Fatalf("按前缀清理之后对象应不存在: %v", err)
	}
	if err := client.RemovePrefix(ctx, QuarantinePrefix); err != nil {
		t.Fatalf("清理隔离区: %v", err)
	}
	if _, err := client.Stat(ctx, dst); !errors.Is(err, ErrNotFound) {
		t.Fatalf("隔离区对象应被清理: %v", err)
	}
}

// TestS3OpenRejectsInvalidKey 核对对象键被 SDK 拒绝时 Open 原样报错：参数问题不能
// 被当成“对象不存在”，否则下载会回 404 掩盖调用方的错误。
func TestS3OpenRejectsInvalidKey(t *testing.T) {
	client := newStubS3(t)
	rc, _, err := client.Open(t.Context(), "")
	if rc != nil {
		_ = rc.Close()
	}
	if err == nil || errors.Is(err, ErrNotFound) {
		t.Fatalf("空对象键应原样报错: %v", err)
	}
}
