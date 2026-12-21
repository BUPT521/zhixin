-- 嵌入改为无状态代理（ADR-0156 决定 1）：删除跨账号共享嵌入池的四张表与对象
-- 存储里的双文件回收。表里只有派生数据与计数，不含账号正文；删除之后不同账号
-- 导入同一份材料会各自向来源请求一次嵌入，对象存储里的 chunks/ 与 embeddings/
-- 前缀不再写入，历史遗留字节按运维手册手工清理。
DROP TABLE IF EXISTS embedding_cache_usage;
DROP TABLE IF EXISTS embedding_cache_generation;
DROP TABLE IF EXISTS embedding_cache_link;
DROP TABLE IF EXISTS embedding_vector;
