package pg

import (
	"context"

	"github.com/BUPT521/zhixin/server/internal/auth"
	"github.com/BUPT521/zhixin/server/internal/store/db"
)

// PasswordHashCounts 是 app_user 里旧参数与当前参数密码摘要的数量。
type PasswordHashCounts struct {
	Legacy  int64
	Current int64
}

// ProviderKeyVersionCounts 是 llm_provider 里各版本来源密钥密文的数量。Empty 是
// 没有保存 key 的来源，Other 是前缀既不是 v1 也不是 v2 的密文。
type ProviderKeyVersionCounts struct {
	V1    int64
	V2    int64
	Other int64
	Empty int64
}

// CountPasswordHashes 统计旧参数与当前参数的密码摘要数量。旧参数串取
// auth.LegacyPasswordParams，与 auth.IsLegacyPasswordHash 的判断口径一致。
func (s *Store) CountPasswordHashes(ctx context.Context) (PasswordHashCounts, error) {
	row, err := s.q.CountPasswordHashKinds(ctx, auth.LegacyPasswordParams)
	if err != nil {
		return PasswordHashCounts{}, err
	}
	return PasswordHashCounts{Legacy: row.Legacy, Current: row.Current}, nil
}

// CountProviderKeyVersions 按密文前缀统计模型来源密钥的版本，供 legacy-report 与
// 重加密之后的核对使用。
func (s *Store) CountProviderKeyVersions(ctx context.Context) (ProviderKeyVersionCounts, error) {
	row, err := s.q.CountProviderKeyVersions(ctx)
	if err != nil {
		return ProviderKeyVersionCounts{}, err
	}
	return ProviderKeyVersionCounts{V1: row.V1, V2: row.V2, Other: row.Other, Empty: row.Empty}, nil
}

// ReencryptProviderKey 在库里仍是旧密文时把它替换成新密文，返回是否更新了一行。
// 0 行说明这个来源的密文在这次读取之后被后台改过，调用方应当重新读取再决定，
// 不能用旧明文覆盖刚保存的新 key。
func (s *Store) ReencryptProviderKey(ctx context.Context, id, oldSealed, newSealed string) (bool, error) {
	updated, err := s.q.ReencryptProviderKey(ctx, db.ReencryptProviderKeyParams{
		NewSealed: newSealed, ID: id, OldSealed: oldSealed,
	})
	if err != nil {
		return false, err
	}
	return updated > 0, nil
}
