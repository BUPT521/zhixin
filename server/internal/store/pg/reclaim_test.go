package pg

import (
	"bytes"
	"context"
	"errors"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
	"github.com/BUPT521/zhixin/server/internal/store/db"
	"github.com/BUPT521/zhixin/server/internal/syncsvc"
)

func TestPushChecksOnlyWinningAttachmentReferencesForCurrentUser(t *testing.T) {
	st := newTestStore(t)
	ctx := t.Context()
	for _, id := range []string{"phone", "other"} {
		if err := createAccount(ctx, st, auth.User{ID: id, PasswordHash: "h"}, id+"@example.test"); err != nil {
			t.Fatal(err)
		}
	}
	sha := strings.Repeat("a", 64)
	bs := NewBlobStore(st)
	if _, err := bs.Reserve(ctx, "other", sha, 1, 0); err != nil {
		t.Fatal(err)
	}
	if err := bs.Save(ctx, "other", sha, 1, strings.NewReader("x")); err != nil {
		t.Fatal(err)
	}
	now := time.Now().UTC()
	picture := syncsvc.RowInput{
		TableName: "attempt", RowID: "answer", UpdatedAt: now,
		Payload: rawJSON(`{"image_hashes_json":["` + sha + `"]}`),
	}
	if _, err := st.Push(ctx, "phone", 1, []syncsvc.RowInput{picture}, ""); !errors.Is(err, syncsvc.ErrAttachmentNotReady) {
		t.Fatalf("另一账号持有的图片不能用于本次作答：%v", err)
	}
	deleted := now.Add(time.Second)
	tombstone := syncsvc.RowInput{TableName: "attempt", RowID: "answer", UpdatedAt: deleted, DeletedAt: &deleted}
	// 同批先写入图片、随后删除，再次提交旧版时仍以墓碑为准。
	rows := []syncsvc.RowInput{picture, tombstone, picture}
	pushed, err := st.Push(ctx, "phone", 1, rows, "")
	if err != nil || pushed.Head != 2 || pushed.Results[2].Applied {
		t.Fatalf("已被墓碑替换的作答不需要补传图片：%+v %v", pushed, err)
	}
	rebuilt, err := st.Rebaseline(ctx, "phone", syncsvc.State{Head: 2, Generation: 1}, rows, "")
	if err != nil || rebuilt.Head != 1 || rebuilt.Generation != 2 {
		t.Fatalf("重建只需核对去重后的最终版本：%+v %v", rebuilt, err)
	}
}

// TestPostgresReclaimOrphanRechecksState 守住回收前的复核：调用方拿到待回收列表
// 之后，哈希可能已在活跃 sync_row 里重新被引用，或附件创建时间未超出宽限期；
// 两种情况都不能删除字节与索引行。
func TestPostgresReclaimOrphanRechecksState(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "reclaim@b.cn"); err != nil {
		t.Fatalf("create user: %v", err)
	}
	sha := strings.Repeat("a", 64)
	key := objectstore.AttachmentKey("u1", sha)
	if err := st.objects.Put(ctx, key, bytes.NewReader([]byte("x")), objectstore.Info{Size: 1}); err != nil {
		t.Fatalf("put object: %v", err)
	}
	if _, err := st.pool.Exec(ctx, `INSERT INTO sync_account (user_id, head) VALUES ($1, 1)`, "u1"); err != nil {
		t.Fatalf("insert account: %v", err)
	}
	if _, err := st.pool.Exec(ctx,
		`INSERT INTO attachment (user_id, sha256, size, created_at) VALUES ($1, $2, 1, now() - interval '2 days')`,
		"u1", sha); err != nil {
		t.Fatalf("insert attachment: %v", err)
	}
	objectExists := func() bool {
		_, err := st.objects.Stat(ctx, key)
		return err == nil
	}
	rowCount := func() int {
		var n int
		if err := st.pool.QueryRow(ctx,
			`SELECT count(*) FROM attachment WHERE user_id = $1 AND sha256 = $2`, "u1", sha).Scan(&n); err != nil {
			t.Fatalf("count rows: %v", err)
		}
		return n
	}

	cutoff := time.Now().UTC().Add(-time.Hour)

	// 仍在活跃材料行里被引用：跳过回收。
	if _, err := st.pool.Exec(ctx,
		`INSERT INTO sync_row (user_id, table_name, row_id, server_seq, updated_at, payload)
		 VALUES ($1, 'material', 'm1', 1, now(), jsonb_build_object('source_file_hash', $2::text))`,
		"u1", sha); err != nil {
		t.Fatalf("insert sync_row ref: %v", err)
	}
	if err := st.ReclaimUnreferencedAttachment(ctx, "u1", sha, cutoff); err != nil {
		t.Fatalf("reclaim referenced: %v", err)
	}
	if !objectExists() || rowCount() != 1 {
		t.Fatal("仍被活跃 sync_row 引用的附件不应被回收")
	}

	// 将材料行设为墓碑，但截止时间早于创建时间（宽限期内）：同样不回收。
	if _, err := st.pool.Exec(ctx,
		`UPDATE sync_row SET deleted_at = now(), payload = NULL WHERE user_id = $1 AND row_id = 'm1'`, "u1"); err != nil {
		t.Fatalf("tombstone sync_row: %v", err)
	}
	if err := st.ReclaimUnreferencedAttachment(ctx, "u1", sha, time.Now().UTC().Add(-72*time.Hour)); err != nil {
		t.Fatalf("reclaim within grace: %v", err)
	}
	if !objectExists() || rowCount() != 1 {
		t.Fatal("未超宽限期的附件不应被回收")
	}

	// 超过宽限期且无活跃引用：删除对象与索引行。
	if err := st.ReclaimUnreferencedAttachment(ctx, "u1", sha, cutoff); err != nil {
		t.Fatalf("reclaim unreferenced: %v", err)
	}
	if objectExists() || rowCount() != 0 {
		t.Fatal("超宽限期且未被引用的附件应删掉字节与索引行")
	}
}

// TestPostgresReclaimKeepsQuestionImageReference 守住题干图片这一列：只有
// question.image_hashes_json 引用的附件不能被当成孤儿回收，墓碑之后才允许删除。
func TestPostgresReclaimKeepsQuestionImageReference(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u2", PasswordHash: "h"}, "question-image@b.cn"); err != nil {
		t.Fatalf("create user: %v", err)
	}
	sha := strings.Repeat("b", 64)
	key := objectstore.AttachmentKey("u2", sha)
	if err := st.objects.Put(ctx, key, bytes.NewReader([]byte("x")), objectstore.Info{Size: 1}); err != nil {
		t.Fatalf("put object: %v", err)
	}
	if _, err := st.pool.Exec(ctx, `INSERT INTO sync_account (user_id, head) VALUES ($1, 1)`, "u2"); err != nil {
		t.Fatalf("insert account: %v", err)
	}
	if _, err := st.pool.Exec(ctx,
		`INSERT INTO attachment (user_id, sha256, size, created_at) VALUES ($1, $2, 1, now() - interval '2 days')`,
		"u2", sha); err != nil {
		t.Fatalf("insert attachment: %v", err)
	}
	hashesJSON := `["` + sha + `"]`
	if _, err := st.pool.Exec(ctx,
		`INSERT INTO sync_row (user_id, table_name, row_id, server_seq, updated_at, payload)
		 VALUES ($1, 'question', 'q1', 1, now(), jsonb_build_object('id', 'q1', 'image_hashes_json', $2::text))`,
		"u2", hashesJSON); err != nil {
		t.Fatalf("insert question ref: %v", err)
	}
	objectExists := func() bool {
		_, err := st.objects.Stat(ctx, key)
		return err == nil
	}
	cutoff := time.Now().UTC().Add(-time.Hour)

	orphans, err := st.UnreferencedAttachmentsBefore(ctx, cutoff, 10)
	if err != nil {
		t.Fatalf("list orphans: %v", err)
	}
	if len(orphans) != 0 {
		t.Fatalf("题干图片仍被引用，不应出现在待回收列表: %+v", orphans)
	}
	if err := st.ReclaimUnreferencedAttachment(ctx, "u2", sha, cutoff); err != nil {
		t.Fatalf("reclaim referenced: %v", err)
	}
	if !objectExists() {
		t.Fatal("仍被 question.image_hashes_json 引用的附件不应被回收")
	}

	// 题目墓碑之后没有活跃行引用，超过宽限期可以回收。
	if _, err := st.pool.Exec(ctx,
		`UPDATE sync_row SET deleted_at = now(), payload = NULL
		 WHERE user_id = $1 AND table_name = 'question' AND row_id = 'q1'`, "u2"); err != nil {
		t.Fatalf("tombstone question: %v", err)
	}
	orphans, err = st.UnreferencedAttachmentsBefore(ctx, cutoff, 10)
	if err != nil {
		t.Fatalf("list orphans after tombstone: %v", err)
	}
	if len(orphans) != 1 || orphans[0].SHA256 != sha {
		t.Fatalf("题目墓碑后应列出该附件: %+v", orphans)
	}
	if err := st.ReclaimUnreferencedAttachment(ctx, "u2", sha, cutoff); err != nil {
		t.Fatalf("reclaim unreferenced: %v", err)
	}
	if objectExists() {
		t.Fatal("题目墓碑且超过宽限期的附件应被回收")
	}
}

type blockingRemoveStore struct {
	objectstore.Store
	entered chan struct{}
	release chan struct{}
	once    sync.Once
}

func (b *blockingRemoveStore) Remove(ctx context.Context, key string) error {
	b.once.Do(func() { close(b.entered) })
	select {
	case <-b.release:
	case <-ctx.Done():
		return ctx.Err()
	}
	return b.Store.Remove(ctx, key)
}

func TestBlobReleaseGenerationPreservesRenewedReservation(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "gen@b.cn"); err != nil {
		t.Fatalf("create user: %v", err)
	}
	bs := NewBlobStore(st)
	sha := strings.Repeat("c", 64)

	used1, gen1, err := bs.ReserveWithGeneration(ctx, "u1", sha, 10, 100)
	if err != nil || used1 != 10 || gen1 != 1 {
		t.Fatalf("first reserve: used=%d gen=%d err=%v", used1, gen1, err)
	}
	used2, gen2, err := bs.ReserveWithGeneration(ctx, "u1", sha, 10, 100)
	if err != nil || used2 != 10 || gen2 != 2 {
		t.Fatalf("second reserve: used=%d gen=%d err=%v", used2, gen2, err)
	}

	// 旧代次失败回滚不能删除已被并发重传续期的新代次索引行。
	if err := bs.ReleaseGeneration(ctx, "u1", sha, gen1); err != nil {
		t.Fatalf("release stale generation: %v", err)
	}
	if used, err := bs.Used(ctx, "u1"); err != nil || used != 10 {
		t.Fatalf("stale release dropped renewed row: used=%d err=%v", used, err)
	}

	// 最新代次失败回滚应正常删除索引行并释放配额。
	if err := bs.ReleaseGeneration(ctx, "u1", sha, gen2); err != nil {
		t.Fatalf("release current generation: %v", err)
	}
	if used, err := bs.Used(ctx, "u1"); err != nil || used != 0 {
		t.Fatalf("current release should free quota: used=%d err=%v", used, err)
	}
}

func TestReclaimRespectsRenewedReservationAndSerializesWithRenew(t *testing.T) {
	mem := objectstore.NewMemory()
	blocked := &blockingRemoveStore{
		Store:   mem,
		entered: make(chan struct{}),
		release: make(chan struct{}),
	}
	st := newTestStoreWith(t, blocked)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "reclaim-gen@b.cn"); err != nil {
		t.Fatalf("create user: %v", err)
	}
	bs := NewBlobStore(st)
	sha := strings.Repeat("d", 64)
	key := objectstore.AttachmentKey("u1", sha)
	if err := mem.Put(ctx, key, bytes.NewReader([]byte("x")), objectstore.Info{Size: 1}); err != nil {
		t.Fatalf("put object: %v", err)
	}
	if _, err := st.pool.Exec(ctx,
		`INSERT INTO attachment (user_id, sha256, size, created_at) VALUES ($1, $2, 1, now() - interval '2 days')`,
		"u1", sha); err != nil {
		t.Fatalf("insert attachment: %v", err)
	}

	// 重传续期刷新 created_at 后，回收任务不得误删对象与索引行。
	if _, _, err := bs.ReserveWithGeneration(ctx, "u1", sha, 1, 10); err != nil {
		t.Fatalf("renew attachment: %v", err)
	}
	cutoff := time.Now().UTC().Add(-time.Hour)
	if err := st.ReclaimUnreferencedAttachment(ctx, "u1", sha, cutoff); err != nil {
		t.Fatalf("reclaim after renew: %v", err)
	}
	if _, err := mem.Stat(ctx, key); err != nil {
		t.Fatalf("re-uploaded attachment should survive reclaim: %v", err)
	}

	// 重新老化后启动回收，阻塞在对象删除阶段；并发 Reserve 必须等待回收提交，
	// 随后新建代次为 1 的索引行而不是被回收事务删掉。
	if _, err := st.pool.Exec(ctx,
		`UPDATE attachment SET created_at = now() - interval '2 days' WHERE user_id = $1 AND sha256 = $2`,
		"u1", sha); err != nil {
		t.Fatalf("age attachment: %v", err)
	}

	reclaimErr := make(chan error, 1)
	go func() {
		reclaimErr <- st.ReclaimUnreferencedAttachment(ctx, "u1", sha, cutoff)
	}()
	<-blocked.entered

	reserveDone := make(chan struct{})
	var newGen int64
	var reserveErr error
	go func() {
		defer close(reserveDone)
		_, newGen, reserveErr = bs.ReserveWithGeneration(ctx, "u1", sha, 1, 10)
	}()

	select {
	case <-reserveDone:
		t.Fatal("ReserveWithGeneration should block until reclaim commits")
	case <-time.After(100 * time.Millisecond):
	}

	close(blocked.release)
	if err := <-reclaimErr; err != nil {
		t.Fatalf("reclaim: %v", err)
	}
	<-reserveDone
	if reserveErr != nil {
		t.Fatalf("reserve after reclaim: %v", reserveErr)
	}
	if newGen != 1 {
		t.Fatalf("expected fresh generation 1 after reclaim removed old row, got %d", newGen)
	}
	if used, err := bs.Used(ctx, "u1"); err != nil || used != 1 {
		t.Fatalf("expected quota 1 after re-reserve, got %d err=%v", used, err)
	}
}

func TestSyncRowAssetsFollowReplacement(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "assets@b.cn"); err != nil {
		t.Fatal(err)
	}
	exec := func(sql string, args ...any) {
		t.Helper()
		if _, err := st.pool.Exec(ctx, sql, args...); err != nil {
			t.Fatal(err)
		}
	}
	a, b, c := strings.Repeat("a", 64), strings.Repeat("b", 64), strings.Repeat("c", 64)
	exec(`INSERT INTO sync_row(user_id,table_name,row_id,server_seq,updated_at,deleted_at,payload)
 VALUES ('u1','material_page','p',1,now(),NULL,jsonb_build_object(
 'image_hash',$1::text,'future_hashes_json',$2::text,'extra_hashes_json',jsonb_build_array($1::text,42),
 'bad_hashes_json','[invalid','nested',jsonb_build_object('preview_hash',$3::text))),
 ('u1','question','q',2,now(),now(),jsonb_build_object('image_hash',$3::text))`, a, `["`+b+`","`+b+`"]`, c)
	check := func(want string) {
		t.Helper()
		var got string
		if err := st.pool.QueryRow(ctx, `SELECT coalesce(string_agg(sha256,',' ORDER BY sha256),'') FROM sync_row_asset`).Scan(&got); err != nil || got != want {
			t.Fatalf("refs %q want %q: %v", got, want, err)
		}
	}
	check(a + "," + b)
	exec(`INSERT INTO sync_row(user_id,table_name,row_id,server_seq,updated_at,payload)
        SELECT 'u1',t,'extra',5,now(),jsonb_build_object('image_hashes_json',jsonb_build_array($1::text))
        FROM unnest(ARRAY['material','material_page','question','attempt','message',
        'tag','setting','conversation','plan_item','memory','link']) AS x(t)`, c)
	var tables string
	if err := st.pool.QueryRow(ctx, `SELECT string_agg(table_name,',' ORDER BY table_name)
        FROM sync_row_asset WHERE row_id='extra'`).Scan(&tables); err != nil || tables != "attempt,material,material_page,message,question" {
		t.Fatalf("attachment tables %q: %v", tables, err)
	}
	exec("UPDATE sync_row SET deleted_at=now(),payload=NULL WHERE row_id='extra'")
	check(a + "," + b)
	update := func(seq int64, payload string) {
		w, err := syncWrite("u1", seq, syncsvc.RowInput{TableName: "material_page", RowID: "p", UpdatedAt: time.Now(), Payload: []byte(payload)})
		if err != nil {
			t.Fatal(err)
		}
		if err := st.q.UpsertSyncRow(ctx, []db.UpsertSyncRowParams{w}).Close(); err != nil {
			t.Fatal(err)
		}
	}
	update(3, `{"title":"edit"}`)
	check("")
	update(4, `{"image_hash":null,"extra_hashes_json":[],"future_hashes_json":["`+c+`"]}`)
	check(c)
	exec("DELETE FROM sync_row WHERE user_id='u1'")
	check("")
	exec("ALTER TABLE sync_row DISABLE TRIGGER sync_row_assets_after_write")
	if err := st.CheckSchema(ctx); err == nil {
		t.Fatal("disabled trigger accepted")
	}
}
