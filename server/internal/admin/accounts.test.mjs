import assert from 'node:assert/strict';
import { test } from 'node:test';
import { setImmediate } from 'node:timers/promises';

// 只模拟列表使用的 DOM 和接口，搜索、翻页与渲染都走后台自己的事件处理器。
class Element extends EventTarget {
  classList = { add() {}, toggle() {}, remove() {} };
  scrollIntoView() {}
  focus() {}
  setAttribute(name, value) {
    if (name === 'aria-label') elements.set(value, this);
  }
  replaceChildren() {}
  append() {}
}

const elements = new Map();
function select(selector) {
  if (!elements.has(selector)) elements.set(selector, new Element());
  return elements.get(selector);
}
select('#quota-form').elements = { daily_points: new Element(), note: new Element() };
select('#grant-points').value = '';
select('#grant-note').value = '';
globalThis.Node = Element;
globalThis.ResizeObserver = class {};
const storage = new Map();
globalThis.sessionStorage = {
  getItem: (k) => (storage.has(k) ? storage.get(k) : null),
  setItem: (k, v) => storage.set(k, String(v)),
  removeItem: (k) => storage.delete(k),
};
globalThis.document = Object.assign(new EventTarget(), {
  querySelector: select,
  getElementById: (id) => select('#' + id),
  querySelectorAll: () => [],
  createElement: () => new Element(),
  createElementNS: () => new Element(),
  createTextNode: String,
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
});

test('手动增加额度在重试时复用请求号，支持跨弹窗保留、防重入、大额提醒与免扣提示', async () => {
  const { openAccountSearch } = await import('./ui/accounts.js');
  const sent = [];
  const confirms = [];
  let mode = '503';
  select('#tab-accounts').hidden = false;
  select('#quota-form').reset = () => {};
  select('#quota-form').dataset = {};
  select('#quota-dialog').showModal = () => { select('#quota-dialog').open = true; };
  select('#confirm-dialog').showModal = () => {
    select('#confirm-dialog').open = true;
    confirms.push({
      title: select('#confirm-title').textContent,
      message: select('#confirm-message').textContent,
    });
    queueMicrotask(() => {
      select('#confirm-dialog').open = false;
      select('#confirm-ok').dispatchEvent(new Event('click'));
    });
  };
  select('#confirm-dialog').close = () => { select('#confirm-dialog').open = false; };
  select('#quota-error').textContent = '';
  select('#quota-grants-rows').closest = () => null;
  select('#quota-points-charges').closest = () => null;
  select('#grant-submit').disabled = false;
  select('#grant-submit').textContent = '增加额度';
  const appendedRows = [];
  select('#quota-grants-rows').append = (row) => appendedRows.push(row);
  globalThis.fetch = async (path, init = {}) => {
    const url = new URL(path, 'https://admin.test');
    if (url.pathname === '/admin/v1/accounts') {
      return Response.json({ data: [{ id: 'u1', identities: [], quota: { daily_points: 10, default_daily_points: 10, note: '' } }], total: 1 });
    }
    if (url.pathname === '/admin/v1/accounts/u1') {
      return Response.json({
        id: 'u1', identities: [], quota: { daily_points: 10, default_daily_points: 10, note: '' },
        points: { enabled: false, charged_today: 0, charges: [], grant_total: 0, grant_remaining: 0, grant_used_today: 0, grant_waived_today: 3, grants: [] },
      });
    }
    if (url.pathname === '/admin/v1/accounts/u1/points/grants') {
      sent.push(JSON.parse(init.body));
      if (mode === '503') {
        mode = 'ok';
        return new Response(JSON.stringify({ code: 'unavailable', detail: '临时失败' }), { status: 503 });
      }
      if (mode === '409') {
        mode = 'ok';
        return new Response(JSON.stringify({ code: 'conflict', detail: '请求号冲突' }), { status: 409 });
      }
      return Response.json({
        enabled: false, charged_today: 0, charges: [],
        grant_total: 100, grant_remaining: 100, grant_used_today: 0, grant_waived_today: 0,
        grants: [{ id: 'pg_0123456789abcdef', points: 100, note: '内测', created_at: '2026-12-29T12:00:00Z' }],
      });
    }
    throw new Error('unexpected fetch: ' + url.pathname);
  };

  const shared = await import('./ui/shared.js');
  select('#confirm-ok').addEventListener('click', () => shared.settleConfirm(true));
  select('#confirm-cancel').addEventListener('click', () => shared.settleConfirm(false));

  openAccountSearch('u1');
  await setImmediate();
  elements.get('查看 u1 的账号详情').dispatchEvent(new Event('click'));
  await setImmediate();
  await setImmediate();
  assert.equal(select('#quota-grants-total').textContent, '0');
  assert.equal(select('#quota-grants-waived').hidden, false);
  assert.match(select('#quota-grants-waived').textContent, /3/);

  // 连点两次仅打开一次确认弹窗（防重入）；首次 503 保留待确认请求号。
  select('#grant-points').value = '100';
  select('#grant-note').value = '内测';
  select('#grant-submit').dispatchEvent(new Event('click'));
  select('#grant-submit').dispatchEvent(new Event('click'));
  await setImmediate();
  await setImmediate();
  assert.equal(confirms.length, 1);
  assert.equal(sent.length, 1);
  assert.equal(sent[0].points, 100);
  assert.equal(sent[0].note, '内测');
  assert.ok(sent[0].request_id);

  // 关闭并重开弹窗，未确认的相同参数应继续复用 sessionStorage 中的 request_id。
  elements.get('查看 u1 的账号详情').dispatchEvent(new Event('click'));
  await setImmediate();
  await setImmediate();
  select('#grant-points').value = '100';
  select('#grant-note').value = '内测';
  select('#grant-submit').dispatchEvent(new Event('click'));
  await setImmediate();
  await setImmediate();
  assert.equal(sent.length, 2);
  assert.equal(sent[1].request_id, sent[0].request_id);
  assert.equal(select('#quota-grants-total').textContent, '100');
  assert.equal(select('#quota-grants-waived').hidden, true);
  assert.equal(select('#grant-points').value, '');
  assert.equal(select('#grant-note').value, '');
  assert.equal(appendedRows.length, 1);
  assert.equal(storage.size, 0);

  // 409 明确拒绝后清除待确认记录，下次提交生成新请求号，且大额触发提醒文案。
  mode = '409';
  select('#grant-points').value = '10000';
  select('#grant-note').value = '大额测试';
  select('#grant-submit').dispatchEvent(new Event('click'));
  await setImmediate();
  await setImmediate();
  assert.equal(sent.length, 3);
  assert.notEqual(sent[2].request_id, sent[0].request_id);
  assert.match(confirms.at(-1).title, /大额发放提醒/);
  assert.equal(storage.size, 0);

  select('#grant-points').value = '10000';
  select('#grant-note').value = '大额测试';
  select('#grant-submit').dispatchEvent(new Event('click'));
  await setImmediate();
  await setImmediate();
  assert.equal(sent.length, 4);
  assert.notEqual(sent[3].request_id, sent[2].request_id);
});
