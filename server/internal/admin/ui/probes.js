import { $, state, api, el, copyChip, askConfirm, toast } from './shared.js';
import { sameProviderConfig, loadCatalog, catalogPath, providerProbePath } from './catalog.js';
import { editModel } from './model-editor.js';

const dashEmbeddingPath = '/services/embeddings/text-embedding/text-embedding';

function probeModels(p, names) {
  const search = el('input', { type: 'search', placeholder: '搜索上游模型名', 'aria-label': '搜索上游模型名' });
  const count = el('span', { class: 'sub' });
  const list = el('div', { class: 'probe-models' });
  const render = () => {
    const query = search.value.trim().toLowerCase();
    const matches = names.filter((name) => name.toLowerCase().includes(query));
    count.textContent = `${matches.length} / ${names.length} 个模型`;
    list.replaceChildren(...matches.map((name) =>
      el('div', { class: 'probe-model-row' }, copyChip(name),
        [...name].length > 128 ? el('span', { class: 'sub' }, '名称超过 128 字')
          : el('button', { class: 'ghost sm', type: 'button', 'aria-label': `用 ${name} 新增模型`,
            onclick: () => editModel(null, { source: p, upstream: name }) }, '新增模型'),
      )));
    if (!matches.length) list.append(el('p', { class: 'hint' }, '没有匹配的模型，请更换关键词。'));
    list.scrollTop = 0;
  };
  search.addEventListener('input', render);
  render();
  return el('div', { class: 'probe-browser' },
    el('div', { class: 'probe-summary' }, search, count),
    list,
    el('p', { class: 'hint' }, (names.length === 500 ? '仅返回前 500 项。' : '') +
      '点击名称复制。读取列表无法验证模型调用权限，请在配置路由后单独测试模型。'),
  );
}

function probeError(result) {
  const hint = {
    401: '请核对来源密钥及其有效期。',
    403: '请核对密钥权限和上游访问限制。',
    404: '请核对基础地址、协议和接口路径。',
    429: '上游限制了请求，请检查额度或稍后重试。',
  }[result.status];
  return hint || result.error || '没有收到有效的测试结果，请稍后重试。';
}

let pendingProviderProbe;
async function testProvider(p) {
  if (pendingProviderProbe?.id === p.id && !pendingProviderProbe.signal.aborted) return;
  const native = p.protocol === 'dashscope';
  const embedding = native && state.models.find(m => m.kind === 'embedding' && m.routes.some(r => r.provider_id === p.id));
  if (native) {
    if (!embedding) {
      showProbe('尚未配置嵌入路由',
        el('p', { class: 'hint' }, '百炼原生来源需要通过嵌入模型测试连接。尚未发送请求。'),
        el('button', { type: 'button', class: 'ghost', onclick: () => editModel(null, { source: p }) }, '新增嵌入模型'));
      return;
    }
    const route = embedding.routes.find(r => r.provider_id === p.id);
    if (!await askConfirm({
      title: '向百炼发送嵌入请求？',
      message: embedding.name + ' 将通过 ' + p.id + ' 向 ' + route.upstream_model + ' 发送一段测试文字。上游可能计费，不扣用户积分。',
      ok: '发送测试',
    })) return;
  }
  const title = `测试来源 ${p.id}`;
  const target = el('div', { class: 'sub mono' }, native
    ? `POST ${p.base_url}${dashEmbeddingPath}`
    : `GET ${p.base_url}/models`);
  const signal = beginProbe(title, target);
  pendingProviderProbe = { id: p.id, signal };
  document.addEventListener('admin:catalog-updated', () => {
    const current = state.providers.find((item) => item.id === p.id);
    if (!sameProviderConfig(p, current)) {
      state.upstreamNames.delete(p.id);
      closeProbe();
    }
  }, { signal });
  const retry = el('button', { type: 'button', class: 'ghost sm', onclick: () => testProvider(p) }, '重新测试');
  try {
    const r = await api('POST', providerProbePath(p, embedding), null, signal);
    if (signal.aborted) return;
    const names = [...new Set(r.models || [])];
    if (r.ok && !native) state.upstreamNames.set(p.id, names);
    else state.upstreamNames.delete(p.id);
    const needsRoute = native && !r.ok && !r.status &&
      !state.models.some((m) => m.kind === 'embedding' && m.routes.some((route) => route.provider_id === p.id));
    showProbe(title, target,
      el('div', { class: 'probe-summary' },
        el('span', { class: 'badge ' + (r.ok ? 'ok' : 'bad') }, r.ok ? (native ? '向量响应正常' : '列表读取成功') : '测试失败'),
        r.latency_ms || r.status ? el('span', { class: 'tag' }, `耗时 ${r.latency_ms} ms`) : null,
        r.status ? el('span', { class: 'tag' }, `HTTP ${r.status}`) : null,
        retry,
      ),
      !r.ok ? el('p', { class: 'form-error' }, needsRoute && r.error?.includes('configure an embedding route')
        ? '百炼原生协议需要先配置嵌入路由，才能发送测试请求。' : probeError(r)) : null,
      r.ok && names.length ? probeModels(p, names) : null,
      r.ok && !native && !names.length ? el('p', { class: 'hint' }, '来源没有列出模型，可以手动填写上游模型名。') : null,
      needsRoute || (r.ok && !names.length) ? el('div', {}, el('button', {
        type: 'button', class: 'ghost sm', onclick: () => editModel(null, { source: p }),
      }, native ? '新增嵌入模型' : '手动新增模型')) : null,
    );
  } catch (err) {
    if (!signal.aborted && !staleProbe(err)) showProbe(title, target, el('div', { class: 'probe-summary' },
      el('p', { class: 'form-error' }, err.status ? err.message : '测试请求未完成，请检查后台连接后重试。'), retry));
  } finally {
    if (pendingProviderProbe?.signal === signal) pendingProviderProbe = null;
  }
}

function staleProbe(err) {
  if (err.status !== 409) return false;
  closeProbe();
  toast(err.message, { error: true });
  loadCatalog();
  return true;
}

function previewModel(m) {
  const title = '调度预览 · ' + m.name;
  const configuredWeight = (item) => m.routes.find((route) =>
    route.provider_id === item.provider_id && route.upstream_model === item.upstream_model &&
    route.priority === item.priority)?.weight;
  const signal = beginProbe(title);
  const tools = el('input', { type: 'checkbox' });
  const images = el('input', { type: 'checkbox' });
  const tokens = el('input', { type: 'number', required: true, value: 1024, min: 1, max: 100000000 });
  const wait = el('input', { type: 'number', required: true, value: 30000, min: 1, max: 1800000 });
  const session = el('input', { maxlength: 64, value: 'preview', pattern: '[A-Za-z0-9_\\-]{1,64}', required: true });
  const submit = el('button', { type: 'submit', class: 'ghost sm' }, '重新预览');
  const result = el('div', { 'aria-live': 'polite' });
  const form = el('form', { class: 'route-preview' },
    el('div', { class: 'route-grid-bottom' },
      el('label', { class: 'route-field' }, '模拟会话标识', session),
      el('label', { class: 'route-field' }, '预计总 Token', tokens),
      el('label', { class: 'route-field' }, '首字时限（毫秒）', wait),
    ),
    el('div', { class: 'route-footer-row' },
      m.kind === 'chat' ? el('label', { class: 'check' }, tools, '需要工具') : null,
      m.kind === 'chat' ? el('label', { class: 'check' }, images, '带图片') : null,
      submit,
    ),
  );
  showProbe(title, el('p', { class: 'field-hint' },
    '读取已保存的配置和实时健康状态，不请求上游。用量显示已配置限额的来源与路由之间的较大值。'), form, result);
  const run = async () => {
    if (submit.disabled) return;
    submit.disabled = true;
    result.textContent = '正在读取调度状态…';
    try {
      const query = new URLSearchParams({
        preview: true, tokens: tokens.value, wait_ms: wait.value, session: session.value,
        tools: tools.checked, images: images.checked,
      });
      const r = await api('POST', catalogPath('models', m.name, m, '/test', query), null, signal);
      if (signal.aborted) return;
      result.replaceChildren(
        el('p', { class: 'model-meta-line' }, '模型版本 ' + r.model_version + (r.ok ? ' · 可调度' : ' · 无可用路由')),
        el('ol', { class: 'probe-attempts' }, r.preview.map((item) =>
          el('li', {},
            el('span', { class: 'badge ' + (item.rank ? 'ok' : 'off') }, item.rank ? '第 ' + item.rank + ' 顺位' : '排除'),
            el('span', { class: 'mono' }, item.provider_id + ' → ' + item.upstream_model),
            el('span', { class: 'tag' }, '优先级 ' + item.priority),
            el('span', { class: 'tag' }, '配置权重 ' + (configuredWeight(item) ?? '待刷新')),
            el('span', {}, item.reason),
            el('span', { class: 'sub' }, '在途 ' + item.in_flight + ' · RPM ' + item.requests + ' · TPM ' + item.tokens),
            item.first_output_ms ? el('span', { class: 'sub' }, '近期首字 ' + item.first_output_ms + ' ms') : null,
          ))),
      );
    } catch (e) {
      if (!signal.aborted && !staleProbe(e)) result.textContent = e.message;
    } finally {
      submit.disabled = false;
    }
  };
  form.addEventListener('submit', (e) => { e.preventDefault(); run(); });
  run();
}

async function testModel(m, route) {
  const title = route ? `探测 ${m.name} · ${route.provider_id} / ${route.upstream_model}` : `测试模型 ${m.name}`;
  const query = route ? { provider_id: route.provider_id, upstream_model: route.upstream_model } : {};
  const target = route ? '仅向这条路由发送测试请求。' : '按调度顺序发送测试请求，失败时可能尝试其他来源。';
  if (!await askConfirm({
    title: title + '？',
    message: target + '上游可能计费，测试会更新健康状态，不扣用户积分。只想核对顺序时可使用“调度预览”。',
    ok: '发送测试',
  })) return;
  const signal = beginProbe(title);
  try {
    const r = await api('POST', catalogPath('models', m.name, m, '/test', query), null, signal);
    if (signal.aborted) return;
    const attempts = r.attempts || [];
    showProbe(title,
      el('div', { class: 'probe-summary' },
        el('span', { class: 'badge ' + (r.ok ? 'ok' : 'bad') }, r.ok ? '可用' : '不可用'),
        el('span', { class: 'tag' }, `耗时 ${r.latency_ms} ms`),
        r.status ? el('span', { class: 'tag' }, `HTTP ${r.status}`) : null,
        r.dimensions ? el('span', { class: 'tag' },
          `返回向量 ${r.dimensions} 维` + (m.dimensions && m.dimensions !== r.dimensions ? `（配置为 ${m.dimensions} 维）` : '')) : null,
      ),
      attempts.length ? el('ol', { class: 'probe-attempts', 'aria-label': '实际尝试顺序' }, attempts.map((attempt) =>
        el('li', {},
          el('span', { class: 'mono' }, `${attempt.provider_id} → ${attempt.upstream_model}`),
          el('span', { class: 'badge ' + (attempt.ok ? 'ok' : 'bad') }, attempt.ok ? '成功' : attempt.error || '失败'),
          attempt.status && attempt.error !== `HTTP ${attempt.status}` ? el('span', { class: 'tag' }, `HTTP ${attempt.status}`) : null,
          attempt.recovery_probe ? el('span', { class: 'tag warn' }, '恢复试探') : null,
        ))) : null,
      r.error && r.error !== attempts.at(-1)?.error ? el('p', { class: 'form-error' }, r.error) : null,
    );
    loadCatalog();
  } catch (err) {
    if (!signal.aborted && !staleProbe(err)) showProbe(title, el('p', { class: 'form-error' }, err.message));
  }
}

let probeRequest;
function beginProbe(title, target) {
  probeRequest?.abort();
  probeRequest = new AbortController();
  showProbe(title, target, el('p', { class: 'hint' }, '请求中…'));
  window.scrollTo({ top: 0, behavior: 'smooth' });
  return probeRequest.signal;
}

function showProbe(title, ...nodes) {
  $('#probe-title').textContent = title;
  $('#probe-body').replaceChildren(...nodes.filter(Boolean));
  $('#probe').hidden = false;
}

function closeProbe() {
  probeRequest?.abort();
  $('#probe').hidden = true;
  $('#probe-title').textContent = '';
  $('#probe-body').replaceChildren();
}

$('#probe-close').addEventListener('click', closeProbe);

export { closeProbe, dashEmbeddingPath, testProvider, previewModel, testModel };
