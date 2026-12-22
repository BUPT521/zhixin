package pg

import (
	"context"
	"testing"

	"github.com/BUPT521/zhixin/server/internal/auth"
)

// TestCountPasswordHashes 核对存量密码摘要的分类口径：摘要里带旧参数串的算旧参数，
// 其余算当前参数，空表两个数都是 0；口径与 auth.LegacyPasswordParams 一致。
func TestCountPasswordHashes(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()

	counts, err := st.CountPasswordHashes(ctx)
	if err != nil || counts.Legacy != 0 || counts.Current != 0 {
		t.Fatalf("空表应两个数都是 0：%+v %v", counts, err)
	}
	legacy := "$argon2id$v=19$" + auth.LegacyPasswordParams + "$c2FsdA$aGFzaA"
	current := "$argon2id$v=19$m=65536,t=1,p=4$c2FsdA$aGFzaA"
	for id, hash := range map[string]string{
		"u-legacy-1": legacy,
		"u-legacy-2": legacy,
		"u-current":  current,
	} {
		if _, err := st.pool.Exec(ctx, `INSERT INTO app_user (id, password_hash) VALUES ($1, $2)`, id, hash); err != nil {
			t.Fatalf("seed %s: %v", id, err)
		}
	}
	if counts, err = st.CountPasswordHashes(ctx); err != nil || counts.Legacy != 2 || counts.Current != 1 {
		t.Fatalf("旧参数 2 条、当前参数 1 条：%+v %v", counts, err)
	}
}

// TestCountProviderKeyVersions 核对来源密钥密文的版本统计：v1、v2、无法识别的
// 其余格式与没有保存 key 的空串分开计数，空表全是 0。
func TestCountProviderKeyVersions(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()

	counts, err := st.CountProviderKeyVersions(ctx)
	if err != nil || counts != (ProviderKeyVersionCounts{}) {
		t.Fatalf("空表应全是 0：%+v %v", counts, err)
	}
	for id, sealed := range map[string]string{
		"v1-one":    "v1:AAAA",
		"v1-two":    "v1:BBBB",
		"v2-one":    "v2:CCCC",
		"other-one": "garbage-key",
		"no-key":    "",
	} {
		if _, err := st.pool.Exec(ctx,
			`INSERT INTO llm_provider (id, base_url, api_key_sealed) VALUES ($1, 'https://api.example.test/v1', $2)`,
			id, sealed); err != nil {
			t.Fatalf("seed %s: %v", id, err)
		}
	}
	want := ProviderKeyVersionCounts{V1: 2, V2: 1, Other: 1, Empty: 1}
	if counts, err = st.CountProviderKeyVersions(ctx); err != nil || counts != want {
		t.Fatalf("版本统计应为 %+v：%+v %v", want, counts, err)
	}
}

// TestReencryptProviderKey 核对主密钥轮换时的条件更新：库里仍是旧密文才替换并
// 返回 true，密文已经被后台改过时返回 false 且不动新密文，来源不存在也是 false。
func TestReencryptProviderKey(t *testing.T) {
	st := newTestStore(t)
	ctx := context.Background()
	for id, sealed := range map[string]string{
		"rotate":  "v1:OLD",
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

	updated, err := st.ReencryptProviderKey(ctx, "rotate", "v1:OLD", "v2:NEW")
	if err != nil || !updated {
		t.Fatalf("旧密文仍匹配时应替换：updated=%v err=%v", updated, err)
	}
	if got := sealedOf("rotate"); got != "v2:NEW" {
		t.Fatalf("替换之后应读到新密文，得到 %q", got)
	}
	// 同一个旧密文再试一次：已经换成新密文，条件不再成立。
	if updated, err = st.ReencryptProviderKey(ctx, "rotate", "v1:OLD", "v2:NEWER"); err != nil || updated {
		t.Fatalf("密文已经换过时不应再更新：updated=%v err=%v", updated, err)
	}
	if got := sealedOf("rotate"); got != "v2:NEW" {
		t.Fatalf("重复轮换不应改动密文，得到 %q", got)
	}
	// 后台在这期间保存了新 key：用旧密文重加密必须放弃，不能覆盖。
	if updated, err = st.ReencryptProviderKey(ctx, "changed", "v1:OLD", "v2:WRONG"); err != nil || updated {
		t.Fatalf("密文已被改过时不应更新：updated=%v err=%v", updated, err)
	}
	if got := sealedOf("changed"); got != "v2:EDITED" {
		t.Fatalf("不应覆盖后台保存的新密文，得到 %q", got)
	}
	if updated, err = st.ReencryptProviderKey(ctx, "absent", "v1:OLD", "v2:NEW"); err != nil || updated {
		t.Fatalf("来源不存在时应返回 false 而不报错：updated=%v err=%v", updated, err)
	}
}
