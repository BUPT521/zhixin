import { state } from './shared.js';

const routeState = {
  ready: '可用',
  cooling: '冷却中',
  probe_ready: '待试探',
  probing: '试探中',
  disabled: '路由停用',
  provider_disabled: '来源停用',
  key_error: '密钥异常',
  provider_missing: '来源缺失',
};
const routeBadge = {
  ready: 'ok',
  cooling: 'cooling',
  probe_ready: 'cooling',
  probing: 'cooling',
  disabled: 'off',
  provider_disabled: 'off',
  key_error: 'key_error',
  provider_missing: 'key_error',
};

function providerLabel(id) {
  const provider = state.providers.find((item) => item.id === id);
  return provider && provider.name && provider.name !== provider.id ? provider.name : id;
}

function providerOption(provider) {
  const name = provider.name && provider.name !== provider.id ? `${provider.name}（${provider.id}）` : provider.id;
  return name + (provider.protocol === 'dashscope' ? '（百炼原生，仅嵌入）' : '') + (provider.enabled ? '' : '（已停用）');
}

function providerNeedsAttention(p) {
  return Boolean(p.enabled && p.health?.state && p.health.state !== 'ok');
}

function modelNeedsAttention(m) {
  return m.enabled && (!m.available || m.routes.some(r => r.enabled && r.state !== 'ready'));
}

function modelStatus(m) {
  if (!m.enabled) return { label: '已停用', tone: 'off' };
  if (!m.available) return { label: '不可调用', tone: 'bad' };
  if (modelNeedsAttention(m)) return { label: '部分可用', tone: 'warn' };
  return { label: '可调用', tone: 'ok' };
}

function routeGroupName(index) {
  return index === 0 ? '主用组' : `备用组 ${index}`;
}

function routeGroups(routes) {
  const groups = new Map();
  for (const route of routes) {
    if (!groups.has(route.priority)) groups.set(route.priority, []);
    groups.get(route.priority).push(route);
  }
  return [...groups].sort(([a], [b]) => a - b);
}

function routeEligible(route) {
  return route.state === 'ready' || route.state === 'probe_ready';
}

function candidateGroups(groups) {
  return groups.map(({ name, routes }) => ({ name, routes: routes.filter(routeEligible) }))
    .filter((group) => group.routes.length);
}

function routeWeight(routes) {
  return routes.reduce((total, route) => total + route.weight, 0);
}

function routeInput(m, r) {
  const out = {
    provider_id: r.provider_id,
    upstream_model: r.upstream_model,
    verified_version: m.model_version || r.upstream_model,
    limit_group: r.limit_group,
    max_concurrent: r.max_concurrent,
    rpm: r.rpm, tpm: r.tpm,
    context_window: r.context_window,
    priority: r.priority,
    weight: r.weight,
    enabled: r.enabled,
    supports_tools: r.supports_tools,
    supports_images: r.supports_images,
  };
  if (r.input_price != null) out.input_price = r.input_price;
  if (m.kind === 'chat') {
    if (r.cached_input_price != null) out.cached_input_price = r.cached_input_price;
    if (r.output_price != null) out.output_price = r.output_price;
  }
  if (m.kind === 'embedding') out.max_batch = r.max_batch;
  return out;
}

function modelInput(m, changes = {}) {
  const body = {
    kind: m.kind,
    model_version: m.model_version,
    enabled: m.enabled,
    note: m.note || '',
    routes: m.routes.map((r) => routeInput(m, r)),
  };
  if (m.kind === 'embedding' && m.dimensions) body.dimensions = m.dimensions;
  return Object.assign(body, changes);
}

export {
  providerNeedsAttention, modelNeedsAttention, routeState, modelStatus, routeEligible, routeGroups,
  candidateGroups, modelInput, providerLabel, providerOption, routeGroupName, routeWeight,
  routeBadge, routeInput,
};
