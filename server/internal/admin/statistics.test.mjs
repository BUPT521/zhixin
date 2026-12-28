import assert from 'node:assert/strict';
import { test } from 'node:test';

class Element extends EventTarget {
  children = [];
  classList = { remove() {}, toggle() {} };
  textContent = '';
  append(node) { this.children.push(node); }
  replaceChildren(...nodes) { this.children = nodes; }
  setAttribute() {}
  reset() { this.resetCalled = true; }
  text() { return [this.textContent, ...this.children.map(node => node.text())].join(' '); }
}
globalThis.Node = Element;
globalThis.sessionStorage = { getItem: () => null };
globalThis.ResizeObserver = class {};
const nodes = new Map();
const get = selector => {
  if (!nodes.has(selector)) nodes.set(selector, new Element());
  return nodes.get(selector);
};
const input = Object.assign(new Element(), { name: 'input_points' });
globalThis.document = Object.assign(new EventTarget(), {
  querySelector: get,
  getElementById: id => get('#' + id),
  querySelectorAll: selector => selector === '#tariff-editor input' ? [input] : [],
  createElement: () => new Element(),
  createElementNS: () => new Element(),
  createTextNode: textContent => Object.assign(new Element(), { textContent }),
});
const { showReport, resetStatistics, tariffDirty } = await import('./ui/statistics.js');

test('同一任务换路保留两笔采购、一次积分和独立核销，空分母无百分比', () => {
  const zero = new Proxy({}, { get: (obj, key) => obj[key] ?? 0 });
  const initial = { model: 'chat', provider_id: 'one', route: 'one', first_attempts: 1,
    attempts: 1, failures: 0, priority: 1, capacity: 0, latency: 0, cache_reports: 0, cached: 0, inputs: 0, cost: 3000 };
  const f = {
    tasks: { total: 1, pending: 0, canceled: 0, complete: 1, failed: 0, graded: 0,
      grades: 0, no_output: 0, rescued: 1, initial_failures: 1 },
    points: { total: 2.4, paid: 1.4, free: 1, reserved: 0, api: 0 },
    procurement: { attempts: 2, total: 12000, failed: 3000, standby: 9000,
      covered: 2, settled: 2, reserved: 0, cache_saved: 0, retried: 9000, reported: 12000, estimated: 0, unknown: 0 },
    payments: zero, routes: [initial, { ...initial, provider_id: 'two', first_attempts: 0, cost: 9000 }],
    failures: [], anomalies: [], from_day: '2026-12-26', to_day: '2026-12-26',
    prices: { version: 'v1', input_points: 500 },
  };
  showReport(f);
  const body = get('#stats-content').text();
  for (const expected of ['2.4','1.4','0.012','0.003','0.009','挽回 1 / 首选失败 1','100.0%','—']) assert.ok(body.includes(expected), expected);
  assert.doesNotMatch(body, /NaN|Infinity/);
  assert.equal(get('#tariff-version').textContent, 'v1');
  assert.match(body, /首选占比/);
  showReport({ ...f, routes: [{ ...initial, unknown: 1, cost: 0 }],
    procurement: { ...f.procurement, covered: 1, unknown: 1 } });
  const partial = get('#stats-content').text();
  assert.match(partial, /每个完成任务\s+待核对/);
  assert.match(partial, /采购成本\s+待核对/);
  assert.match(partial, /费用待核对\s+1 次/);
  assert.equal(input.value, 500);
  showReport({ ...f, tasks: zero, procurement: zero, routes: [] });
  assert.match(get('#stats-content').text(), /暂无记录/);
  assert.doesNotMatch(get('#stats-content').text(), /NaN|Infinity|100\.0%/);
  resetStatistics();
  assert.equal(get('#stats-content').children.length, 0);
  assert.equal(get('#stats-report').hidden, true);
});

test('切换筛选保留价目草稿，其他管理员发布后提示新价格并禁止覆盖', () => {
  const zero = new Proxy({}, { get: () => 0 });
  const report = {
    tasks: zero, points: zero, procurement: zero, payments: zero,
    routes: [], failures: [], anomalies: [], prices: { version: 'v1', input_points: 500 },
  };
  showReport(report);
  assert.equal(tariffDirty(), false);
  assert.equal(get('#tariff-publish').disabled, true);
  input.value = '650';
  get('#tariff-editor').dispatchEvent(new Event('input'));
  assert.equal(tariffDirty(), true);
  assert.equal(get('#tariff-publish').disabled, false);
  showReport(report);
  assert.equal(input.value, '650');
  assert.match(get('#tariff-review').textContent, /500 → 650/);
  showReport({ ...report, prices: { version: 'v2', input_points: 700 } });
  assert.equal(input.value, '650');
  assert.match(get('#tariff-review').textContent, /v2.*700/);
  assert.equal(get('#tariff-publish').disabled, true);
  resetStatistics();
  assert.equal(tariffDirty(), false);
  assert.equal(get('#tariff-card').hidden, true);
});

test('刷新保留原读数，筛选切换和退出时丢弃旧请求', async t => {
  const { reportReader } = await import('./ui/report-reader.js');
  const refresh = new Element();
  const status = get('#report-status');
  let value;
  const reader = reportReader({
    label: '积分', status, refresh,
    clear() { value = null; },
    render(data) { value = data.points; },
  });
  let reply = Promise.resolve(Response.json({ points: 12 }));
  t.mock.method(globalThis, 'fetch', () => reply);
  await reader.load('/statistics?days=7');
  assert.equal(value, 12);
  assert.equal(status.hidden, true);

  const slow = Promise.withResolvers();
  reply = slow.promise;
  const failed = reader.load('/statistics?days=7');
  assert.equal(value, 12);
  assert.equal(refresh.disabled, true);
  slow.resolve(Response.json({}, { status: 503 }));
  await failed;
  assert.equal(refresh.disabled, false);
  assert.equal(value, 12);
  assert.match(status.text(), /上次读取的积分/);

  const prior = Promise.withResolvers();
  reply = prior.promise;
  const previous = reader.load('/statistics?days=7');
  reply = Promise.resolve(Response.json({}, { status: 503 }));
  await reader.load('/statistics?days=30');
  prior.resolve(Response.json({ points: 100 }));
  await previous;
  assert.equal(value, null);
  assert.match(status.text(), /未能读取积分/);
  assert.doesNotMatch(status.text(), /上次/);

  reply = Promise.resolve(Response.json({ points: 0 }));
  const pending = reader.load('/statistics?days=30');
  reader.reset();
  await pending;
  assert.equal(value, null);
  assert.equal(status.hidden, true);
  assert.equal(refresh.disabled, false);
});
