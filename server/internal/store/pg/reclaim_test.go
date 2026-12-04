package pg

import (
	"bytes"
	"context"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

// TestPostgresReclaimOrphanRechecksState 守住回收前的复核：调用方拿到待回收列表
// 之后，哈希可能已经成为当前快照指针、被资产引用重新使用，或标记已经被清除；
// 这三种情况都不能删字节与索引行。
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
	if _, err := st.pool.Exec(ctx, `INSERT INTO sync_state (user_id, head) VALUES ($1, 1)`, "u1"); err != nil {
		t.Fatalf("insert state: %v", err)
	}
	if _, err := st.pool.Exec(ctx,
		`INSERT INTO attachment (user_id, sha256, size, orphaned_at) VALUES ($1, $2, 1, now())`,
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

	// 当前快照指针：回收跳过，字节与索引都保留。
	if _, err := st.pool.Exec(ctx,
		`UPDATE sync_state SET snapshot_seq = 1, snapshot_sha256 = $2 WHERE user_id = $1`, "u1", sha); err != nil {
		t.Fatalf("set snapshot: %v", err)
	}
	if err := st.ReclaimOrphan(ctx, "u1", sha); err != nil {
		t.Fatalf("reclaim current pointer: %v", err)
	}
	if !objectExists() || rowCount() != 1 {
		t.Fatal("当前快照指针的附件不应被回收")
	}

	// 资产引用重新使用：同样跳过。
	if _, err := st.pool.Exec(ctx, `UPDATE sync_state SET snapshot_seq = NULL, snapshot_sha256 = NULL WHERE user_id = $1`, "u1"); err != nil {
		t.Fatalf("clear snapshot: %v", err)
	}
	if _, err := st.pool.Exec(ctx,
		`INSERT INTO sync_asset_ref (user_id, sha256) VALUES ($1, $2)`, "u1", sha); err != nil {
		t.Fatalf("insert asset ref: %v", err)
	}
	if err := st.ReclaimOrphan(ctx, "u1", sha); err != nil {
		t.Fatalf("reclaim referenced: %v", err)
	}
	if !objectExists() || rowCount() != 1 {
		t.Fatal("仍被资产引用的附件不应被回收")
	}

	// 标记已经清除：不再回收。
	if _, err := st.pool.Exec(ctx, `DELETE FROM sync_asset_ref WHERE user_id = $1`, "u1"); err != nil {
		t.Fatalf("delete asset ref: %v", err)
	}
	if _, err := st.pool.Exec(ctx,
		`UPDATE attachment SET orphaned_at = NULL WHERE user_id = $1 AND sha256 = $2`, "u1", sha); err != nil {
		t.Fatalf("clear orphan mark: %v", err)
	}
	if err := st.ReclaimOrphan(ctx, "u1", sha); err != nil {
		t.Fatalf("reclaim cleared mark: %v", err)
	}
	if !objectExists() || rowCount() != 1 {
		t.Fatal("标记已清除的附件不应被回收")
	}

	// 重新标记之后正常回收。
	if _, err := st.pool.Exec(ctx,
		`UPDATE attachment SET orphaned_at = now() WHERE user_id = $1 AND sha256 = $2`, "u1", sha); err != nil {
		t.Fatalf("remark orphan: %v", err)
	}
	if err := st.ReclaimOrphan(ctx, "u1", sha); err != nil {
		t.Fatalf("reclaim orphan: %v", err)
	}
	if objectExists() || rowCount() != 0 {
		t.Fatal("待回收的附件应删掉字节与索引行")
	}
}
