-- 只在全站预留成功时写入账号。账号未写入时调用方必须回滚整笔事务。
-- name: ReserveTransfer :execrows
WITH reserved AS (
  INSERT INTO transfer_day (day,direction,used_bytes)
  VALUES (sqlc.arg(day),sqlc.arg(direction),sqlc.arg(used_bytes))
  ON CONFLICT (day,direction) DO UPDATE
  SET used_bytes = transfer_day.used_bytes + EXCLUDED.used_bytes
  WHERE transfer_day.used_bytes <= sqlc.arg(global_limit)::bigint - EXCLUDED.used_bytes
  RETURNING day,direction
)
INSERT INTO account_transfer_day (day,direction,user_id,used_bytes)
SELECT reserved.day,reserved.direction,sqlc.arg(user_id)::text,sqlc.arg(used_bytes)::bigint
FROM reserved
ON CONFLICT (day,direction,user_id) DO UPDATE
SET used_bytes = account_transfer_day.used_bytes + EXCLUDED.used_bytes
WHERE account_transfer_day.used_bytes <= sqlc.arg(byte_limit)::bigint - EXCLUDED.used_bytes;

-- name: RefundGlobalTransfer :exec
UPDATE transfer_day SET used_bytes = used_bytes - sqlc.arg(refund)::bigint
WHERE day = $1 AND direction = $2;

-- name: RefundAccountTransfer :exec
UPDATE account_transfer_day SET used_bytes = used_bytes - sqlc.arg(refund)::bigint
WHERE day = $1 AND direction = $2 AND user_id = $3;

-- name: PruneGlobalTransfers :exec
DELETE FROM transfer_day WHERE day < $1;

-- name: PruneAccountTransfers :exec
DELETE FROM account_transfer_day WHERE day < $1;
