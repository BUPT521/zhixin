-- 实例运行时配置项（internal/store/schema.sql 的 app_setting）。

-- name: GetAppSetting :one
SELECT key, value, updated_at
FROM app_setting
WHERE key = sqlc.arg(key);

-- name: UpsertAppSetting :exec
INSERT INTO app_setting (key, value, updated_at)
VALUES (sqlc.arg(key), sqlc.arg(value), now())
ON CONFLICT (key) DO UPDATE SET
  value = EXCLUDED.value,
  updated_at = now();

-- name: DeleteAppSetting :exec
DELETE FROM app_setting
WHERE key = sqlc.arg(key);

-- name: ReencryptServiceSetting :execrows
UPDATE app_setting SET value = sqlc.arg(new_value), updated_at = now()
WHERE key = sqlc.arg(key) AND value = sqlc.arg(old_value);
