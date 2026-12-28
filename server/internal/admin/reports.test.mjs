import assert from 'node:assert/strict';
import { test } from 'node:test';

class ChartNode extends EventTarget {
  attrs = {};
  children = [];
  setAttribute(name, value) { this.attrs[name] = value; }
  append(...nodes) { this.children.push(...nodes); }
  replaceChildren(...nodes) { this.children = nodes; }
  querySelector() { return null; }
}
globalThis.ResizeObserver = class { observe() {} };
globalThis.document = Object.assign(new EventTarget(), {
  querySelector: () => new EventTarget(),
  querySelectorAll: () => [],
  createElement: () => new ChartNode(),
  createElementNS: () => new ChartNode(),
});
const { renderBarChart } = await import('./ui/shared.js');
const { usagePoints, usageSummary } = await import('./ui/key-usage.js');
const { featureRate, hasRetentionData } = await import('./ui/retention.js');

function usage(chat, embedding) {
  const counts = (cost, failures) => ({
    cost_micro_yuan: cost, reserved_micro_yuan: 10, attempts: 3, failures,
  });
  return { chat: counts(chat, 1), embedding: counts(embedding, 0) };
}

test('积分合计保留最小记账单位，按日筛选同时改变用量与尝试次数', () => {
  const day = '2026-11-30';
  const keys = [
    { user_id: 'x', key_id: '', ...usage(2001, 1), daily: { [day]: usage(1, 0) } },
    { user_id: 'x', key_id: 'a', ...usage(1, 3999), daily: { '2026-12-01': usage(1, 3999) } },
  ];
  const period = usageSummary(keys, '', 'total', true);
  assert.equal(usagePoints(period.summary.total, 2000), '3.001');
  assert.equal(period.rows[0].key.key_id, 'a');
  const result = usageSummary(keys, day, 'chat', false);
  assert.equal(result.rows.length, 1);
  assert.equal(usagePoints(result.summary.total, 2000), '0.0005');
  assert.equal(result.summary.attempts, 6);
  assert.equal(result.summary.failures, 1);
  assert.equal(result.summary.reserved, 20);
  assert.equal(usagePoints(0, 0), '—');
  assert.equal(usageSummary(keys, '2026-12-02', 'total', true).rows.length, 0);
});

test('没有匿名安装时仍可核对登录账号，缺失或不完整的功能上报不绘制百分比', () => {
  const report = { daily: [{ users: 0, devices: 0, installs: 0 }], cohorts: [] };
  assert.equal(hasRetentionData(report), false);
  report.daily[0].users++;
  assert.equal(hasRetentionData(report), true);
  assert.equal(featureRate(undefined, 0), '未上报');
  assert.equal(featureRate(0, 0), '无活跃记录');
  assert.equal(featureRate(6, 5), '上报不完整');
  assert.equal(featureRate(0, 5), '0%');
  assert.equal(featureRate(1, 4), '25%');
});

test('从桌面缩至窄屏时，180 天的每根柱和高亮都在当天范围内', () => {
  const days = Array.from({ length: 180 }, (_, i) => ({ day: String(i), users: 1, devices: 2 }));
  const series = [{ key: 'users' }, { key: 'devices' }];
  for (const clientWidth of [23, 305, 960]) {
    for (const stacked of [true, false]) {
      const container = Object.assign(new ChartNode(), { clientWidth });
      renderBarChart(container, { days, series, stacked });
      const columns = container.children[0].children.filter(node => node.attrs['data-day']);
      assert.equal(columns.length, days.length);
      for (const col of columns) {
        const { x, width } = col.children.at(-1).attrs;
        assert.ok(Number(width) > 0);
        for (const { attrs } of col.children.slice(0, -1)) {
          assert.ok(Number(attrs.width) > 0);
          assert.ok(Number(attrs.x) >= Number(x));
          assert.ok(Number(attrs.x) + Number(attrs.width) <= Number(x) + Number(width));
        }
      }
    }
  }
});
