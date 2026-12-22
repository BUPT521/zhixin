package pg

import (
	"context"
	"errors"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/auth"
)

// TestRevokeAllKeys 核对一次撤销账号的全部密钥：只算还生效的，重复撤销返回 0，
// 别的账号的密钥不受影响，撤销之后按摘要都查不到、列表仍保留已撤销的行。
func TestRevokeAllKeys(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	for _, id := range []string{"u1", "u2"} {
		if err := createAccount(ctx, st, auth.User{ID: id, PasswordHash: "h"}, id+"@b.cn"); err != nil {
			t.Fatalf("user %s: %v", id, err)
		}
	}
	for i, key := range []auth.APIKey{
		{ID: "k1", UserID: "u1", Name: "一", Prefix: "zx_One00000"},
		{ID: "k2", UserID: "u1", Name: "二", Prefix: "zx_Two00000"},
		{ID: "k3", UserID: "u2", Name: "别家", Prefix: "zx_Other0000"},
	} {
		if err := st.CreateKey(ctx, key, "hash-"+key.ID, 10); err != nil {
			t.Fatalf("create key %d: %v", i, err)
		}
	}
	// u2 的那把先自己撤销，撤销之后 u1 的全量撤销不应再数到它。
	if err := st.RevokeKey(ctx, "u2", "k3"); err != nil {
		t.Fatalf("revoke k3: %v", err)
	}

	revoked, err := st.RevokeAllKeys(ctx, "u1")
	if err != nil || revoked != 2 {
		t.Fatalf("u1 的两把有效密钥应都撤销：revoked=%d err=%v", revoked, err)
	}
	if revoked, err = st.RevokeAllKeys(ctx, "u1"); err != nil || revoked != 0 {
		t.Fatalf("重复全量撤销应返回 0：revoked=%d err=%v", revoked, err)
	}
	for _, keyHash := range []string{"hash-k1", "hash-k2"} {
		if _, err := st.KeyByHash(ctx, keyHash); !errors.Is(err, auth.ErrNotFound) {
			t.Fatalf("撤销之后 %s 应查不到：%v", keyHash, err)
		}
	}
	keys, err := st.KeysByUser(ctx, "u1")
	if err != nil || len(keys) != 2 {
		t.Fatalf("列表应保留两行：%+v %v", keys, err)
	}
	for _, key := range keys {
		if !key.Revoked || key.RevokedAt.IsZero() {
			t.Fatalf("两行都应标成已撤销并带撤销时间：%+v", key)
		}
	}
	// 别的账号不受影响。
	if keys, err = st.KeysByUser(ctx, "u2"); err != nil || len(keys) != 1 || !keys[0].Revoked {
		t.Fatalf("u2 的密钥只被自己的撤销改动：%+v %v", keys, err)
	}
}

// TestCreateKeyLimitCountsOnlyActive 核对签发上限只数还生效的密钥：撤销之后空出
// 名额可以再签发；账号不存在时由外键拒绝，不返回“超出上限”。
func TestCreateKeyLimitCountsOnlyActive(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	if err := createAccount(ctx, st, auth.User{ID: "u1", PasswordHash: "h"}, "limit@b.cn"); err != nil {
		t.Fatalf("user: %v", err)
	}
	if err := st.CreateKey(ctx, auth.APIKey{ID: "k1", UserID: "u1", Prefix: "zx_First0000"}, "hash-k1", 1); err != nil {
		t.Fatalf("第一把：%v", err)
	}
	if err := st.CreateKey(ctx, auth.APIKey{ID: "k2", UserID: "u1", Prefix: "zx_Second000"}, "hash-k2", 1); !errors.Is(err, auth.ErrKeyLimit) {
		t.Fatalf("上限为 1 时第二把应是 ErrKeyLimit：%v", err)
	}
	if err := st.RevokeKey(ctx, "u1", "k1"); err != nil {
		t.Fatalf("revoke: %v", err)
	}
	if err := st.CreateKey(ctx, auth.APIKey{ID: "k2", UserID: "u1", Prefix: "zx_Second000"}, "hash-k2", 1); err != nil {
		t.Fatalf("撤销之后空出的名额应能再签发：%v", err)
	}

	unknown := st.CreateKey(ctx, auth.APIKey{ID: "k3", UserID: "ghost", Prefix: "zx_Ghost0000"}, "hash-k3", 1)
	if unknown == nil || errors.Is(unknown, auth.ErrKeyLimit) {
		t.Fatalf("账号不存在时应返回外键错误而不是上限错误：%v", unknown)
	}
}
