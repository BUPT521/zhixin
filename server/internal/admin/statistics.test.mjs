import assert from 'node:assert/strict';
import { test } from 'node:test';

class Element extends EventTarget {
  children = [];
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
  querySelectorAll: selector => selector === '#tariff-editor input' ? [input] : [],
  createElement: () => new Element(),
  createTextNode: textContent => Object.assign(new Element(), { textContent }),
});
const { showReport, resetStatistics } = await import('./ui/statistics.js');

test('同一任务换路保留两笔采购、一次积分和独立核销，空分母无百分比', () => {
  const zero = new Proxy({}, { get: (obj, key) => obj[key] ?? 0 });
  const initial = { model: 'chat', provider_id: 'one', route: 'one', first_attempts: 1,
    attempts: 1, capacity: 0, latency: 0, cache_reports: 0, cached: 0, inputs: 0, cost: 3000 };
  const f = {
    tasks: { total: 1, pending: 0, canceled: 0, complete: 1, failed: 0, graded: 0,
      grades: 0, no_output: 0, rescued: 1, initial_failures: 1 },
    points: { total: 2.4, paid: 1.4, free: 1, reserved: 0, api: 0 },
    procurement: { attempts: 2, total: 12000, failed: 3000, standby: 9000,
      covered: 2, settled: 2, reserved: 0, cache_saved: 0, retried: 9000, reported: 12000, estimated: 0, unknown: 0 },
    payments: zero, routes: [initial, { ...initial, provider_id: 'two', first_attempts: 0, cost: 9000 }],
    failures: [], anomalies: [], from_day: '2026-12-26', to_day: '2026-12-26',
    prices: { version: 'v1', input_points: 100, cached_input_points: 2, output_points: 400, peak_multiplier: 2, embedding_points: 25, pdf_page_points: 5 },
  };
  showReport(f);
  const body = get('#stats-content').text();
  for (const expected of ['2.4','1.4','0.012','0.003','0.009','挽回 1 / 首选失败 1','100.0%','—']) assert.ok(body.includes(expected), expected);
  assert.doesNotMatch(body, /NaN|Infinity/);
  assert.equal(get('#tariff-version').textContent, 'v1');
  assert.equal(input.value, 100);
  showReport({ ...f, tasks: zero, procurement: zero, routes: [] });
  assert.match(get('#stats-content').text(), /暂无记录/);
  assert.doesNotMatch(get('#stats-content').text(), /NaN|Infinity|100\.0%/);
  resetStatistics();
  assert.equal(get('#stats-content').children.length, 0);
  assert.equal(get('#stats-report').hidden, true);
});
