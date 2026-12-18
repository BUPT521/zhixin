-- 全设备日活（ADR-0139）：登录与未登录设备每天按安装哈希与自然日去重，
-- 只保存日期、版本与平台，不做账号关联；保留期与匿名活跃同为 180 天。
CREATE TABLE device_active (
  install_hash  TEXT NOT NULL,
  day           DATE NOT NULL,
  app_version   TEXT,
  platform      TEXT,
  PRIMARY KEY (install_hash, day)
);

-- 已有匿名活跃与功能位都来自活跃设备，先回填已观察到的设备，避免升级后
-- 历史版本、平台分布与功能使用率分母归零；缺失的版本或平台保持为空。
INSERT INTO device_active (install_hash, day, app_version, platform)
SELECT install_hash, day, app_version, platform
FROM install_active
ON CONFLICT (install_hash, day) DO NOTHING;

INSERT INTO device_active (install_hash, day)
SELECT DISTINCT install_hash, day
FROM install_feature_active
ON CONFLICT (install_hash, day) DO NOTHING;

-- 版本与平台只留在全设备日活表，匿名活跃表收窄为安装哈希、日期与创建时间。
ALTER TABLE install_active
  DROP COLUMN app_version,
  DROP COLUMN platform;
