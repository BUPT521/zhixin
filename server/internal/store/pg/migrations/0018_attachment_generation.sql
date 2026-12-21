-- 为附件索引增加单调递增代次，区分并发重传预留、失败回滚与孤儿回收。
ALTER TABLE attachment
  ADD COLUMN generation BIGINT NOT NULL DEFAULT 1 CHECK (generation > 0);
