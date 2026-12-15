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
