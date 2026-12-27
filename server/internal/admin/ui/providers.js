import {
  $, state, el, toast, copyChip,
  kindName, moment, clock, kpiCard, emptyCard, markClean,
  askConfirm, showError, clearError, runSave,
} from './shared.js';
import { catalogPath, loadCatalog, writeCatalog } from './catalog.js';
import { routeState, providerNeedsAttention } from './routing.js';
import { editModel } from './model-editor.js';
import { dashEmbeddingPath, testProvider, closeProbe } from './probes.js';

function resetProviderFilters(status = 'all') {
  $('#provider-status').value = status;
  $('#provider-protocol').value = 'all';
  $('#provider-search').value = '';
  $('#provider-search').dispatchEvent(new Event('input'));
}

function renderProviders() {
  const sources = state.providers;
  const linked = new Map(sources.map((p) => [p.id, new Map()]));
  for (const model of state.models) {
    for (const route of model.routes) {
      const models = linked.get(route.provider_id);
      if (!models) continue;
      if (!models.has(model)) models.set(model, []);
      models.get(model).push(route);
    }
  }
  const matches = {
    all: () => true,
    enabled: (p) => p.enabled,
    disabled: (p) => !p.enabled,
    attention: providerNeedsAttention,
    unused: (p) => !linked.get(p.id).size,
    keyless: (p) => !p.has_key,
  };
  const count = (key) => sources.filter(matches[key]).length;
  const issues = count('attention');
  $('#provider-kpis').replaceChildren(
    kpiCard({ label: '来源总数', value: sources.length, subs: [`${count('disabled')} 个已停用`] }),
    kpiCard({ label: '已启用', value: count('enabled'), subs: [`${sources.filter((p) => p.enabled && p.has_key).length} 个已配置密钥`] }),
    kpiCard({ label: '未关联模型', value: count('unused'), subs: [`${sources.length - count('unused')} 个已配置路由`] }),
    kpiCard({ label: '需关注', value: issues, tone: issues ? 'warn' : '', subs: ['启用中的异常来源'] }),
  );

  const query = $('#provider-search').value.trim().toLowerCase();
  const protocol = $('#provider-protocol').value;
  const status = $('#provider-status').value;
  const shown = sources.filter((p) => {
    if (!matches[status](p) || (protocol !== 'all' && p.protocol !== protocol)) return false;
    const names = [...linked.get(p.id)].flatMap(([m, routes]) => [m.name, ...routes.map((r) => r.upstream_model)]);
    return [p.name, p.id, p.base_url, p.note, ...names].join(' ').toLowerCase().includes(query);
  });
  $('#provider-count').textContent = `显示 ${shown.length} / ${sources.length} 个来源`;
  const list = $('#providers');
  if (!shown.length) {
    const empty = !sources.length;
    list.replaceChildren(emptyCard({
      icon: 'sources',
      title: empty ? '还没有上游来源' : '没有匹配的来源',
      desc: empty ? '先填写接口协议与基础地址。保存后，密钥仅显示末四位。' : '请尝试其他关键词或调整筛选条件。',
      action: el('button', { type: 'button', class: 'ghost', onclick: () => empty ? editProvider(null) : resetProviderFilters() },
        empty ? '新增来源' : '清空筛选'),
    }));
    return;
  }
  const expanded = new Set([...list.querySelectorAll('details[open]')].map((item) => item.dataset.provider));
  list.replaceChildren(...shown.map((p) => providerCard(p, linked.get(p.id), expanded.has(p.id))));
}

function providerCard(p, models, open) {
  const h = p.health || {};
  const attention = providerNeedsAttention(p);
  const badge = !p.enabled ? '已停用' : attention ? routeState[h.state] || '异常' : '已启用';
  const tone = !p.enabled ? 'off' : attention ? h.state === 'key_error' ? 'bad' : 'warn' : 'ok';
  const routes = [...models.values()].flat();
  const status = [];
  if (h.consecutive_failures) status.push(`连续失败 ${h.consecutive_failures} 次`);
  if (h.cooling_until) status.push('冷却至 ' + clock(h.cooling_until));
  if (h.last_success_at) status.push('最近成功 ' + moment(h.last_success_at));
  const action = (label, callback, cls = 'link') => el('button', {
    type: 'button', class: cls, 'aria-label': `${label} · ${p.id}`, onclick: callback,
  }, label);
  const refs = models.size ? el('details', { 'data-provider': p.id, open },
    el('summary', {}, `${models.size} 个模型 · ${routes.length} 条路由`),
    [...models].map(([m, rows]) => el('div', { class: 'provider-model' },
      el('button', { type: 'button', class: 'link', onclick: () => editModel(m) }, m.name),
      el('span', { class: 'sub' }, kindName[m.kind], m.enabled ? '' : ' · 模型停用'),
      el('div', {}, rows.map((r) => el('div', { class: 'sub mono' },
        r.upstream_model, ' · ', routeState[r.state] || r.state))),
    )),
  ) : el('span', { class: 'sub' }, '未关联模型');
  return el('article', { class: 'model-card provider-card' + (attention ? ' is-attention' : '') },
    el('div', { class: 'provider-head' },
      el('div', { class: 'provider-identity' },
        p.name && p.name !== p.id ? el('strong', {}, p.name) : copyChip(p.id),
        el('span', { class: 'badge ' + tone }, badge),
        p.name && p.name !== p.id ? copyChip(p.id) : null,
      ),
      el('div', { class: 'provider-actions' },
        action('测试连接', () => testProvider(p), 'ghost'),
        action('编辑', () => editProvider(p)),
        action('删除', () => deleteProvider(p, models), 'danger'),
      ),
    ),
    el('div', { class: 'provider-endpoint' },
      el('span', { class: 'tag' }, p.protocol === 'dashscope' ? '百炼原生 · 文本向量' : 'OpenAI 兼容'),
      copyChip(p.base_url),
      el('span', { class: 'sub' }, p.has_key ? '密钥 ••••' + (p.key_hint || '') : '未设密钥'),
    ),
    p.note ? el('div', { class: 'sub' }, p.note) : null,
    status.length ? el('div', { class: 'sub' }, status.join(' · ')) : null,
    h.last_error ? el('div', { class: 'sub provider-failure' },
      '最近错误', h.last_error_at ? '（' + moment(h.last_error_at) + '）' : '', '：', h.last_error) : null,
    el('div', { class: 'provider-links' }, refs,
      action('新增模型', () => editModel(null, { source: p }))),
  );
}

$('#provider-search').addEventListener('input', renderProviders);
$('#provider-status').addEventListener('change', renderProviders);
$('#provider-protocol').addEventListener('change', renderProviders);
$('#add-provider').addEventListener('click', () => editProvider(null));
$('#refresh-providers').addEventListener('click', loadCatalog);

let editingProvider = null;
const providerForm = $('#provider-form');
const providerExamples = {
  openai: 'https://api.openai.com/v1',
  dashscope: 'https://dashscope.aliyuncs.com/api/v1',
};

function referencedModels(p) {
  return p ? state.models.filter((m) => m.routes.some((r) => r.provider_id === p.id)) : [];
}

function editProvider(p) {
  editingProvider = p;
  const f = providerForm.elements;
  const models = referencedModels(p);
  providerForm.reset();
  f.id.value = p?.id || '';
  f.id.readOnly = Boolean(p);
  f.name.value = p?.name || '';
  f.base_url.value = p?.base_url || '';
  f.protocol.value = p ? p.protocol : 'openai';
  f.protocol.disabled = models.length > 0;
  f.api_key.value = '';
  $('#provider-clear-key-row').hidden = !p?.has_key;
  f.enabled.checked = p?.enabled ?? true;
  f.note.value = p?.note || '';
  f.limit_group.value = p?.limit_group || '';
  f.max_concurrent.value = p?.max_concurrent || 0;
  f.rpm.value = p?.rpm || 0;
  f.tpm.value = p?.tpm || 0;
  $('#provider-title').textContent = p ? '编辑来源' : '新增来源';
  $('#provider-desc').textContent = p ? '保存后立即生效，关联路由将使用新配置。' : '填写接口与密钥后保存，再为模型配置路由。';
  $('#provider-impact').textContent = models.length ? `已关联 ${models.length} 个模型` : '尚未关联模型';
  $('#provider-references').textContent = models.length
    ? models.map((m) => m.name).join('、') + '。如需切换协议，请先移除相关路由。'
    : '只有模型路由引用此来源后，才会向它转发模型请求。';
  updateProviderForm();
  $('#provider-dialog').showModal();
  providerForm.querySelector('.dialog-body').scrollTop = 0;
  markClean(providerForm);
  (p ? f.name : f.id).focus();
}

function providerAddress(value) {
  const raw = value.trim();
  if (!raw) return value ? { error: '请填写基础地址。' } : {};
  try {
    const url = new URL(raw);
    if (!/^https?:\/\/[^/]/i.test(raw) || /[\s\\?#]/.test(raw) || !url.hostname ||
        /@|:$/.test(raw.split('/')[2]) || url.port === '0') throw new Error();
    if (url.protocol !== 'https:' || ['localhost', 'localhost.', '[::1]'].includes(url.hostname) ||
        /^127(?:\.\d+){3}$/.test(url.hostname)) {
      return { error: '请填写可从公网访问的 HTTPS 地址。' };
    }
    const base = url.href.replace(/\/+$/, '');
    const path = decodeURIComponent(url.pathname).replace(/\/+$/, '');
    if (/\/v1\/(models|chat\/completions|responses|embeddings)$/.test(path) || path.endsWith(dashEmbeddingPath)) {
      return { error: '请去掉具体接口路径，服务端会自动添加。' };
    }
    if (base.length > 512) return { error: '地址编码后不能超过 512 个字符。' };
    return { base };
  } catch {
    return { error: '请填写完整的 HTTPS 地址，检查端口并去掉账号、空格、查询参数和片段。' };
  }
}

function updateProviderForm() {
  clearError('provider-error');
  const f = providerForm.elements;
  const p = editingProvider;
  const dash = f.protocol.value === 'dashscope';
  const { base, error } = providerAddress(f.base_url.value);
  const preview = $('#provider-preview');
  f.id.setCustomValidity(!p && state.providers.some((item) => item.id === f.id.value) ? '编号已存在，请更换编号。' : '');
  f.base_url.placeholder = providerExamples[f.protocol.value];
  f.base_url.setCustomValidity(error || '');
  $('#provider-example').hidden = Boolean(f.base_url.value.trim());
  preview.classList.toggle('warn', Boolean(error));
  if (!base) {
    preview.textContent = error || (dash ? '请填写百炼的公网 HTTPS 地址，通常以 /api/v1 结尾。' : '请填写公网 HTTPS 地址，通常以 /v1 结尾。聊天需要支持 Responses 接口。');
  } else {
    const paths = dash ? [dashEmbeddingPath] : ['/models', '/responses', '/embeddings'];
    preview.replaceChildren(
      el('strong', {}, '请求地址预览'),
      ...paths.map((path) => el('span', { class: 'mono' }, base + path)),
    );
  }

  const hint = $('#provider-key-hint');
  const changed = p?.has_key && base && base !== p.base_url;
  f.api_key.disabled = f.clear_key.checked;
  f.api_key.required = Boolean(changed && !f.clear_key.checked);
  if (f.clear_key.checked) f.api_key.placeholder = '不使用密钥';
  else if (changed) f.api_key.placeholder = '请重新填写密钥';
  else f.api_key.placeholder = p?.has_key ? '留空保留原密钥' : '无需鉴权时可留空';
  hint.classList.toggle('warn', f.clear_key.checked || Boolean(changed && !f.api_key.value.trim()));
  if (f.clear_key.checked) hint.textContent = '保存后会删除密钥，后续请求不带密钥。';
  else if (changed) hint.textContent = '地址已变更。请重新填写密钥，或明确清除原密钥。';
  else if (p?.has_key) hint.textContent = `现有密钥 ••••${p.key_hint || ''}，填写新密钥后将替换。`;
  else hint.textContent = '密钥加密保存，保存后只显示末四位。';
}

$('#provider-example').addEventListener('click', () => {
  const f = providerForm.elements;
  f.base_url.value = providerExamples[f.protocol.value];
  updateProviderForm();
  f.base_url.focus();
});
providerForm.addEventListener('input', updateProviderForm);

function resetProviderEditor() {
  editingProvider = null;
  providerForm.reset();
  for (const id of ['provider-impact', 'provider-references', 'provider-preview', 'provider-key-hint']) {
    $('#' + id).replaceChildren();
  }
  clearError('provider-error');
}

$('#provider-dialog').addEventListener('close', () => {
  if (!$('#provider-dialog').open) resetProviderEditor();
});

providerForm.addEventListener('submit', async (event) => {
  event.preventDefault();
  const f = providerForm.elements;
  const p = editingProvider;
  const { base } = providerAddress(f.base_url.value);
  if (!base) return;
  const key = f.clear_key.checked ? '' : f.api_key.value.trim();
  if (!f.clear_key.checked && ((f.api_key.value && !key) || /[\s\p{Cc}]/u.test(key))) {
    showError('provider-error', '密钥不能全为空白，也不能包含空格、换行或控制字符。', f.api_key);
    return;
  }
  if (p?.has_key && base !== p.base_url && !key && !f.clear_key.checked) {
    showError('provider-error', '地址已变更，请重新填写密钥或清除原密钥。', f.api_key);
    return;
  }
  const body = {
    base_url: base,
    limit_group: f.limit_group.value.trim(),
    max_concurrent: Number(f.max_concurrent.value),
    rpm: Number(f.rpm.value),
    tpm: Number(f.tpm.value),
    protocol: f.protocol.value,
    name: f.name.value.trim(),
    enabled: f.enabled.checked,
    note: f.note.value.trim(),
  };
  if (key) body.api_key = key;
  else if (f.clear_key.checked) body.api_key = '';
  const id = f.id.value.trim();
  const editing = Boolean(p);
  const changes = [];
  if (p && p.base_url !== base) changes.push('更换请求地址');
  if (p?.enabled && !body.enabled) changes.push('停用来源');
  if (f.clear_key.checked) changes.push('清除密钥');
  else if (p?.has_key && key) changes.push('替换密钥');
  if (changes.length) {
    const count = referencedModels(p).length;
    const ok = await askConfirm({
      title: '确认修改来源？',
      message: `${id} 将立即${changes.join('、')}。${count ? '影响 ' + count + ' 个关联模型。' : ''}请核对请求地址 ${base}。`,
      ok: '确认保存',
      danger: true,
    });
    if (!ok || !$('#provider-dialog').open) return;
  }
  await runSave($('#provider-save'), async () => {
    try {
      if (editing) await writeCatalog('PUT', catalogPath('providers', id, p), body, '已保存，路由立即生效');
      else await writeCatalog('POST', '/providers', { ...body, id }, `已新增来源 ${id}`);
    } catch (err) {
      if (err.data?.code === 'conflict') {
        await loadCatalog();
        if (editing) throw new Error('来源已被修改或删除，未覆盖最新配置。你填写的内容仍在这里，请核对后重新打开来源。');
        throw new Error(`编号 ${id} 已经被占用；要修改它请关闭弹窗，在列表里点“编辑”，或换一个编号。`);
      }
      throw err;
    }
    state.upstreamNames.delete(id);
    if (!editing) resetProviderFilters();
    closeProbe();
    $('#provider-dialog').close();
    loadCatalog();
  }, 'provider-error');
});

async function deleteProvider(p, models) {
  if (models.size) {
    const refs = [...document.querySelectorAll('#providers details')].find((item) => item.dataset.provider === p.id);
    if (refs) refs.open = true;
    toast(`请先移除 ${models.size} 个模型对该来源的路由引用。`, { error: true });
    return;
  }
  const ok = await askConfirm({
    title: '删除这个来源？',
    message: `删除 ${p.id} 之后无法恢复。还有模型路由指向它时，服务端会拒绝删除并列出相关模型。`,
    ok: '删除',
    danger: true,
  });
  if (!ok) return;
  try {
    await writeCatalog('DELETE', catalogPath('providers', p.id, p), null, '已删除来源 ' + p.id);
    state.upstreamNames.delete(p.id);
    loadCatalog();
  } catch (err) {
    if (!state.token || err.name === 'AbortError') return;
    toast(err.message, { error: true });
    if (err.status === 409) loadCatalog();
  }
}

function resetProviders() {
  resetProviderEditor();
  resetProviderFilters();
  $('#providers').replaceChildren();
  $('#provider-kpis').replaceChildren();
  $('#provider-count').textContent = '';
}

export { providerAddress, resetProviderFilters, renderProviders, resetProviders };
