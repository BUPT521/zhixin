package pg

import (
	"bytes"
	"context"
	"strings"
	"testing"
	"time"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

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
// docs/01 第 1 章把该列列为四列附件引用之一，旧实现误扫了没有附件列的 attempt。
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
