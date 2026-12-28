import assert from 'node:assert/strict';
import { test } from 'node:test';
import { setImmediate } from 'node:timers/promises';

// 只模拟列表使用的 DOM 和接口，搜索、翻页与渲染都走后台自己的事件处理器。
class Element extends EventTarget {
  classList = { toggle() {}, remove() {} };
  setAttribute(name, value) {
    if (name === 'aria-label') elements.set(value, this);
  }
  replaceChildren(...children) { this.children = children; }
  append(text) { this.textContent = text; }
}

const elements = new Map();
function select(selector) {
  if (!elements.has(selector)) elements.set(selector, new Element());
  return elements.get(selector);
}
select('#quota-form').elements = { daily_points: new Element() };
globalThis.Node = Element;
globalThis.ResizeObserver = class {};
globalThis.sessionStorage = { getItem: () => null };
globalThis.document = Object.assign(new EventTarget(), {
  querySelector: select,
  querySelectorAll: () => [],
  createElement: () => new Element(),
  createElementNS: () => new Element(),
  createTextNode: String,
});

test('后台提示合并短句并保留版本号和小数点', async () => {
  const { toast } = await import('./ui/shared.js');
  toast(' 模型 v1.2。\n额度 2.5 积分. ', { error: true });
  clearTimeout(toast.timer);
  assert.equal(select('#toast').children[1].textContent, '模型 v1.2，额度 2.5 积分');
});

test('搜索结果减少后刷新末页，保留筛选词并返回最后一个有效页', async () => {
  const { openAccountSearch } = await import('./ui/accounts.js');
  let total = 41;
  const requests = [];
  globalThis.fetch = async (path) => {
    const params = new URL(path, 'https://admin.test').searchParams;
    const offset = Number(params.get('offset'));
    requests.push([params.get('query'), offset]);
    const length = Math.max(0, Math.min(total - offset, Number(params.get('limit'))));
    const data = Array.from({ length }, (_, i) => ({ id: String(offset + i), identities: [], quota: {} }));
    return Response.json({ data, total });
  };
  openAccountSearch('example');
  await setImmediate();
  for (let i = 0; i < 2; i++) {
    select('#account-next').dispatchEvent(new Event('click'));
    await setImmediate();
  }
  assert.equal(select('#account-page').textContent, '第 41–41 个，共 41 个');
  total = 25;
  select('#refresh-accounts').dispatchEvent(new Event('click'));
  await setImmediate();
  assert.equal(select('#account-page').textContent, '第 21–25 个，共 25 个');
  assert.deepEqual(requests.slice(-2), [['example', 40], ['example', 20]]);
  total = 20;
  select('#refresh-accounts').dispatchEvent(new Event('click'));
  await setImmediate();
  assert.equal(select('#account-page').textContent, '第 1–20 个，共 20 个');
  assert.deepEqual(requests.slice(-2), [['example', 20], ['example', 0]]);
  assert.equal(select('#account-prev').disabled, true);
  assert.equal(select('#account-next').disabled, true);
});

test('更换搜索条件后旧账号的详情请求失败，不再向新列表报错', async () => {
  const { openAccountSearch } = await import('./ui/accounts.js');
  const toast = select('#toast');
  toast.hidden = true;
  let rejectDetail;
  globalThis.fetch = async (path) => {
    const url = new URL(path, 'https://admin.test');
    if (url.pathname === '/admin/v1/accounts/first') {
      return new Promise((_, reject) => { rejectDetail = reject; });
    }
    const id = url.searchParams.get('query');
    return Response.json({ data: [{ id, identities: [], quota: {} }], total: 1 });
  };
  openAccountSearch('first');
  await setImmediate();
  elements.get('查看 first 的账号详情').dispatchEvent(new Event('click'));
  openAccountSearch('second');
  await setImmediate();
  assert.equal(select('#account-summary').textContent, '搜索“second”，匹配 1 个账号');
  rejectDetail(new Error('旧账号详情读取失败'));
  await setImmediate();
  assert.equal(toast.hidden, true);
  assert.equal(select('#account-status').hidden, true);
});

test('账号详情的错误原文留在列表页，不进入短提示', async () => {
  const { openAccountSearch } = await import('./ui/accounts.js');
  const reason = '读取账号详情失败。' + '需核对的详细信息'.repeat(10);
  select('#toast').hidden = true;
  globalThis.fetch = async (path) => {
    if (path.endsWith('/accounts/detail')) return Response.json({ detail: reason }, { status: 400 });
    return Response.json({ data: [{ id: 'detail', identities: [], quota: {} }], total: 1 });
  };
  openAccountSearch('detail');
  await setImmediate();
  elements.get('查看 detail 的账号详情').dispatchEvent(new Event('click'));
  await setImmediate();
  assert.equal(select('#account-status').hidden, false);
  assert.equal(select('#account-status').children[1].textContent, reason);
  assert.equal(select('#toast').hidden, true);
});
