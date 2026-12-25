-- schema 43 中只有以下五张表含附件列。
BEGIN;
DROP TRIGGER sync_row_assets_after_write ON sync_row;
CREATE TRIGGER sync_row_assets_after_write
AFTER INSERT OR UPDATE OF payload, deleted_at ON sync_row
FOR EACH ROW WHEN (NEW.table_name IN ('material', 'material_page', 'question', 'attempt', 'message'))
EXECUTE FUNCTION refresh_sync_row_assets();

DELETE FROM sync_row_asset
WHERE table_name NOT IN ('material', 'material_page', 'question', 'attempt', 'message');
COMMIT;
