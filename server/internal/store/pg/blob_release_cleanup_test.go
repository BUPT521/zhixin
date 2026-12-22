package pg

import (
	"bytes"
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/blobs"
	"github.com/BUPT521/zhixin/server/internal/objectstore"
)

// TestBlobReleaseWithoutBytesDropsIndex 核对不带代次的失败回滚：对象字节确实
// 不存在时删掉索引行并释放配额，重复回滚保持幂等；字节已经写进去时保留索引。
func TestBlobReleaseWithoutBytesDropsIndex(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "release@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	bs := NewBlobStore(st)
	withBytes := strings.Repeat("a", 64)
	withoutBytes := strings.Repeat("b", 64)
	for sha, body := range map[string]string{withBytes: "keep", withoutBytes: ""} {
		if _, err := bs.Reserve(ctx, "u1", sha, 4, 0); err != nil {
			t.Fatalf("reserve %s: %v", sha, err)
		}
		if body != "" {
			if err := bs.Save(ctx, "u1", sha, int64(len(body)), bytes.NewReader([]byte(body))); err != nil {
				t.Fatalf("save %s: %v", sha, err)
			}
		}
	}
	if used, err := bs.Used(ctx, "u1"); err != nil || used != 8 {
		t.Fatalf("两行索引应占 8 字节：%d %v", used, err)
	}

	// 字节在：索引行保留，配额不变。
	if err := bs.Release(ctx, "u1", withBytes, 4); err != nil {
		t.Fatalf("release with bytes: %v", err)
	}
	if used, err := bs.Used(ctx, "u1"); err != nil || used != 8 {
		t.Fatalf("字节存在时回滚不应删索引：%d %v", used, err)
	}
	// 字节不在：删索引并释放配额。
	if err := bs.Release(ctx, "u1", withoutBytes, 4); err != nil {
		t.Fatalf("release without bytes: %v", err)
	}
	if used, err := bs.Used(ctx, "u1"); err != nil || used != 4 {
		t.Fatalf("字节不存在时回滚应释放这 4 字节：%d %v", used, err)
	}
	// 已经回滚过的再回滚一次：不报错，也不影响别的行。
	if err := bs.Release(ctx, "u1", withoutBytes, 4); err != nil {
		t.Fatalf("重复回滚不应报错：%v", err)
	}
	if used, err := bs.Used(ctx, "u1"); err != nil || used != 4 {
		t.Fatalf("重复回滚不应改动配额：%d %v", used, err)
	}
}

// TestBlobReleaseGenerationGuards 核对带代次的回滚：代次必须为正；字节已存在
// 或代次不匹配时保留索引，只有字节不存在且代次匹配才删除索引并释放配额。
func TestBlobReleaseGenerationGuards(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "generation@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	bs := NewBlobStore(st)
	sha := strings.Repeat("c", 64)

	if err := bs.ReleaseGeneration(ctx, "u1", sha, 0); err == nil {
		t.Fatal("代次为 0 时应报错")
	}
	if err := bs.ReleaseGeneration(ctx, "u1", sha, -3); err == nil {
		t.Fatal("负代次应报错")
	}
	if _, gen, err := bs.ReserveWithGeneration(ctx, "u1", sha, 6, 100); err != nil || gen != 1 {
		t.Fatalf("首次预留：gen=%d err=%v", gen, err)
	}
	// 代次不匹配（字节也不在）：保留索引行，留给重传。
	if err := bs.ReleaseGeneration(ctx, "u1", sha, 2); err != nil {
		t.Fatalf("代次不匹配不应报错：%v", err)
	}
	if used, err := bs.Used(ctx, "u1"); err != nil || used != 6 {
		t.Fatalf("代次不匹配时索引应保留：%d %v", used, err)
	}
	// 字节写进去之后，即使代次匹配也保留索引。
	if err := bs.Save(ctx, "u1", sha, 6, bytes.NewReader([]byte("six!!!"))); err != nil {
		t.Fatalf("save: %v", err)
	}
	if err := bs.ReleaseGeneration(ctx, "u1", sha, 1); err != nil {
		t.Fatalf("字节存在时回滚不应报错：%v", err)
	}
	if used, err := bs.Used(ctx, "u1"); err != nil || used != 6 {
		t.Fatalf("字节存在时回滚不应删索引：%d %v", used, err)
	}
	// 字节被清掉之后，代次匹配的回滚删除索引并释放配额。
	if err := st.objects.Remove(ctx, objectstore.AttachmentKey("u1", sha)); err != nil {
		t.Fatalf("remove bytes: %v", err)
	}
	if err := bs.ReleaseGeneration(ctx, "u1", sha, 1); err != nil {
		t.Fatalf("代次匹配应删除索引：%v", err)
	}
	if used, err := bs.Used(ctx, "u1"); err != nil || used != 0 {
		t.Fatalf("删除索引之后配额应归零：%d %v", used, err)
	}
}

// TestBlobReserveErrorsAndNotFound 核对预留的拒绝路径与缺失映射：账号不存在时
// 报错而不是建索引；超过上限时返回 StorageFullError 且不写行；读不到的附件与
// 字节都映射成 blobs.ErrNotFound。
func TestBlobReserveErrorsAndNotFound(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "reserve@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	bs := NewBlobStore(st)

	if _, err := bs.Reserve(ctx, "ghost", strings.Repeat("d", 64), 1, 10); err == nil {
		t.Fatal("账号不存在时预留应报错")
	}
	sha := strings.Repeat("e", 64)
	if _, err := bs.Reserve(ctx, "u1", sha, 8, 10); err != nil {
		t.Fatalf("预留 8 字节：%v", err)
	}
	full := strings.Repeat("f", 64)
	var tooFull *blobs.StorageFullError
	if _, err := bs.Reserve(ctx, "u1", full, 4, 10); !errors.As(err, &tooFull) || tooFull.Used != 8 || tooFull.Limit != 10 {
		t.Fatalf("超过上限应返回 StorageFullError：%+v %v", tooFull, err)
	}
	// 被拒绝的那次不写索引行。
	var rows int
	if err := st.pool.QueryRow(ctx, `SELECT count(*) FROM attachment WHERE user_id = 'u1' AND sha256 = $1`, full).Scan(&rows); err != nil || rows != 0 {
		t.Fatalf("超过上限时不应写索引行：%d %v", rows, err)
	}

	if _, err := bs.Stat(ctx, "u1", full); !errors.Is(err, blobs.ErrNotFound) {
		t.Fatalf("没有字节时 Stat 应返回 ErrNotFound：%v", err)
	}
	if _, _, err := bs.Open(ctx, "u1", full); !errors.Is(err, blobs.ErrNotFound) {
		t.Fatalf("没有字节时 Open 应返回 ErrNotFound：%v", err)
	}
	if used, err := bs.Used(ctx, "ghost"); err != nil || used != 0 {
		t.Fatalf("没有附件的账号应为 0：%d %v", used, err)
	}
}
