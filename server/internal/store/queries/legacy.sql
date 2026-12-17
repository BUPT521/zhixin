-- 存量密钥迁移的统计与条件更新（ADR-0127）：密码摘要参数与来源密钥密文版本
-- 的统计，以及主密钥轮换时按旧密文条件更新来源密钥。
--
-- 参数一律用 sqlc.arg(名字)：同一个名字在一句里出现多次也只绑一次。

-- 存量迁移统计：按参数串把密码摘要分成旧参数与当前参数两类。旧参数串由
-- auth.LegacyPasswordParams 统一给出，SQL 只做子串匹配，判断口径仍由 Go 的
-- auth.IsLegacyPasswordHash 定义，两处不会各写一份参数。
-- name: CountPasswordHashKinds :one
SELECT
  count(*) FILTER (WHERE position(sqlc.arg(legacy_params)::text in password_hash) > 0)::bigint AS legacy,
  count(*) FILTER (WHERE position(sqlc.arg(legacy_params)::text in password_hash) = 0)::bigint AS current
FROM app_user;

-- 存量迁移统计：按密文前缀区分 v1、v2 与无法识别的其余格式（空串表示这个
-- 来源没有保存 key）。前缀与 config/secretbox.go 的写入格式一致。
-- name: CountProviderKeyVersions :one
SELECT
  count(*) FILTER (WHERE api_key_sealed LIKE 'v1:%')::bigint AS v1,
  count(*) FILTER (WHERE api_key_sealed LIKE 'v2:%')::bigint AS v2,
  count(*) FILTER (WHERE api_key_sealed <> '' AND api_key_sealed NOT LIKE 'v1:%' AND api_key_sealed NOT LIKE 'v2:%')::bigint AS other,
  count(*) FILTER (WHERE api_key_sealed = '')::bigint AS empty
FROM llm_provider;

-- 主密钥轮换时逐个重加密来源密钥：只有旧密文仍然没被后台改过才替换，并发保存
-- 的新密文不会被这次重加密覆盖（0 行表示密文已经变了，调用方重新读取后再处理）。
-- name: ReencryptProviderKey :execrows
UPDATE llm_provider
SET api_key_sealed = sqlc.arg(new_sealed)
WHERE id = sqlc.arg(id) AND api_key_sealed = sqlc.arg(old_sealed);
