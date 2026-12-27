import assert from 'node:assert/strict';
import { test } from 'node:test';

const app = new EventTarget();
const toast = { replaceChildren() { this.text = ''; } };
globalThis.ResizeObserver = class {};
globalThis.document = Object.assign(new EventTarget(), {
  querySelector: selector => selector === '#toast' ? toast : app,
  querySelectorAll: () => [],
});

const { api, apiResult, state, endSession, markClean, isDirty } = await import('./ui/shared.js');

test('重新登录同一令牌后，旧请求既不能回填数据也不能结束新会话', async () => {
  let expired = 0;
  globalThis.document.addEventListener('admin:unauthorized', () => expired++);
  for (const status of [200, 401, 204]) {
    const delayed = Promise.withResolvers();
    globalThis.fetch = () => delayed.promise;
    state.token = 'same';
    const old = api('GET', '/catalog');
    toast.text = '上次查询的反馈内容';
    endSession();
    assert.equal(toast.hidden, true);
    assert.equal(toast.text, '');
    state.token = 'same';
    delayed.resolve(status === 204 ? new Response(null, { status }) : Response.json({}, { status }));
    await assert.rejects(old, { name: 'AbortError' });
  }
  assert.equal(expired, 0);
  globalThis.fetch = async () => Response.json({}, { status: 401 });
  await assert.rejects(api('GET', '/catalog'), { status: 401 });
  assert.equal(expired, 1);
});

test('代理错误页和中断的写入不能报告成功，后台错误保留请求编号', async () => {
  globalThis.fetch = async () => new Response('<html>proxy</html>');
  await assert.rejects(api('GET', '/catalog'), /响应/);
  globalThis.fetch = async () => { throw new TypeError('fetch failed'); };
  await assert.rejects(api('PUT', '/settings', {}), /未能确认操作结果/);
  globalThis.fetch = async () => Response.json({ request_id: 'trace-example' }, { status: 500 });
  await assert.rejects(api('GET', '/catalog'), /trace-example/);
  globalThis.fetch = async () => Response.json({
    extra: { catalog_committed: true }, detail: '变更已写入数据库。', request_id: 'route-example',
  }, { status: 500 });
  await assert.rejects(api('PUT', '/models/chat', {}), /变更已写入数据库。请求编号 route-example/);
  globalThis.fetch = async () => Response.json({
    code: 'upstream_failed', detail: '请核对 event:write 权限', request_id: 'trace-issue',
  }, { status: 502 });
  await assert.rejects(api('PUT', '/errors/issues/1', {}), /event:write.*trace-issue/);
});

test('修改和撤回编辑均按实际内容判断，表单值不写入页面属性', () => {
  const original = globalThis.FormData;
  const form = { value: '初始内容', dataset: {} };
  globalThis.FormData = class {
    constructor(form) { return [['note', form.value]]; }
  };
  try {
    markClean(form);
    assert.deepEqual(form.dataset, {});
    assert.equal(isDirty(form), false);
    form.value = '已修改';
    assert.equal(isDirty(form), true);
    form.value = '初始内容';
    assert.equal(isDirty(form), false);
  } finally {
    globalThis.FormData = original;
  }
});

test('设置使用已读取的版本保存，冲突保留服务端给出的说明', async () => {
  const headers = { ETag: '"one"' };
  globalThis.fetch = async () => Response.json([], { headers });
  const snapshot = await apiResult('GET', '/settings/service');
  assert.equal(snapshot.etag, headers.ETag);
  let expected;
  globalThis.fetch = async (_, init) => {
    expected = init.headers['If-Match'];
    return Response.json({ detail: '配置已更新' }, { status: 412 });
  };
  await assert.rejects(
    apiResult('PUT', '/settings/service', {}, undefined, snapshot.etag),
    { status: 412, message: '配置已更新' },
  );
  assert.equal(expected, headers.ETag);
});
