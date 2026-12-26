package pg

import (
	"bytes"
	"context"
	_ "embed"
	"errors"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/blobs"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

//go:embed upgrade_attachment_ready.sql
var upgradeAttachmentReady string

func TestBlobDeleteUserRemovesOnlyOwnedStagingObjects(t *testing.T) {
	st := newTestStore(t)
	ctx := t.Context()
	owned := objectstore.UploadStagingPrefix + "u1/"
	other := objectstore.UploadStagingPrefix + "u10/"
	for _, prefix := range []string{owned, other} {
		for _, name := range []string{"session.part", "session.check"} {
			if err := st.objects.Put(ctx, prefix+name, strings.NewReader("data"), objectstore.Info{Size: 4}); err != nil {
				t.Fatal(err)
			}
		}
	}
	bs := NewBlobStore(st)
	for range 2 {
		if err := bs.DeleteUser(ctx, "u1"); err != nil {
			t.Fatal(err)
		}
	}
	for _, name := range []string{"session.part", "session.check"} {
		if _, err := st.objects.Stat(ctx, owned+name); !errors.Is(err, objectstore.ErrNotFound) {
			t.Fatalf("owned %s remained: %v", name, err)
		}
		if _, err := st.objects.Stat(ctx, other+name); err != nil {
			t.Fatalf("other %s removed: %v", name, err)
		}
	}
}

func TestAttachmentReadyBeforeAndAfterUpgrade(t *testing.T) {
	st := newTestStore(t)
	ctx := t.Context()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "ready@b.cn"); err != nil {
		t.Fatal(err)
	}
	bs := NewBlobStore(st)
	has := strings.Repeat("a", 64)
	pending := strings.Repeat("b", 64)
	shas := []string{has, pending}
	for _, sha := range shas {
		if _, err := bs.Reserve(ctx, "u1", sha, 4, 8); err != nil {
			t.Fatal(err)
		}
	}
	if found, err := bs.ExistsBatch(ctx, "u1", shas); err != nil || len(found) != 0 {
		t.Fatalf("uncommitted objects: %v %v", found, err)
	}
	if err := bs.Save(ctx, "u1", has, 4, strings.NewReader("data")); err != nil {
		t.Fatal(err)
	}
	check := func() {
		t.Helper()
		if found, err := bs.ExistsBatch(ctx, "u1", shas); err != nil || len(found) != 1 || found[0] != has {
			t.Fatalf("expected one committed object: %v %v", found, err)
		}
		var n int
		if err := st.pool.QueryRow(ctx, "SELECT count(*) FROM attachment WHERE ready").Scan(&n); err != nil || n != 1 {
			t.Fatalf("ready count: %d %v", n, err)
		}
	}
	check()
	if _, err := st.pool.Exec(ctx, "ALTER TABLE attachment DROP COLUMN ready"); err != nil {
		t.Fatal(err)
	}
	if err := st.CheckSchema(ctx); err == nil {
		t.Fatal("old database accepted")
	}
	if _, err := st.pool.Exec(ctx, upgradeAttachmentReady); err != nil {
		t.Fatal(err)
	}
	if err := st.CheckSchema(ctx); err != nil {
		t.Fatal(err)
	}
	check()
}

// TestPostgresBlobListAllKeys 核对附件索引的 ListAllKeys 把每行拼成与对象存储
// 一致的对象键，供备份对账比对 attachments/ 下的对象：多个账号都在，没有索引
// 的遗留对象不会出现在结果里。
func TestPostgresBlobListAllKeys(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	for _, id := range []string{"u1", "u2"} {
		if err := createAccount(ctx, st, auth.User{ID: id, PasswordHash: "h"}, id+"@b.cn"); err != nil {
			t.Fatalf("user %s: %v", id, err)
		}
	}

	bs := NewBlobStore(st)
	shas := map[string]string{
		"u1": strings.Repeat("a", 64),
		"u2": strings.Repeat("b", 64),
	}
	body := []byte("four")
	for userID, sha := range shas {
		if _, err := bs.Reserve(ctx, userID, sha, int64(len(body)), 0); err != nil {
			t.Fatalf("reserve %s: %v", userID, err)
		}
		if err := bs.Save(ctx, userID, sha, int64(len(body)), bytes.NewReader(body)); err != nil {
			t.Fatalf("save %s: %v", userID, err)
		}
	}

	// 字节在、索引没有：这是对账要删的遗留对象，不能出现在结果里。
	orphan := objectstore.AttachmentKey("u1", strings.Repeat("c", 64))
	if err := st.objects.Put(ctx, orphan, bytes.NewReader(body), objectstore.Info{Size: int64(len(body))}); err != nil {
		t.Fatalf("seed orphan: %v", err)
	}

	keys, err := bs.ListAllKeys(ctx)
	if err != nil {
		t.Fatalf("list all keys: %v", err)
	}
	got := make(map[string]bool, len(keys))
	for _, key := range keys {
		got[key] = true
	}
	for userID, sha := range shas {
		want := objectstore.AttachmentKey(userID, sha)
		if !got[want] {
			t.Fatalf("ListAllKeys 缺少 %q，得到 %v", want, keys)
		}
	}
	if got[orphan] {
		t.Fatalf("没有索引的对象不应出现在 ListAllKeys 里: %v", keys)
	}
	if len(keys) != 2 {
		t.Fatalf("ListAllKeys 应返回 2 个键，得到 %v", keys)
	}
}

// TestPostgresBlobFilterLiveKeys 核对分页对账用的附件存在性检查与按页主键批量回查：
// unnest 逐对匹配避免交叉积误判。
func TestPostgresBlobFilterLiveKeys(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	for _, id := range []string{"u1", "u2"} {
		if err := createAccount(ctx, st, auth.User{ID: id, PasswordHash: "h"}, id+"@b.cn"); err != nil {
			t.Fatalf("user %s: %v", id, err)
		}
	}
	bs := NewBlobStore(st)
	if has, err := bs.HasAnyKeys(ctx); err != nil || has {
		t.Fatalf("空库 HasAnyKeys 应为 false，得到 has=%v err=%v", has, err)
	}
	sha1 := strings.Repeat("1", 64)
	sha2 := strings.Repeat("2", 64)
	if _, err := bs.Reserve(ctx, "u1", sha1, 4, 0); err != nil {
		t.Fatal(err)
	}
	if _, err := bs.Reserve(ctx, "u2", sha2, 4, 0); err != nil {
		t.Fatal(err)
	}
	if has, err := bs.HasAnyKeys(ctx); err != nil || !has {
		t.Fatalf("非空库 HasAnyKeys 应为 true，得到 has=%v err=%v", has, err)
	}

	k1 := objectstore.AttachmentKey("u1", sha1)
	swapped := objectstore.AttachmentKey("u1", sha2)
	orphan := objectstore.AttachmentKey("u2", strings.Repeat("3", 64))
	bad := "attachments/u1/"
	live, err := bs.FilterLiveKeys(ctx, []string{k1, swapped, orphan, bad})
	if err != nil {
		t.Fatalf("FilterLiveKeys: %v", err)
	}
	if !live[k1] || live[swapped] || live[orphan] || live[bad] || len(live) != 1 {
		t.Fatalf("FilterLiveKeys 结果异常: %v", live)
	}
}

// TestPostgresStaleAttachmentRows 核对“索引行在、对象存储里没有字节”的反向对账
// 所需的两步：按创建时间列出早于 cutoff 的行，删掉其中一条之后配额回落、
// 行不再出现。晚于 cutoff 的行不会被取到，避免和正在上传的请求抢。
func TestPostgresStaleAttachmentRows(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "u1@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	bs := NewBlobStore(st)
	oldSha := strings.Repeat("d", 64)
	freshSha := strings.Repeat("e", 64)
	for _, sha := range []string{oldSha, freshSha} {
		if _, err := bs.Reserve(ctx, "u1", sha, 8, 0); err != nil {
			t.Fatalf("reserve %s: %v", sha, err)
		}
	}
	if _, err := st.pool.Exec(ctx,
		`UPDATE attachment SET created_at = now() - interval '2 hours' WHERE sha256 = $1`, oldSha); err != nil {
		t.Fatalf("age row: %v", err)
	}

	rows, err := bs.StaleAttachmentRows(ctx, time.Now().Add(-time.Hour), 100)
	if err != nil {
		t.Fatalf("stale rows: %v", err)
	}
	if len(rows) != 1 || rows[0].SHA256 != oldSha || rows[0].UserID != "u1" {
		t.Fatalf("只应列出两小时之前的那一行，得到 %+v", rows)
	}

	if ok, err := bs.DropAttachmentRow(ctx, rows[0]); err != nil || !ok {
		t.Fatalf("drop row: %v", err)
	}
	used, err := bs.Used(ctx, "u1")
	if err != nil {
		t.Fatalf("used: %v", err)
	}
	if used != 8 {
		t.Fatalf("删掉一行之后配额应剩 8，得到 %d", used)
	}
	rows, err = bs.StaleAttachmentRows(ctx, time.Now().Add(-time.Hour), 100)
	if err != nil {
		t.Fatalf("stale rows after drop: %v", err)
	}
	if len(rows) != 0 {
		t.Fatalf("删掉的行不应再被列出，得到 %+v", rows)
	}
}

func TestAttachmentProbeRotatesAcrossRestarts(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "u1@b.cn"); err != nil {
		t.Fatal(err)
	}
	// 同时创建 101 行，只有按主键排在末尾的一行缺少对象。
	if _, err := st.pool.Exec(ctx, `INSERT INTO attachment(user_id,sha256,size,created_at)
 SELECT 'u1',lpad(to_hex(i),64,'0'),1,now()-interval '12 hours' FROM generate_series(1,101) i`); err != nil {
		t.Fatal(err)
	}
	for i := 1; i <= 100; i++ {
		key := objectstore.AttachmentKey("u1", fmt.Sprintf("%064x", i))
		if err := st.objects.Put(ctx, key, strings.NewReader("x"), objectstore.Info{Size: 1}); err != nil {
			t.Fatal(err)
		}
	}
	run := func(want int) {
		t.Helper()
		svc := blobs.NewService(NewBlobStore(st), 1024)
		if n, err := svc.PruneMissingRows(ctx, nil); err != nil || n != want {
			t.Fatalf("pruned %d, want %d: %v", n, want, err)
		}
	}
	run(0)
	// 模拟经过一个维护周期，下一轮应先检查剩下的一行，再从已查行中补足样本。
	if tag, err := st.pool.Exec(ctx, `UPDATE attachment SET probe_at=now()-interval '6 hours' WHERE probe_at IS NOT NULL`); err != nil || tag.RowsAffected() != 100 {
		t.Fatalf("first batch: %v %v", tag, err)
	}
	run(1)
	bs := NewBlobStore(st)
	if used, err := bs.Used(ctx, "u1"); err != nil || used != 100 {
		t.Fatalf("used %d: %v", used, err)
	}
	if found, err := bs.ExistsBatch(ctx, "u1", []string{fmt.Sprintf("%064x", 101)}); err != nil || len(found) != 0 {
		t.Fatalf("missing attachment still indexed: %v %v", found, err)
	}
}

func TestAttachmentProbeRejectsStaleDeletion(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "u1@b.cn"); err != nil {
		t.Fatal(err)
	}
	bs := NewBlobStore(st)
	sha := strings.Repeat("d", 64)
	reserve := func() {
		t.Helper()
		if used, err := bs.Reserve(ctx, "u1", sha, 8, 8); err != nil || used != 8 {
			t.Fatalf("reserve %d: %v", used, err)
		}
	}
	reserve()
	if _, err := st.pool.Exec(ctx, `UPDATE attachment SET created_at=now()-interval '2 hours'`); err != nil {
		t.Fatal(err)
	}
	cutoff := time.Now().Add(-time.Hour)
	rows, err := bs.StaleAttachmentRows(ctx, cutoff, 100)
	if err != nil || len(rows) != 1 {
		t.Fatalf("claim %v: %v", rows, err)
	}
	other := NewBlobStore(st)
	if again, err := other.StaleAttachmentRows(ctx, cutoff, 100); err != nil || len(again) != 0 {
		t.Fatalf("duplicate claim %v: %v", again, err)
	}
	reserve()
	if deleted, err := other.DropAttachmentRow(ctx, rows[0]); err != nil || deleted {
		t.Fatalf("stale delete %v: %v", deleted, err)
	}
	if used, err := bs.Used(ctx, "u1"); err != nil || used != 8 {
		t.Fatalf("used %d: %v", used, err)
	}
}

func TestBlobPresignKeepsOSSContentType(t *testing.T) {
	objects, err := objectstore.NewS3(objectstore.S3Config{Endpoint: "oss-cn-beijing-internal.aliyuncs.com", PublicEndpoint: "oss-cn-beijing.aliyuncs.com", Bucket: "example", AccessKey: "ak", SecretKey: "sk", Region: "cn-beijing", UseSSL: true, PublicUseSSL: true})
	if err != nil {
		t.Fatal(err)
	}
	link, _, ok, err := NewBlobStore(&Store{objects: objects}).PresignGet(t.Context(), "u", strings.Repeat("a", 64))
	if err != nil || !ok || !strings.Contains(link, "X-Amz-Signature=") || strings.Contains(link, "response-content-type") {
		t.Fatalf("unexpected download signing options, ok=%v err=%v", ok, err)
	}
}
