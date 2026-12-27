import assert from 'node:assert/strict';
import { test } from 'node:test';

const kind = Object.assign(new EventTarget(), { value: 'chat' });
const form = Object.assign(new EventTarget(), { elements: { kind, name: new EventTarget() } });
globalThis.sessionStorage = { getItem: () => null };
globalThis.ResizeObserver = class {};
globalThis.document = Object.assign(new EventTarget(), {
  querySelector: (selector) => selector === '#model-form' ? form : new EventTarget(),
  querySelectorAll: () => [],
});

const {
  providerNeedsAttention, modelNeedsAttention, modelStatus, routeGroups, candidateGroups, modelInput,
} = await import('./ui/routing.js');
const { readRouteRow, updateAliasCheck } = await import('./ui/model-editor.js');

function controls(values) {
  const fields = {};
  for (const [name, value] of Object.entries(values)) {
    fields['[name="' + name + '"]'] = { value: String(value), checked: value === true, validity: { valid: true }, dataset: {} };
  }
  return { querySelector: (name) => fields[name] };
}

test('同组编辑与快速启停沿用一份采购价，保留路由独立的限额和版本核验', () => {
  const group = controls({ input_price: 8, cached_input_price: 0, output_price: 25 });
  const routes = ['a', 'b'].map((source, i) => {
    const row = controls({
      provider_id: source, upstream_model: source + '-alias', priority: 1, weight: 3,
      route_enabled: true, supports_tools: true, supports_images: false,
      limit_group: 'pool', max_concurrent: 2 + i, rpm: 50, tpm: 1000, context_window: 8192,
    });
    row.closest = (selector) => selector === '.route-edit-group' ? group : null;
    return readRouteRow(row);
  });
  const body = modelInput({ routes, kind: 'chat', model_version: 'v1' }, { enabled: false });
  assert.equal(body.model_version, 'v1');
  assert.equal(body.enabled, false);
  for (const [i, r] of body.routes.entries()) {
    assert.equal(r.verified_version, 'v1');
    assert.deepEqual([r.input_price, r.cached_input_price, r.output_price], [8, 0, 25]);
    assert.deepEqual([r.limit_group, r.max_concurrent, r.rpm, r.tpm, r.context_window], ['pool', 2 + i, 50, 1000, 8192]);
  }
});

test('模型版本变化时别名需要重新核验，直接使用版本名时隐藏核验框', () => {
  const box = { checked: true, dataset: {} };
  const label = {};
  const row = { querySelector: (selector) => selector === '.route-alias' ? label : box };
  updateAliasCheck(row, 'alias', 'v1');
  assert.equal(box.checked, true);
  assert.equal(label.hidden, false);
  updateAliasCheck(row, 'alias', 'v2');
  assert.equal(box.checked, false);
  updateAliasCheck(row, 'v2', 'v2');
  assert.equal(label.hidden, true);
});

test('候选组按优先级排序，主组全部冷却时保留备用组的待试探来源', () => {
  const routes = [
    { priority: 2, state: 'probe_ready' }, { priority: 0, state: 'cooling' },
    { priority: 0, state: 'disabled' }, { priority: 3, state: 'ready' },
  ];
  const groups = routeGroups(routes).map(([name, routes]) => ({ name, routes }));
  assert.deepEqual(groups.map((g) => g.routes.length), [2, 1, 1]);
  assert.deepEqual(candidateGroups(groups).map((g) => g.name), [2, 3]);
});

const { calendar } = await import('./ui/overview.js');

test('概览按服务端计费日补齐空白日期，跨月和闰日不受浏览器时区影响', () => {
  const record = { day: '2024-03-01', total: 2, complete: 1, failed: 1, pending: 0, canceled: 0 };
  const days = calendar({ from_day: '2024-02-28', to_day: '2024-03-01', daily: [record] });
  assert.deepEqual(days.map(day => day.day), ['2024-02-28', '2024-02-29', '2024-03-01']);
  assert.deepEqual(days[1], { ...record, day: '2024-02-29', total: 0, complete: 0, failed: 0 });
  assert.deepEqual(days[2], record);
});

test('主动停用的模型和来源不报故障，启用但不可用的模型需要关注', () => {
  assert.equal(modelNeedsAttention({ enabled: false, available: false, routes: [] }), false);
  const health = { state: 'key_error' };
  assert.equal(providerNeedsAttention({ enabled: false, health }), false);
  assert.equal(providerNeedsAttention({ enabled: true, health }), true);
  assert.equal(modelNeedsAttention({ enabled: true, available: false, routes: [] }), true);
});

test('概览与调度共用可调用状态，主动关闭备用路由不视作异常', () => {
  const model = { enabled: true, available: true, routes: [
    { enabled: true, state: 'ready' }, { enabled: false, state: 'disabled' },
  ] };
  assert.deepEqual(modelStatus(model), { label: '可调用', tone: 'ok' });
  model.routes[1] = { enabled: true, state: 'provider_disabled' };
  assert.deepEqual(modelStatus(model), { label: '部分可用', tone: 'warn' });
  model.available = false;
  assert.deepEqual(modelStatus(model), { label: '不可调用', tone: 'bad' });
  model.enabled = false;
  assert.deepEqual(modelStatus(model), { label: '已停用', tone: 'off' });
});

test('模型实测与预览都核对版本，读取来源列表会注明当前协议', async () => {
  const { catalogPath, providerProbePath } = await import('./ui/catalog.js');
  const updated_at = '2026-12-21T21:08:08.000013+08:00';
  const provider = new URL(providerProbePath({ id: 'source', updated_at, protocol: 'openai' }), 'https://admin.test');
  assert.equal(provider.pathname, '/providers/source/test');
  assert.equal(provider.searchParams.get('expected_protocol'), 'openai');
  assert.equal(provider.searchParams.get('expected_at'), updated_at);
  for (const query of [undefined, { preview: true }, { provider_id: 'source', upstream_model: 'v3' }]) {
    const model = new URL(catalogPath('models', 'chat', { updated_at, route_version: 'latest' }, '/test', query), 'https://admin.test');
    assert.equal(model.pathname, '/models/chat/test');
    assert.equal(model.searchParams.get('expected_route_version'), 'latest');
    for (const [name, value] of Object.entries(query || {})) assert.equal(model.searchParams.get(name), String(value));
  }
  const native = { id: 'embed', updated_at, protocol: 'dashscope' };
  const path = new URL(providerProbePath(native, { route_version: 'embedding' }), 'https://admin.test');
  assert.equal(path.searchParams.get('expected_route_version'), 'embedding');
  assert.throws(() => providerProbePath(native), /嵌入路由版本/);
  assert.throws(() => providerProbePath({ id: 'source' }), /配置版本/);
  assert.throws(() => catalogPath('models', 'chat', { updated_at }, '/test'), /配置版本/);
  const edit = new URL(catalogPath('models', 'chat', { updated_at, route_version: 'latest' }), 'https://admin.test');
  assert.equal(edit.searchParams.get('expected_at'), updated_at);
});

test('来源地址在填写时提示公网 HTTPS 要求，并保留自定义网关前缀', async () => {
  const { providerAddress } = await import('./ui/providers.js');
  for (const address of ['http://provider.example.test/v1', 'https://localhost', 'https://127.0.0.1', 'https://[::1]']) {
    assert.match(providerAddress(address).error, /公网.*HTTPS/);
  }
  assert.match(providerAddress('https://provider.example.test/v1/responses').error, /具体接口/);
  assert.match(providerAddress('https://user@provider.example.test/v1').error, /账号/);
  assert.deepEqual(providerAddress(' https://provider.example.test/gw/v1/ '), { base: 'https://provider.example.test/gw/v1' });
});
