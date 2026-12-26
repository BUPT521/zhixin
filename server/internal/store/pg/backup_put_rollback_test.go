package pg

import (
	"bytes"
	"context"
	"errors"
	"io"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/backup"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

// TestBackupPutRollback 核对先落字节再写元数据的顺序在失败时的收敛：创建时间为
// 零值时连字节都不写；元数据写不进去时（账号行不存在，外键拒绝）把刚写的对象
// 删掉，不留下没有元数据的孤儿字节。
func TestBackupPutRollback(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "put@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	objectOf := func(userID, id string) error {
		_, err := st.objects.Stat(ctx, objectstore.BackupKey(userID, id))
		return err
	}

	// 创建时间为零值：在写字节之前就拒绝。
	if err := st.Put(ctx, "u1", backup.Meta{ID: "zero", Size: 3}, strings.NewReader("zip"), 2); err == nil {
		t.Fatal("创建时间为零值时应报错")
	}
	if err := objectOf("u1", "zero"); !errors.Is(err, objectstore.ErrNotFound) {
		t.Fatalf("创建时间不合法时不应写字节：%v", err)
	}

	// 账号行不存在：字节先写进去了，元数据被外键拒绝，刚写的对象要清掉。
	if err := st.Put(ctx, "ghost", backup.Meta{
		ID: "ghost-1", SHA256: "sha", Size: 3, CreatedAt: time.Now().UTC(),
	}, strings.NewReader("zip"), 2); err == nil {
		t.Fatal("账号不存在时元数据应写入失败")
	}
	if err := objectOf("ghost", "ghost-1"); !errors.Is(err, objectstore.ErrNotFound) {
		t.Fatalf("元数据写入失败时应清掉孤儿字节：%v", err)
	}
	var rows int
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM backup WHERE user_id = 'ghost'`).Scan(&rows); err != nil || rows != 0 {
		t.Fatalf("失败的写入不应留下元数据行：%d %v", rows, err)
	}
}

type backupProbeReader struct {
	io.Reader
	closed bool
}

func (r *backupProbeReader) Close() error {
	r.closed = true
	return nil
}

func TestBackupReaderClosesOnFailure(t *testing.T) {
	for _, cause := range []error{nil, objectstore.ErrNotFound, context.DeadlineExceeded} {
		rc := &backupProbeReader{}
		got, err := checkedBackupReader(10, rc, objectstore.Info{Size: 5}, cause)
		if got != nil || err == nil || !rc.closed {
			t.Fatalf("cause=%v got=%v err=%v closed=%v", cause, got, err, rc.closed)
		}
		if errors.Is(err, backup.ErrNotFound) != (cause == objectstore.ErrNotFound) ||
			errors.Is(err, context.DeadlineExceeded) != (cause == context.DeadlineExceeded) {
			t.Fatalf("cause=%v mapped to %v", cause, err)
		}
	}
}

// TestBackupOpenAndDeleteMissing 核对缺失路径：元数据没有的备份在打开时返回
// backup.ErrNotFound 而不是对象存储的错误；删除不存在的备份同样返回
// ErrNotFound，且不会按调用方给的编号去碰别的账号的对象。
func TestBackupOpenAndDeleteMissing(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	for _, id := range []string{"u1", "u2"} {
		if err := createAccount(ctx, st, auth.User{ID: id, PasswordHash: "h"}, id+"@b.cn"); err != nil {
			t.Fatalf("user %s: %v", id, err)
		}
	}
	body := []byte("zip-b1")
	if err := st.Put(ctx, "u2", backup.Meta{
		ID: "b1", SHA256: "sha-b1", Size: int64(len(body)), SchemaVersion: 43,
		CreatedAt: time.Now().UTC(),
	}, bytes.NewReader(body), 2); err != nil {
		t.Fatalf("seed backup: %v", err)
	}

	if _, _, err := st.Open(ctx, "u1", "b1"); !errors.Is(err, backup.ErrNotFound) {
		t.Fatalf("别的账号的备份应返回 ErrNotFound：%v", err)
	}
	if _, _, err := st.Open(ctx, "u2", "missing"); !errors.Is(err, backup.ErrNotFound) {
		t.Fatalf("不存在的编号应返回 ErrNotFound：%v", err)
	}
	if err := st.Delete(ctx, "u1", "b1"); !errors.Is(err, backup.ErrNotFound) {
		t.Fatalf("删别的账号的备份应返回 ErrNotFound：%v", err)
	}
	// 跨账号删除失败之后，原账号的元数据与字节都还在。
	if _, _, err := st.Open(ctx, "u2", "b1"); err != nil {
		t.Fatalf("原账号的备份不应受影响：%v", err)
	}
	// 正常删除：元数据与字节一起清掉。
	if err := st.Delete(ctx, "u2", "b1"); err != nil {
		t.Fatalf("delete: %v", err)
	}
	if _, err := st.objects.Stat(ctx, objectstore.BackupKey("u2", "b1")); !errors.Is(err, objectstore.ErrNotFound) {
		t.Fatalf("删除之后字节应清掉：%v", err)
	}
	if err := st.Delete(ctx, "u2", "b1"); !errors.Is(err, backup.ErrNotFound) {
		t.Fatalf("重复删除应返回 ErrNotFound：%v", err)
	}
}

// TestBackupPutReadsBackBytes 核对备份字节与元数据的一致性：读回的字节与写入
// 的相同，元数据大小与字段原样落地，超过保留份数的旧备份的字节会被一起删掉。
func TestBackupPutReadsBackBytes(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "roundtrip@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	created := time.Now().UTC().Truncate(time.Microsecond)
	body := []byte("zip-roundtrip")
	meta := backup.Meta{
		ID: "keep", SHA256: "sha-keep", Size: int64(len(body)), SchemaVersion: 43,
		DeviceName: "平板", CreatedAt: created,
	}
	if err := st.Put(ctx, "u1", meta, bytes.NewReader(body), 1); err != nil {
		t.Fatalf("put: %v", err)
	}
	stored, rc, err := st.Open(ctx, "u1", "keep")
	if err != nil {
		t.Fatalf("open: %v", err)
	}
	data, err := io.ReadAll(rc)
	_ = rc.Close()
	if err != nil || !bytes.Equal(data, body) {
		t.Fatalf("读回的字节应与写入一致：%q %v", data, err)
	}
	if stored.ID != "keep" || stored.SHA256 != "sha-keep" || stored.Size != int64(len(body)) ||
		stored.SchemaVersion != 43 || stored.DeviceName != "平板" || !stored.CreatedAt.Equal(created) {
		t.Fatalf("元数据应原样读回：%+v", stored)
	}

	// 再传一份新的，只保留一份，旧的那份字节也要删掉。
	if err := st.Put(ctx, "u1", backup.Meta{
		ID: "newer", SHA256: "sha-newer", Size: 3, SchemaVersion: 43, CreatedAt: created.Add(time.Minute),
	}, strings.NewReader("zip"), 1); err != nil {
		t.Fatalf("put newer: %v", err)
	}
	if _, err := st.objects.Stat(ctx, objectstore.BackupKey("u1", "keep")); !errors.Is(err, objectstore.ErrNotFound) {
		t.Fatalf("被裁掉的旧备份字节应删除：%v", err)
	}
	list, err := st.List(ctx, "u1")
	if err != nil || len(list) != 1 || list[0].ID != "newer" {
		t.Fatalf("只应保留最新一份：%+v %v", list, err)
	}
}
