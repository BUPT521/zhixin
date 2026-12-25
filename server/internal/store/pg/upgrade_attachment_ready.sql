-- 仅在停写的旧库副本上执行；原库独立保全。首次批量查重核实已有对象后才标为就绪。
BEGIN;
ALTER TABLE attachment ADD COLUMN ready BOOLEAN NOT NULL DEFAULT false;
COMMIT;
