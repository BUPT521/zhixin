package pg

import (
	"context"
	"testing"
)

// TestReencryptProviderKey 核对主密钥轮换时的条件更新：库里仍是旧密文才替换并
// 返回 true，密文已经被后台改过时返回 false 且不动新密文，来源不存在也是 false。
func TestReencryptProviderKey(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	for id, sealed := range map[string]string{
		"rotate":  "v2:OLD",
		"changed": "v2:EDITED",
	} {
		if _, err := st.pool.Exec(ctx,
			`INSERT INTO llm_provider (id, base_url, api_key_sealed) VALUES ($1, 'https://api.example.test/v1', $2)`,
			id, sealed); err != nil {
			t.Fatalf("seed %s: %v", id, err)
		}
	}
	sealedOf := func(id string) string {
		t.Helper()
		var sealed string
		if err := st.pool.QueryRow(ctx, `SELECT api_key_sealed FROM llm_provider WHERE id = $1`, id).Scan(&sealed); err != nil {
			t.Fatalf("读取 %s 的密文: %v", id, err)
		}
		return sealed
	}

	updated, err := st.ReencryptProviderKey(ctx, "rotate", "v2:OLD", "v2:NEW")
	if err != nil || !updated {
		t.Fatalf("旧密文仍匹配时应替换：updated=%v err=%v", updated, err)
	}
	if got := sealedOf("rotate"); got != "v2:NEW" {
		t.Fatalf("替换之后应读到新密文，得到 %q", got)
	}
	// 同一个旧密文再试一次：已经换成新密文，条件不再成立。
	if updated, err = st.ReencryptProviderKey(ctx, "rotate", "v2:OLD", "v2:NEWER"); err != nil || updated {
		t.Fatalf("密文已经换过时不应再更新：updated=%v err=%v", updated, err)
	}
	if got := sealedOf("rotate"); got != "v2:NEW" {
		t.Fatalf("重复轮换不应改动密文，得到 %q", got)
	}
	// 后台在这期间保存了新 key：用旧密文重加密必须放弃，不能覆盖。
	if updated, err = st.ReencryptProviderKey(ctx, "changed", "v2:OLD", "v2:WRONG"); err != nil || updated {
		t.Fatalf("密文已被改过时不应更新：updated=%v err=%v", updated, err)
	}
	if got := sealedOf("changed"); got != "v2:EDITED" {
		t.Fatalf("不应覆盖后台保存的新密文，得到 %q", got)
	}
	if updated, err = st.ReencryptProviderKey(ctx, "absent", "v2:OLD", "v2:NEW"); err != nil || updated {
		t.Fatalf("来源不存在时应返回 false 而不报错：updated=%v err=%v", updated, err)
	}
}
