-- 保留升级前所有云端行与附件引用，直至用户从已投影的设备确认重建。
ALTER TABLE sync_account ADD COLUMN legacy_baseline BOOLEAN NOT NULL DEFAULT false;
UPDATE sync_account SET legacy_baseline = true WHERE head > 0;
-- 旧会话中的页面主键不再有效，禁止新客户端提交。
DELETE FROM sync_rebaseline_session;
