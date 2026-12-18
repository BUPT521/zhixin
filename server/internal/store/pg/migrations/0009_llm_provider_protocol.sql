-- 模型来源增加接口协议（ADR-0133）。默认 openai 保持所有现有来源的 OpenAI
-- 兼容调用；百炼原生文本向量来源设为 dashscope，由服务端适配 text_type。

ALTER TABLE llm_provider
  ADD COLUMN protocol TEXT NOT NULL DEFAULT 'openai'
  CHECK (protocol IN ('openai', 'dashscope'));
