import assert from 'node:assert/strict';
import { test } from 'node:test';
import { setImmediate } from 'node:timers/promises';

class Element extends EventTarget {
  classList = { toggle() {}, remove() {} };
  setAttribute(name, value) {
    if (name === 'aria-label') elements.set(value, this);
  }
  replaceChildren() {}
  append() {}
  showModal() { this.open = true; }
}

const elements = new Map();
function select(selector) {
  if (!elements.has(selector)) elements.set(selector, new Element());
  return elements.get(selector);
}
globalThis.Node = Element;
globalThis.ResizeObserver = class {};
globalThis.sessionStorage = { getItem: () => null };
globalThis.document = Object.assign(new EventTarget(), {
  querySelector: select,
  getElementById: id => select('#' + id),
  querySelectorAll: () => [],
  createElement: () => new Element(),
  createElementNS: () => new Element(),
  createTextNode: String,
});

test('反馈翻页后旧详情不再弹窗，新一页仍能查看详情', async () => {
  const { loadFeedback } = await import('./ui/feedback.js');
  let finishDetail;
  globalThis.fetch = async (path) => {
    const url = new URL(path, 'https://admin.test');
    if (url.pathname.endsWith('/feedback/1')) {
      return new Promise(resolve => { finishDetail = resolve; });
    }
    if (url.pathname.endsWith('/feedback/21')) return Response.json({ id: '21', content: '新反馈' });
    const offset = Number(url.searchParams.get('offset'));
    const data = Array.from({ length: Math.min(20, 21 - offset) }, (_, i) => ({ id: String(offset + i + 1) }));
    return Response.json({ data, total: 21 });
  };
  await loadFeedback();
  elements.get('查看反馈 1').dispatchEvent(new Event('click'));
  select('#feedback-next').dispatchEvent(new Event('click'));
  assert.equal(select('#feedback-next').disabled, true);
  assert.equal(select('#feedback-page').textContent, '');
  await setImmediate();
  assert.equal(select('#feedback-prev').disabled, false);
  assert.equal(select('#feedback-page').textContent, '第 21–21 条，共 21 条');
  finishDetail(Response.json({ id: '1', content: '旧反馈' }));
  await setImmediate();
  assert.ok(!select('#feedback-dialog').open);
  elements.get('查看反馈 21').dispatchEvent(new Event('click'));
  await setImmediate();
  assert.equal(select('#feedback-dialog').open, true);
  assert.equal(select('#feedback-content').textContent, '新反馈');
});
