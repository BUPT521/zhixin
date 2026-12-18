-- 留存统计的活跃数据（internal/store/pg/schema.sql 的 user_active、install_active、
-- device_active 与 install_feature_active；采集口径见 ADR-0019、ADR-0138、ADR-0139）。
--
-- 参数一律用 sqlc.arg(名字)：同一个名字在一句里出现多次也只绑一次，改一处绑定
-- 不会让另一个位置的 $n 顺序悄悄错位。

-- 匿名活跃：同一个安装标识在同一天重复上报只留一行，客户端重试是幂等的。
-- name: MarkInstallActive :exec
INSERT INTO install_active (install_hash, day)
VALUES (sqlc.arg(install_hash), sqlc.arg(day)::date)
ON CONFLICT (install_hash, day) DO NOTHING;

-- 全设备日活同时带上可选的版本、平台；登录与未登录设备共用，重复上报只补空值，
-- 不用空值覆盖已有分布。
-- name: MarkDeviceActive :exec
INSERT INTO device_active (install_hash, day, app_version, platform)
VALUES (
  sqlc.arg(install_hash),
  sqlc.arg(day)::date,
  sqlc.narg(app_version),
  sqlc.narg(platform)
)
ON CONFLICT (install_hash, day) DO UPDATE SET
  app_version = COALESCE(EXCLUDED.app_version, device_active.app_version),
  platform = COALESCE(EXCLUDED.platform, device_active.platform);

-- 功能使用位按（安装哈希、自然日、功能）去重，重复上报不增行。
-- name: MarkInstallFeatureActive :exec
INSERT INTO install_feature_active (install_hash, day, feature)
VALUES (sqlc.arg(install_hash), sqlc.arg(day)::date, sqlc.arg(feature))
ON CONFLICT (install_hash, day, feature) DO NOTHING;

-- 登录账号的活跃：一个账号一天一行。
-- name: MarkUserActive :exec
INSERT INTO user_active (user_id, day)
VALUES (sqlc.arg(user_id), sqlc.arg(day)::date)
ON CONFLICT (user_id, day) DO NOTHING;

-- 按保留期删除匿名活跃。
-- name: PruneInstallActiveBefore :exec
DELETE FROM install_active
WHERE day < sqlc.arg(before)::date;

-- 全设备日活随匿名活跃一起保留 180 天。
-- name: PruneDeviceActiveBefore :exec
DELETE FROM device_active
WHERE day < sqlc.arg(before)::date;

-- 功能使用位随匿名活跃一起保留 180 天。
-- name: PruneInstallFeatureActiveBefore :exec
DELETE FROM install_feature_active
WHERE day < sqlc.arg(before)::date;

-- 登录账号的活跃保留 400 天，覆盖 28 日留存与年度回看。
-- name: PruneUserActiveBefore :exec
DELETE FROM user_active
WHERE day < sqlc.arg(before)::date;

-- 管理后台的留存视图从这里读。区间下界由服务层按请求天数与保留期算出；两张表
-- 都是按 day 全表扫描，万行以下不建索引（审查 V4）。
-- name: DailyInstallActive :many
SELECT day, count(*)::bigint AS installs
FROM install_active
WHERE day >= sqlc.arg(since)::date
GROUP BY day
ORDER BY day;

-- 全设备日活按自然日汇总；登录与未登录设备都来自 device_active。
-- name: DailyDeviceActive :many
SELECT day, count(*)::bigint AS devices
FROM device_active
WHERE day >= sqlc.arg(since)::date
GROUP BY day
ORDER BY day;

-- 版本与平台分布读登录与未登录设备的全设备日活；没有填写的行不计入分享列表。
-- name: DeviceVersionSharesSince :many
SELECT app_version AS label, count(DISTINCT install_hash)::bigint AS installs
FROM device_active
WHERE day >= sqlc.arg(since)::date
  AND app_version IS NOT NULL AND app_version <> ''
GROUP BY app_version
ORDER BY installs DESC, label;

-- name: DevicePlatformSharesSince :many
SELECT platform AS label, count(DISTINCT install_hash)::bigint AS installs
FROM device_active
WHERE day >= sqlc.arg(since)::date
  AND platform IS NOT NULL AND platform <> ''
GROUP BY platform
ORDER BY installs DESC, label;

-- 匿名安装的周活与月活仍只读未登录设备的活跃，与全设备日活分开。
-- name: DistinctInstallActiveSince :one
SELECT count(DISTINCT install_hash)::bigint AS installs
FROM install_active
WHERE day >= sqlc.arg(since)::date;

-- 全设备周活与月活按不同安装哈希去重；区间由服务层按自然日给出。
-- name: DistinctDeviceActiveSince :one
SELECT count(DISTINCT install_hash)::bigint AS devices
FROM device_active
WHERE day >= sqlc.arg(since)::date;

-- name: DistinctUserActiveSince :one
SELECT count(DISTINCT user_id)::bigint AS users
FROM user_active
WHERE day >= sqlc.arg(since)::date;

-- 功能使用率的安装级分母：全设备日活的去重安装数；登录设备当天没有使用任何受
-- 统计功能时同样在分母里。分子按功能去重；名单之外的旧值不会进入白名单统计。
-- name: FeatureActiveInstallsSince :one
SELECT count(DISTINCT install_hash)::bigint AS installs
FROM device_active
WHERE day >= sqlc.arg(since)::date;

-- name: FeatureUsedInstallsSince :many
SELECT feature, count(DISTINCT install_hash)::bigint AS installs
FROM install_feature_active
WHERE day >= sqlc.arg(since)::date
GROUP BY feature
ORDER BY feature;

-- 功能使用趋势的逐日分母与逐日分子都按（安装哈希、日期）去重。
-- name: FeatureActiveDailySince :many
SELECT day, count(DISTINCT install_hash)::bigint AS installs
FROM device_active
WHERE day >= sqlc.arg(since)::date
GROUP BY day
ORDER BY day;

-- name: FeatureUsedDailySince :many
SELECT day, feature, count(DISTINCT install_hash)::bigint AS installs
FROM install_feature_active
WHERE day >= sqlc.arg(since)::date
GROUP BY day, feature
ORDER BY day, feature;

-- name: DailyUserActive :many
SELECT day, count(*)::bigint AS users
FROM user_active
WHERE day >= sqlc.arg(since)::date
GROUP BY day
ORDER BY day;

-- 匿名安装的留存：按第一次出现的日子分组，数一周与四周内再次活跃的安装。首次
-- 当天不算回访（day > first_day），否则每次首次使用都会被算成留存；回访可以落在
-- 下界之后的任意一天，只要还在保留期内。只有首次出现日在下界之内才计入。
-- name: InstallRetentionCohorts :many
WITH first_seen AS (
  SELECT install_hash, min(day)::date AS first_day
  FROM install_active
  GROUP BY install_hash
)
SELECT f.first_day,
       count(*)::bigint AS installs,
       count(*) FILTER (
         WHERE EXISTS (
           SELECT 1 FROM install_active a
           WHERE a.install_hash = f.install_hash
             AND a.day > f.first_day
             AND a.day <= f.first_day + 7
         )
       )::bigint AS returned_7d,
       count(*) FILTER (
         WHERE EXISTS (
           SELECT 1 FROM install_active a
           WHERE a.install_hash = f.install_hash
             AND a.day > f.first_day
             AND a.day <= f.first_day + 28
         )
       )::bigint AS returned_28d
FROM first_seen f
WHERE f.first_day >= sqlc.arg(since)::date
GROUP BY f.first_day
ORDER BY f.first_day;
