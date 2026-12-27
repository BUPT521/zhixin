import assert from 'node:assert/strict';
import { test } from 'node:test';
import { setImmediate } from 'node:timers/promises';
import { elements, select } from './list-dom.mjs';

test('问题和事件分别提示失败，重试与翻页保留当前事件且不重复', async () => {
  const { loadErrors } = await import('./ui/errors.js');
  const issue = { id: '1', summary: '读取记录失败' };
  const first = { id: 'a', summary: '读取记录' };
  const second = { id: 'b', summary: '再次读取' };
  let failed = true;
  let lastDetail = '';
  globalThis.fetch = async path => {
    const { pathname, searchParams } = new URL(path, 'https://admin.test');
    if (pathname.endsWith('/issues')) return Response.json({ issues: [issue] });
    if (pathname.endsWith('/issues/1')) return Response.json({}, { status: 502 });
    if (pathname.endsWith('/events')) {
      if (failed) return Response.json({}, { status: 502 });
      if (searchParams.has('cursor')) return Response.json({ events: [first, second] });
      return Response.json({ events: [first], next_cursor: 'older' });
    }
    lastDetail = pathname;
    return Response.json({ frames: [] });
  };

  await loadErrors();
  elements.get('查看错误问题 1').dispatchEvent(new Event('click'));
  await setImmediate();
  assert.equal(select('#error-detail-banner').hidden, false);
  assert.equal(select('#error-events-banner').hidden, false);
  assert.equal(select('#error-event-detail').children.length, 0);
  const more = select('#error-events-more');
  assert.equal(more.hidden, false);
  assert.equal(more.disabled, false);

  failed = false;
  more.dispatchEvent(new Event('click'));
  await setImmediate();
  assert.equal(select('#error-detail-banner').hidden, false);
  assert.equal(select('#error-events-banner').hidden, true);
  assert.match(lastDetail, /events\/a$/);
  more.dispatchEvent(new Event('click'));
  await setImmediate();
  const list = select('#error-event-list');
  assert.equal(list.children.length, 2);
  assert.equal(more.hidden, true);
  const row = list.children[1];
  row.dispatchEvent(new Event('click'));
  await setImmediate();
  assert.match(lastDetail, /events\/b$/);
  assert.equal(list.children[1], row);
});
