-- ADR-0143，来源与路由分别记录冷却和试探租约。
CREATE TABLE llm_health (
  scope_key TEXT PRIMARY KEY,
  failures INTEGER NOT NULL DEFAULT 0,
  cooling_until TIMESTAMPTZ,
  probe_until TIMESTAMPTZ,
  generation BIGINT NOT NULL DEFAULT 0,
  last_error TEXT NOT NULL DEFAULT '',
  last_error_at TIMESTAMPTZ,
  last_success_at TIMESTAMPTZ
);
