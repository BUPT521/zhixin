-- 管理后台手动增加的购买额度（本地赠送/调账池，独立于支付宝即刻收）。
-- 适用范围与购买积分同口径，结算时优先消耗本池，不足部分再向即刻收核销。

-- name: InsertPointGrant :exec
INSERT INTO point_grant (id, user_id, request_id, points, note)
VALUES (sqlc.arg(id), sqlc.arg(user_id), sqlc.arg(request_id), sqlc.arg(points), sqlc.arg(note));

-- name: PointGrantByRequestID :one
SELECT id, user_id, request_id, points, note, created_at
FROM point_grant
WHERE user_id = sqlc.arg(user_id) AND request_id = sqlc.arg(request_id);

-- name: RecentPointGrantsByUser :many
SELECT id, request_id, points, note, created_at
FROM point_grant
WHERE user_id = sqlc.arg(user_id)
ORDER BY created_at DESC, id DESC
LIMIT sqlc.arg(max_rows);

-- name: PointGrantSummary :one
SELECT
  COALESCE((SELECT SUM(g.points) FROM point_grant g WHERE g.user_id = sqlc.arg(user_id)), 0)::bigint AS total_granted,
  COALESCE((SELECT SUM(s.points) FROM point_grant_spend s WHERE s.user_id = sqlc.arg(user_id)), 0)::bigint AS total_spent,
  COALESCE((SELECT s.points FROM point_grant_spend s WHERE s.user_id = sqlc.arg(user_id) AND s.day = sqlc.arg(day)::date), 0)::bigint AS spent_day,
  COALESCE((SELECT s.waived_points FROM point_grant_spend s WHERE s.user_id = sqlc.arg(user_id) AND s.day = sqlc.arg(day)::date), 0)::bigint AS waived_day;

-- name: AddPointGrantSpend :exec
INSERT INTO point_grant_spend (user_id, day, points, waived_points, updated_at)
VALUES (sqlc.arg(user_id), sqlc.arg(day)::date, sqlc.arg(points), sqlc.arg(waived_points), now())
ON CONFLICT (user_id, day) DO UPDATE SET
  points = point_grant_spend.points + EXCLUDED.points,
  waived_points = point_grant_spend.waived_points + EXCLUDED.waived_points,
  updated_at = now();
