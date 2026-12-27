-- 模型来源、对外模型与路由（internal/store/schema.sql 的 llm_provider、
-- llm_model 与 llm_route，ADR-0029）。
--
-- 参数一律用 sqlc.arg(名字)：同一个名字在一句里出现多次也只绑一次，改一处绑定
-- 不会让另一个位置的 $n 顺序悄悄错位。

-- name: ListLLMProviders :many
SELECT *
FROM llm_provider
ORDER BY id;

-- name: GetLLMProvider :one
SELECT *
FROM llm_provider
WHERE id = sqlc.arg(id);

-- 新建时数据库唯一约束裁定同名冲突。修改只接受读取时的版本，即使两次写入
-- 发生在同一微秒内，updated_at 也要向前推进。模型和来源使用相同的约定。
-- name: InsertLLMProvider :execrows
INSERT INTO llm_provider (id, name, base_url, protocol, api_key_sealed, key_hint, enabled, note, updated_at, limit_group, max_concurrent, rpm, tpm)
VALUES (
  sqlc.arg(id), sqlc.arg(name), sqlc.arg(base_url), sqlc.arg(protocol), sqlc.arg(api_key_sealed),
  sqlc.arg(key_hint), sqlc.arg(enabled), sqlc.arg(note), sqlc.arg(updated_at),
  sqlc.arg(limit_group), sqlc.arg(max_concurrent), sqlc.arg(rpm), sqlc.arg(tpm)
)
ON CONFLICT (id) DO NOTHING;

-- name: UpdateLLMProvider :execrows
UPDATE llm_provider SET
  name = sqlc.arg(name),
  base_url = sqlc.arg(base_url),
  protocol = sqlc.arg(protocol),
  api_key_sealed = sqlc.arg(api_key_sealed),
  key_hint = sqlc.arg(key_hint),
  limit_group = sqlc.arg(limit_group),
  max_concurrent = sqlc.arg(max_concurrent),
  rpm = sqlc.arg(rpm),
  tpm = sqlc.arg(tpm),
  enabled = sqlc.arg(enabled),
  note = sqlc.arg(note),
  updated_at = greatest(sqlc.arg(updated_at)::timestamptz, updated_at + interval '1 microsecond')
WHERE id = sqlc.arg(id) AND updated_at = sqlc.arg(expected_at)::timestamptz;

-- name: DeleteLLMProvider :execrows
DELETE FROM llm_provider
WHERE id = sqlc.arg(id)
  AND (sqlc.narg(expected_at)::timestamptz IS NULL OR updated_at = sqlc.narg(expected_at));

-- name: CountRoutesForProvider :one
SELECT count(*) FROM llm_route WHERE provider_id = sqlc.arg(provider_id);

-- name: ListLLMModels :many
SELECT *
FROM llm_model
ORDER BY name;

-- name: ListLLMRoutes :many
SELECT r.*, g.cached_input_price, g.input_price, g.output_price
FROM llm_route r JOIN llm_route_group g USING (model, priority)
ORDER BY r.model, r.position;

-- name: InsertLLMModel :execrows
INSERT INTO llm_model (name, model_version, kind, enabled, dimensions, note, updated_at)
VALUES (
  sqlc.arg(name), sqlc.arg(model_version), sqlc.arg(kind), sqlc.arg(enabled), sqlc.narg(dimensions),
  sqlc.arg(note), sqlc.arg(updated_at)
)
ON CONFLICT (name) DO NOTHING;

-- name: UpdateLLMModel :execrows
UPDATE llm_model SET
  model_version = sqlc.arg(model_version),
  kind = sqlc.arg(kind),
  enabled = sqlc.arg(enabled),
  dimensions = sqlc.narg(dimensions),
  note = sqlc.arg(note),
  updated_at = greatest(sqlc.arg(updated_at)::timestamptz, updated_at + interval '1 microsecond')
WHERE name = sqlc.arg(name) AND updated_at = sqlc.arg(expected_at)::timestamptz;

-- name: DeleteLLMRoutesForModel :exec
DELETE FROM llm_route_group WHERE model = sqlc.arg(model);

-- name: InsertLLMRouteGroup :exec
INSERT INTO llm_route_group (model, priority, cached_input_price, input_price, output_price)
VALUES (sqlc.arg(model), sqlc.arg(priority), sqlc.narg(cached_input_price), sqlc.narg(input_price), sqlc.narg(output_price));

-- name: InsertLLMRoute :exec
INSERT INTO llm_route (model, provider_id, upstream_model, priority, weight, max_batch, enabled, supports_tools, supports_images, limit_group, max_concurrent, rpm, tpm, context_window, position)
VALUES (
  sqlc.arg(model), sqlc.arg(provider_id), sqlc.arg(upstream_model), sqlc.arg(priority),
  sqlc.arg(weight), sqlc.arg(max_batch), sqlc.arg(enabled), sqlc.arg(supports_tools),
  sqlc.arg(supports_images), sqlc.arg(limit_group), sqlc.arg(max_concurrent), sqlc.arg(rpm), sqlc.arg(tpm), sqlc.arg(context_window), sqlc.arg(position)
);

-- name: DeleteLLMModel :execrows
DELETE FROM llm_model
WHERE name = sqlc.arg(name)
  AND (sqlc.narg(expected_at)::timestamptz IS NULL OR updated_at = sqlc.narg(expected_at));

-- 主密钥轮换时逐个重加密来源密钥：只有旧密文仍然没被后台改过才替换，并发保存
-- 的新密文不会被这次重加密覆盖（0 行表示密文已经变了，调用方重新读取后再处理）。
-- name: ReencryptProviderKey :execrows
UPDATE llm_provider
SET api_key_sealed = sqlc.arg(new_sealed)
WHERE id = sqlc.arg(id) AND api_key_sealed = sqlc.arg(old_sealed);
