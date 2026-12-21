-- 设备名册记录各设备上报的客户端库结构版本（ADR-0159）。
--
-- 0 表示这台设备还没有上报过版本：43 之前发出的客户端不带 X-Schema-Version，
-- 名册只登记出现位置。服务端判断能否提高 min_client_schema_version 时先看这一列
-- 的分布，确认版本范围内的设备都已升级再提高下限。
ALTER TABLE sync_device
  ADD COLUMN schema_version INTEGER NOT NULL DEFAULT 0 CHECK (schema_version >= 0);
