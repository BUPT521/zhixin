package objectstore

import (
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// TestDirPutRejectsNonLocalKeys 核对键必须是根目录内的相对路径：空键与带 .. 的
// 键在写字节之前就被拒绝，根目录之外不会出现文件。
func TestDirPutRejectsNonLocalKeys(t *testing.T) {
	root := t.TempDir()
	d, err := NewDir(root)
	if err != nil {
		t.Fatalf("NewDir: %v", err)
	}
	for _, key := range []string{"", "..", "../escape", "attachments/../../escape"} {
		if err := d.Put(t.Context(), key, strings.NewReader("x"), Info{Size: 1}); err == nil {
			t.Fatalf("Put(%q) 应拒绝目录之外的键", key)
		}
	}
	if _, err := os.Stat(filepath.Join(filepath.Dir(root), "escape")); !os.IsNotExist(err) {
		t.Fatalf("键被拒绝时不应在根目录之外留下文件: %v", err)
	}
}

// TestDirPutReportsParentThatIsNotADirectory 核对上级路径被普通文件占用时的错误：
// 建不了目录就写不进对象，失败之后也没有对象可见。
func TestDirPutReportsParentThatIsNotADirectory(t *testing.T) {
	root := t.TempDir()
	d, err := NewDir(root)
	if err != nil {
		t.Fatalf("NewDir: %v", err)
	}
	if err := os.WriteFile(filepath.Join(root, "backups"), []byte("file"), 0o600); err != nil {
		t.Fatalf("准备占位文件: %v", err)
	}
	if err := d.Put(t.Context(), "backups/u1/b1.zip", strings.NewReader("zip"), Info{Size: 3}); err == nil {
		t.Fatal("上级路径是文件时 Put 应失败")
	}
	// 不同系统查询普通文件下的子路径时返回的错误不同，直接核对占位文件。
	if data, err := os.ReadFile(filepath.Join(root, "backups")); err != nil || string(data) != "file" {
		t.Fatalf("写入失败后占位文件应保持原样: %q, %v", data, err)
	}
}

// TestDirPutMismatchedSizeLeavesNothing 核对声明长度与实际字节不符时整次写入作废：
// 不留下对象，也不留下 .part-* 临时文件。
func TestDirPutMismatchedSizeLeavesNothing(t *testing.T) {
	root := t.TempDir()
	d, err := NewDir(root)
	if err != nil {
		t.Fatalf("NewDir: %v", err)
	}
	err = d.Put(t.Context(), "attachments/u1/aa", strings.NewReader("abc"), Info{Size: 9})
	if err == nil {
		t.Fatal("长度与声明不符时 Put 应失败")
	}
	if !strings.Contains(err.Error(), "不符") {
		t.Fatalf("错误应说明长度不符: %v", err)
	}
	if _, err := d.Stat(t.Context(), "attachments/u1/aa"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("失败写入不应留下对象: %v", err)
	}
	entries, err := os.ReadDir(filepath.Join(root, "attachments", "u1"))
	if err != nil {
		t.Fatalf("读目录: %v", err)
	}
	for _, entry := range entries {
		if strings.HasPrefix(entry.Name(), ".part-") {
			t.Fatalf("失败写入留下了临时文件 %s", entry.Name())
		}
	}
}

// TestDirPutReportsReaderFailure 核对读请求体失败时 Put 原样报错，并删掉临时文件：
// 连接断开不该在对象目录里留下写了一半的字节。
func TestDirPutReportsReaderFailure(t *testing.T) {
	root := t.TempDir()
	d, err := NewDir(root)
	if err != nil {
		t.Fatalf("NewDir: %v", err)
	}
	readErr := errors.New("body reset")
	data := io.MultiReader(strings.NewReader("ab"), errReader{err: readErr})
	if err := d.Put(t.Context(), "attachments/u1/aa", data, Info{Size: 4}); !errors.Is(err, readErr) {
		t.Fatalf("Put 应把读取失败原样返回: %v", err)
	}
	entries, err := os.ReadDir(filepath.Join(root, "attachments", "u1"))
	if err != nil {
		t.Fatalf("读目录: %v", err)
	}
	for _, entry := range entries {
		if strings.HasPrefix(entry.Name(), ".part-") {
			t.Fatalf("失败写入留下了临时文件 %s", entry.Name())
		}
	}
}

// TestDirOpenRejectsNonLocalKeys 核对 Open 与 Stat 一样先校验键：空键与越界键返回
// 键错误，而不是混成“对象不存在”。
func TestDirOpenRejectsNonLocalKeys(t *testing.T) {
	d, err := NewDir(t.TempDir())
	if err != nil {
		t.Fatalf("NewDir: %v", err)
	}
	for _, key := range []string{"", "../escape"} {
		rc, _, err := d.Open(t.Context(), key)
		if rc != nil {
			_ = rc.Close()
		}
		if err == nil || errors.Is(err, ErrNotFound) {
			t.Fatalf("Open(%q) 应返回键错误: %v", key, err)
		}
	}
}

// TestDirDirectoryKeyIsNotAnObject 核对“目录当键”的现有行为：本地实现按文件系统
// 回答，Stat 与 Open 不报不存在，Remove 删不掉非空目录（对象删除只针对文件）。
func TestDirDirectoryKeyIsNotAnObject(t *testing.T) {
	d, err := NewDir(t.TempDir())
	if err != nil {
		t.Fatalf("NewDir: %v", err)
	}
	ctx := t.Context()
	if err := d.Put(ctx, "attachments/u1/aa", strings.NewReader("x"), Info{Size: 1}); err != nil {
		t.Fatalf("Put: %v", err)
	}
	if _, err := d.Stat(ctx, "attachments/u1"); err != nil {
		t.Fatalf("目录当键时 Stat 目前只回答存在: %v", err)
	}
	rc, _, err := d.Open(ctx, "attachments/u1")
	if err != nil {
		t.Fatalf("目录当键时 Open 目前只回答存在: %v", err)
	}
	_ = rc.Close()
	if err := d.Remove(ctx, "attachments/u1"); err == nil {
		t.Fatal("非空目录不能被 Remove 当作对象删掉")
	}
	if _, err := d.Stat(ctx, "attachments/u1/aa"); err != nil {
		t.Fatalf("被拒绝的删除不应影响目录里的对象: %v", err)
	}
}

// TestDirRemoveAndRemovePrefixRejectNonLocalKeys 核对删除也过键校验：空键与越界
// 前缀会删到根目录之外，必须直接报错。
func TestDirRemoveAndRemovePrefixRejectNonLocalKeys(t *testing.T) {
	d, err := NewDir(t.TempDir())
	if err != nil {
		t.Fatalf("NewDir: %v", err)
	}
	ctx := t.Context()
	if err := d.Put(ctx, "attachments/u1/aa", strings.NewReader("x"), Info{Size: 1}); err != nil {
		t.Fatalf("Put: %v", err)
	}
	for _, key := range []string{"", "..", "../escape"} {
		if err := d.Remove(ctx, key); err == nil {
			t.Fatalf("Remove(%q) 应被拒绝", key)
		}
	}
	for _, prefix := range []string{"", "..", "../attachments/"} {
		if err := d.RemovePrefix(ctx, prefix); err == nil {
			t.Fatalf("RemovePrefix(%q) 应被拒绝", prefix)
		}
	}
	if _, err := d.Stat(ctx, "attachments/u1/aa"); err != nil {
		t.Fatalf("被拒绝的删除不应影响既有对象: %v", err)
	}
}

// TestDirListMatchesPrefixFromAnyDirectory 核对前缀的两种写法：不带斜杠时走根目录，
// 只落在键开头时走上一级目录，过滤一律按完整键前缀做。
func TestDirListMatchesPrefixFromAnyDirectory(t *testing.T) {
	d, err := NewDir(t.TempDir())
	if err != nil {
		t.Fatalf("NewDir: %v", err)
	}
	ctx := t.Context()
	for _, key := range []string{"backups/u1/b1.zip", "backups/u2/b2.zip", "attachments/u1/aa"} {
		if err := d.Put(ctx, key, strings.NewReader("x"), Info{Size: 1}); err != nil {
			t.Fatalf("Put(%q): %v", key, err)
		}
	}
	for _, tc := range []struct {
		prefix string
		want   int
	}{
		{"backups", 2},
		{"backups/", 2},
		{"backups/u1/b1", 1},
		{"backups/u1/", 1},
		{"attachments/u2/", 0},
		{"nope", 0},
	} {
		objs, err := d.List(ctx, tc.prefix)
		if err != nil || len(objs) != tc.want {
			t.Fatalf("List(%q) = %+v, %v，期望 %d 个对象", tc.prefix, objs, err, tc.want)
		}
	}
}

func TestDirListPageOrdersByWholeKey(t *testing.T) {
	d, err := NewDir(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	// 目录名 u 排在 u-2 前面，完整键中连字符却在斜杠前面。
	keys := []string{"backups/u-2/a.zip", "backups/u/a.zip", "backups/u1/a.zip"}
	for _, key := range keys {
		if err := d.Put(t.Context(), key, strings.NewReader("x"), Info{Size: 1}); err != nil {
			t.Fatal(err)
		}
	}
	after := ""
	for _, key := range keys {
		page, err := d.ListPage(t.Context(), "backups/", after, 1)
		if err != nil || len(page) != 1 || page[0].Key != key {
			t.Fatalf("游标 %q 后应读到 %q，得到 %+v，错误 %v", after, key, page, err)
		}
		after = page[0].Key
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := d.ListPage(ctx, "backups/", "", 1); !errors.Is(err, context.Canceled) {
		t.Fatalf("取消后仍继续列举，错误 %v", err)
	}
}

// TestDirListPageBoundaries 核对分页的边界：limit 不大于 0 时返回空页且不列举，
// after 超过最后一个键时没有下一页，键按升序返回，前缀非法时沿用 List 的错误。
func TestDirListPageBoundaries(t *testing.T) {
	d, err := NewDir(t.TempDir())
	if err != nil {
		t.Fatalf("NewDir: %v", err)
	}
	ctx := t.Context()
	for _, key := range []string{"backups/u1/b3.zip", "backups/u1/b1.zip", "backups/u1/b2.zip"} {
		if err := d.Put(ctx, key, strings.NewReader("x"), Info{Size: 1}); err != nil {
			t.Fatalf("Put(%q): %v", key, err)
		}
	}
	for _, limit := range []int{0, -3} {
		page, err := d.ListPage(ctx, "backups/", "", limit)
		if err != nil || page != nil {
			t.Fatalf("limit=%d 应返回空页: %+v, %v", limit, page, err)
		}
	}
	page, err := d.ListPage(ctx, "backups/", "", 10)
	if err != nil || len(page) != 3 {
		t.Fatalf("整份列举 = %+v, %v", page, err)
	}
	for i := 1; i < len(page); i++ {
		if page[i-1].Key >= page[i].Key {
			t.Fatalf("分页结果应按键升序: %+v", page)
		}
	}
	if page, err = d.ListPage(ctx, "backups/", page[2].Key, 10); err != nil || len(page) != 0 {
		t.Fatalf("最后一个键之后应没有下一页: %+v, %v", page, err)
	}
	page, err = d.ListPage(ctx, "backups/", "backups/u1/b1.zip", 2)
	if err != nil || len(page) != 2 || page[0].Key != "backups/u1/b2.zip" {
		t.Fatalf("after 之后的第一页 = %+v, %v", page, err)
	}
	if _, err := d.ListPage(ctx, "", "", 5); err == nil {
		t.Fatal("空前缀应被拒绝")
	}
	if _, err := d.ListPage(ctx, "../", "", 5); err == nil {
		t.Fatal("越界前缀应被拒绝")
	}
}

// TestDirPingDetectsMissingRoot 核对就绪检查能发现根目录被删掉或被换成普通文件。
func TestDirPingDetectsMissingRoot(t *testing.T) {
	root := filepath.Join(t.TempDir(), "objects")
	d, err := NewDir(root)
	if err != nil {
		t.Fatalf("NewDir: %v", err)
	}
	if err := d.Ping(t.Context()); err != nil {
		t.Fatalf("根目录存在时 Ping 应通过: %v", err)
	}
	if err := os.RemoveAll(root); err != nil {
		t.Fatalf("删根目录: %v", err)
	}
	if err := d.Ping(t.Context()); err == nil {
		t.Fatal("根目录不存在时 Ping 应失败")
	}
	if err := os.WriteFile(root, []byte("not-a-dir"), 0o600); err != nil {
		t.Fatalf("把根目录换成文件: %v", err)
	}
	if err := d.Ping(t.Context()); err == nil || !strings.Contains(err.Error(), "不是目录") {
		t.Fatalf("根目录被换成文件时应报不是目录: %v", err)
	}
}

// TestNewDirRejectsRootThatIsAFile 核对根目录路径已被普通文件占用时报错，而不是把
// 对象写到文件旁边。
func TestNewDirRejectsRootThatIsAFile(t *testing.T) {
	root := filepath.Join(t.TempDir(), "objects")
	if err := os.WriteFile(root, []byte("x"), 0o600); err != nil {
		t.Fatalf("准备占位文件: %v", err)
	}
	if _, err := NewDir(root); err == nil {
		t.Fatal("根目录是文件时 NewDir 应失败")
	}
}
