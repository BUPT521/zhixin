-- 为未引用附件回收补齐排序索引与活跃 sync_row 引用列的部分表达式索引，
-- 避免 UnreferencedAttachmentsBefore 与 ReclaimableAttachment 对每个附件反复扫描全量 sync_row。
CREATE INDEX attachment_created_idx ON attachment (created_at, user_id, sha256);
CREATE INDEX sync_row_material_source_hash_idx
  ON sync_row (user_id, (payload->>'source_file_hash'))
  WHERE deleted_at IS NULL AND payload IS NOT NULL AND table_name = 'material' AND payload->>'source_file_hash' IS NOT NULL;
CREATE INDEX sync_row_material_page_image_hash_idx
  ON sync_row (user_id, (payload->>'image_hash'))
  WHERE deleted_at IS NULL AND payload IS NOT NULL AND table_name = 'material_page' AND payload->>'image_hash' IS NOT NULL;
CREATE INDEX sync_row_attachment_list_idx
  ON sync_row (user_id, table_name)
  WHERE deleted_at IS NULL AND payload IS NOT NULL AND table_name IN ('question', 'message')
    AND payload->>'image_hashes_json' IS NOT NULL AND payload->>'image_hashes_json' <> '[]';
