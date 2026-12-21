CREATE TABLE sync_row_asset (
  user_id TEXT NOT NULL,
  table_name TEXT NOT NULL,
  row_id TEXT NOT NULL,
  sha256 TEXT NOT NULL,
  PRIMARY KEY (user_id, table_name, row_id, sha256),
  FOREIGN KEY (user_id, table_name, row_id)
    REFERENCES sync_row(user_id, table_name, row_id) ON DELETE CASCADE
);
CREATE INDEX sync_row_asset_lookup_idx ON sync_row_asset (user_id, sha256);

-- 同步列可存 JSON 数组或 SQLite 序列化后的数组文本，只读取顶层附件列。
CREATE OR REPLACE FUNCTION sync_asset_hashes(body jsonb) RETURNS SETOF text
LANGUAGE plpgsql IMMUTABLE STRICT AS $$
DECLARE
  field record;
  items jsonb;
BEGIN
  IF jsonb_typeof(body) <> 'object' THEN RETURN; END IF;
  FOR field IN SELECT * FROM jsonb_each(body) LOOP
    IF right(field.key, 5) = '_hash' AND jsonb_typeof(field.value) = 'string' THEN
      items := jsonb_build_array(field.value);
    ELSIF right(field.key, 12) = '_hashes_json' THEN
      items := field.value;
      IF jsonb_typeof(items) = 'string' THEN
        BEGIN
          items := (items #>> '{}')::jsonb;
        EXCEPTION WHEN data_exception THEN
          CONTINUE;
        END;
      END IF;
    ELSE
      CONTINUE;
    END IF;
    IF jsonb_typeof(items) = 'array' THEN
      RETURN QUERY SELECT item #>> '{}'
        FROM jsonb_array_elements(items) AS a(item)
        WHERE jsonb_typeof(item) = 'string' AND (item #>> '{}') ~ '^[0-9a-f]{64}$';
    END IF;
  END LOOP;
END;
$$;

-- AFTER 读取 ON CONFLICT 合并后的载荷，旧设备未提交的附件列仍然有效。
CREATE OR REPLACE FUNCTION refresh_sync_row_assets() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'UPDATE' THEN
    DELETE FROM sync_row_asset
      WHERE user_id = OLD.user_id AND table_name = OLD.table_name AND row_id = OLD.row_id;
  END IF;
  IF NEW.deleted_at IS NULL THEN
    INSERT INTO sync_row_asset (user_id, table_name, row_id, sha256)
      SELECT DISTINCT NEW.user_id, NEW.table_name, NEW.row_id, h
      FROM sync_asset_hashes(NEW.payload) AS hashes(h);
  END IF;
  RETURN NULL;
END;
$$;

CREATE TRIGGER sync_row_assets_after_write
AFTER INSERT OR UPDATE OF payload, deleted_at ON sync_row
FOR EACH ROW EXECUTE FUNCTION refresh_sync_row_assets();

INSERT INTO sync_row_asset (user_id, table_name, row_id, sha256)
SELECT r.user_id, r.table_name, r.row_id, h
FROM sync_row r
CROSS JOIN LATERAL (SELECT DISTINCT h FROM sync_asset_hashes(r.payload) AS hashes(h)) refs
WHERE r.deleted_at IS NULL;

DROP INDEX sync_row_material_source_hash_idx;
DROP INDEX sync_row_material_page_image_hash_idx;
DROP INDEX sync_row_attachment_list_idx;
