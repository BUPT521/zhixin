import {
  $, state, api, el, svgIcon, toast, openTab, copyChip, kindName, moment, clock, routeShare,
  formatMicroYuanPerMillion, kpiCard, emptyCard, syncSegmented, markClean, askConfirm, showError, clearError, runSave,
  setBanner, clearBanner, syncSearchField,
} from './shared.js';

function sameProviderConfig(before, after) {
  return before && after && before.updated_at === after.updated_at &&
    before.base_url === after.base_url && before.protocol === after.protocol;
}

// 模型会整体替换路由，保存和删除都应使用打开编辑器时的版本。
function catalogPath(collection, id, entry) {
  if (!entry.updated_at) throw new Error('未读到配置版本，请刷新目录后重试。');
  return '/' + collection + '/' + encodeURIComponent(id) + '?' + new URLSearchParams({ expected_at: entry.updated_at });
}

let catalogRequest;

function applyCatalog({ providers, models }) {
  if (!Array.isArray(providers) || !Array.isArray(models)) {
    throw new Error('未收到完整的模型与来源清单。');
  }
  for (const id of state.upstreamNames.keys()) {
    const before = state.providers.find((item) => item.id === id);
    const after = providers.find((item) => item.id === id);
    if (!sameProviderConfig(before, after)) state.upstreamNames.delete(id);
  }
  state.providers = providers;
  state.models = models;
  renderProviders();
  renderModels();
  if ($('#model-dialog').open) renderRoutePreview();
  state.catalogAt = new Date();
  state.catalogError = '';
}

function syncCatalogStatus() {
  state.catalogBusy = Boolean(catalogRequest);
  for (const tab of ['models', 'providers']) {
    const status = tab + '-status';
    const panel = $('#tab-' + tab);
    const loading = Boolean(catalogRequest);
    const ready = Boolean(state.catalogAt);
    $('#refresh-' + tab).disabled = loading;
    $('#' + (tab === 'models' ? 'add-model' : 'add-provider')).disabled = loading || !ready || Boolean(state.catalogError);
    for (const part of panel.querySelectorAll('.kpi-grid, .toolbar, .model-cards')) {
      part.hidden = !ready;
      part.inert = loading || Boolean(state.catalogError);
    }
    if (loading) setBanner(status, '正在读取模型和来源…');
    else if (state.catalogError) {
      const previous = ready ? '上次读取于 ' + clock(state.catalogAt) + '，刷新成功后可继续操作。' : '';
      setBanner(status, [state.catalogError, previous].filter(Boolean).join(' '), { tone: 'error' });
    } else clearBanner(status);
  }
  document.dispatchEvent(new CustomEvent('admin:catalog-updated'));
}

async function refresh() {
  catalogRequest?.abort();
  const request = catalogRequest = new AbortController();
  syncCatalogStatus();
  try {
    const catalog = await api('GET', '/catalog', null, request.signal);
    if (!request.signal.aborted) applyCatalog(catalog);
  } catch (err) {
    if (!request.signal.aborted) state.catalogError = '模型目录读取失败。' + err.message;
  } finally {
    if (catalogRequest === request) {
      catalogRequest = null;
      syncCatalogStatus();
    }
  }
}

function resetCatalog() {
  catalogRequest?.abort();
  catalogRequest = null;
  state.catalogAt = null;
  state.catalogError = '';
  state.models = [];
  state.providers = [];
  state.upstreamNames.clear();
  editingModel = editingProvider = null;
  $('#provider-form').reset();
  $('#model-form').reset();
  $('#route-rows').replaceChildren();
  modelFilter.query = '';
  modelFilter.kind = $('#model-kind').value = 'all';
  modelFilter.attention = $('#model-attention').checked = false;
  $('#model-search').value = '';
  syncSearchField($('#model-search'));
  syncSegmented($('#model-kind'));
  resetProviderFilters();
  $('#models-list').replaceChildren();
  syncCatalogStatus();
}

// ---- 来源 ----
const routeState = {
  ready: '可用',
  cooling: '冷却中',
  probe_ready: '待试探',
  probing: '试探中',
  disabled: '路由停用',
  provider_disabled: '来源停用',
  key_error: '密钥异常',
  provider_missing: '来源缺失',
};
const routeBadge = {
  ready: 'ok',
  cooling: 'cooling',
  probe_ready: 'cooling',
  probing: 'cooling',
  disabled: 'off',
  provider_disabled: 'off',
  key_error: 'key_error',
  provider_missing: 'key_error',
};

function providerLabel(id) {
  const provider = state.providers.find((item) => item.id === id);
  return provider && provider.name && provider.name !== provider.id ? provider.name : id;
}

function providerOption(provider) {
  const name = provider.name && provider.name !== provider.id ? `${provider.name}（${provider.id}）` : provider.id;
  return name + (provider.protocol === 'dashscope' ? '（百炼原生，仅嵌入）' : '') + (provider.enabled ? '' : '（已停用）');
}

function providerNeedsAttention(p) {
  return Boolean(p.enabled && p.health?.state && p.health.state !== 'ok');
}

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
$('#refresh-providers').addEventListener('click', refresh);

let editingProvider = null;
const providerForm = $('#provider-form');
const providerExamples = {
  openai: 'https://api.openai.com/v1',
  dashscope: 'https://dashscope.aliyuncs.com/api/v1',
};
const dashEmbeddingPath = '/services/embeddings/text-embedding/text-embedding';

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
    const base = url.href.replace(/\/+$/, '');
    const path = decodeURIComponent(url.pathname).replace(/\/+$/, '');
    if (/\/v1\/(models|chat\/completions|responses|embeddings)$/.test(path) || path.endsWith(dashEmbeddingPath)) {
      return { error: '请去掉具体接口路径，服务端会自动添加。' };
    }
    if (base.length > 512) return { error: '地址编码后不能超过 512 个字符。' };
    return { base };
  } catch {
    return { error: '请填写完整的 HTTP 或 HTTPS 地址，检查端口并去掉账号、空格、查询参数和片段。' };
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
  preview.classList.toggle('warn', Boolean(error || base?.startsWith('http:')));
  if (!base) {
    preview.textContent = error || (dash ? '填写百炼原生地址，通常以 /api/v1 结尾。' : '一般以 /v1 结尾。聊天需要支持 Responses 接口。');
  } else {
    const paths = dash ? [dashEmbeddingPath] : ['/models', '/responses', '/embeddings'];
    preview.replaceChildren(
      el('strong', {}, '请求地址预览'),
      ...paths.map((path) => el('span', { class: 'mono' }, base + path)),
    );
    if (base.startsWith('http:')) preview.append(el('span', {}, 'HTTP 明文传输，生产环境请使用 HTTPS。'));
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
$('#provider-dialog').addEventListener('close', () => {
  providerForm.elements.api_key.value = '';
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
      if (editing) await api('PUT', catalogPath('providers', id, p), body);
      else await api('POST', '/providers', { ...body, id });
    } catch (err) {
      if (err.data?.code === 'conflict') {
        await refresh();
        if (editing) throw new Error('来源已被修改或删除，未覆盖最新配置。你填写的内容仍在这里，请核对后重新打开来源。');
        throw new Error(`编号 ${id} 已经被占用；要修改它请关闭弹窗，在列表里点“编辑”，或换一个编号。`);
      }
      throw err;
    }
    state.upstreamNames.delete(id);
    if (!editing) resetProviderFilters();
    closeProbe();
    $('#provider-dialog').close();
    toast(editing ? '已保存，路由立即生效' : `已新增来源 ${id}`);
    refresh();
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
    await api('DELETE', catalogPath('providers', p.id, p));
    state.upstreamNames.delete(p.id);
    toast('已删除来源 ' + p.id);
    refresh();
  } catch (err) {
    if (!state.token || err.name === 'AbortError') return;
    toast(err.message, { error: true });
    if (err.status === 409) refresh();
  }
}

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
  if (native) {
    const route = state.models.find(m => m.kind === 'embedding' && m.routes.some(r => r.provider_id === p.id));
    if (!route) {
      showProbe('尚未配置嵌入路由',
        el('p', { class: 'hint' }, '百炼原生来源需要通过嵌入模型测试连接。尚未发送请求。'),
        el('button', { type: 'button', class: 'ghost', onclick: () => editModel(null, { source: p }) }, '新增嵌入模型'));
      return;
    }
    if (!await askConfirm({
      title: '向百炼发送嵌入请求？',
      message: p.id + ' 将使用已配置的路由发送一段测试文字。上游可能计费，不扣用户积分。',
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
    const r = await api('POST', '/providers/' + encodeURIComponent(p.id) + '/test', null, signal);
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
    if (!signal.aborted) showProbe(title, target, el('div', { class: 'probe-summary' },
      el('p', { class: 'form-error' }, err.status ? err.message : '测试请求未完成，请检查后台连接后重试。'), retry));
  } finally {
    if (pendingProviderProbe?.signal === signal) pendingProviderProbe = null;
  }
}

// ---- 模型 ----
const MAX_ROUTES = 16;
const MAX_ROUTE_PRIORITY = 100;
const modelFilter = { query: '', kind: 'all', attention: false };
const quickBusy = new Set();

function focusModel(name = '', attention = false) {
  modelFilter.query = name.toLowerCase();
  $('#model-search').value = name;
  syncSearchField($('#model-search'));
  modelFilter.kind = $('#model-kind').value = 'all';
  syncSegmented($('#model-kind'));
  modelFilter.attention = $('#model-attention').checked = attention;
  renderModels();
}

function focusAttentionModels() {
  focusModel('', true);
}

$('#model-search').addEventListener('input', (event) => {
  modelFilter.query = event.target.value.trim().toLowerCase();
  renderModels();
});
$('#model-kind').addEventListener('change', (event) => {
  modelFilter.kind = event.target.value;
  renderModels();
});
$('#model-attention').addEventListener('change', (event) => {
  modelFilter.attention = event.target.checked;
  renderModels();
});

function providerHealth(id) {
  return state.providers.find((p) => p.id === id)?.health || {};
}

function routeHealthText(route) {
  if (['disabled', 'provider_disabled', 'provider_missing', 'key_error'].includes(route.state)) return [];
  return [['来源', providerHealth(route.provider_id)], ['路由', route.health]].flatMap(([label, health]) => {
    if (!health?.consecutive_failures) return [];
    const until = health.cooling_until ? `，冷却到 ${clock(health.cooling_until)}` : '';
    const err = health.last_error ? `（${health.last_error}）` : '';
    return [el('div', { class: 'route-item-health', title: health.last_error || '' },
      `${label}连续失败 ${health.consecutive_failures} 次${until}${err}`)];
  });
}

function modelNeedsAttention(m) {
  return m.enabled && (!m.available || m.routes.some(r => r.enabled && r.state !== 'ready'));
}

function matchesModel(m) {
  if (modelFilter.kind !== 'all' && m.kind !== modelFilter.kind) return false;
  if (modelFilter.attention && !modelNeedsAttention(m)) return false;
  if (!modelFilter.query) return true;
  const text = [m.name, m.note, kindName[m.kind],
    ...m.routes.flatMap((r) => [r.provider_id, providerLabel(r.provider_id), r.upstream_model])].join(' ').toLowerCase();
  return text.includes(modelFilter.query);
}

function renderModels() {
  const routes = state.models.flatMap((m) => m.routes);
  const available = state.models.filter((m) => m.available).length;
  const cooling = routes.filter((r) => ['cooling', 'probe_ready', 'probing'].includes(r.state)).length;
  const readyRoutes = routes.filter((r) => r.state === 'ready').length;
  const attention = state.models.filter(modelNeedsAttention).length;

  $('#model-kpis').replaceChildren(
    kpiCard({ label: '对外模型', value: String(state.models.length), subs: [`${available} 个可调用`, `${state.models.filter((m) => !m.enabled).length} 个已停用`] }),
    kpiCard({ label: '就绪路由', value: `${readyRoutes} / ${routes.length}`, tone: readyRoutes && readyRoutes === routes.length ? 'ok' : '', subs: [cooling ? `${cooling} 条冷却或试探中` : '无冷却路由'] }),
    kpiCard({
      label: '需关注模型',
      value: String(attention),
      tone: attention > 0 ? 'warn' : available ? 'ok' : '',
      subs: [attention > 0 ? (modelFilter.attention ? '显示全部模型' : '筛选需关注模型')
        : available ? '启用中的模型暂无异常' : '没有启用的模型'],
      onClick: attention > 0 ? () => {
        modelFilter.attention = !modelFilter.attention;
        $('#model-attention').checked = modelFilter.attention;
        renderModels();
        $('#model-kpis .kpi-trigger')?.focus({ preventScroll: true });
      } : null,
    }),
  );

  const shown = state.models.filter(matchesModel);
  const exact = shown.findIndex(m => m.name.toLowerCase() === modelFilter.query);
  if (exact > 0) shown.unshift(...shown.splice(exact, 1));
  $('#model-filter-count').textContent = state.models.length && shown.length !== state.models.length
    ? `显示 ${shown.length} / ${state.models.length} 个模型`
    : '';

  const list = $('#models-list');
  const expanded = new Map([...list.querySelectorAll('details[data-model]')].map(d => [d.dataset.model, d.open]));
  list.replaceChildren();
  if (!state.models.length) {
    list.append(emptyCard({
      icon: 'routes',
      title: '还没有对外模型',
      desc: state.providers.length ? '已有来源，可以配置模型和路由。' : '先配置上游来源，再为模型选择路由。',
      action: state.providers.length ? null : el('button', {
        class: 'ghost', type: 'button', onclick: () => openTab('providers'),
      }, '前往上游来源'),
    }));
    return;
  }
  if (!shown.length) {
    list.append(emptyCard({
      icon: 'search',
      title: '没有符合当前筛选条件的模型',
      action: el('button', { class: 'ghost', type: 'button', onclick: () => focusModel() }, '清空筛选'),
    }));
    return;
  }

  for (const m of shown) {
    const usable = m.routes.filter(routeEligible).length;
    const { label, tone } = modelStatus(m);
    const updated = moment(m.updated_at);
    const attentionFlag = modelNeedsAttention(m);

    list.append(el('article', { class: 'model-card' + (attentionFlag ? ' is-attention' : '') },
      el('header', { class: 'model-card-head' },
        el('div', { class: 'model-card-id' },
          el('div', { class: 'model-title-row' },
            el('span', { class: 'leading-icon' + (attentionFlag ? ' warn' : ''), 'aria-hidden': 'true' }, svgIcon(m.kind === 'embedding' ? 'sparkles' : 'routes', 16)),
            copyChip(m.name),
            el('span', { class: 'tag' }, kindName[m.kind]),
            m.dimensions ? el('span', { class: 'tag outline' }, m.dimensions + ' 维') : null,
            el('span', { class: 'badge ' + tone }, label),
          ),
          el('div', { class: 'model-meta-line' },
            m.model_version ? el('span', {}, '版本 ' + m.model_version) : null,
            el('span', {}, m.enabled ? `${usable} / ${m.routes.length} 条路由可用` : `${m.routes.length} 条路由`),
            updated ? el('span', {}, '更新于 ' + updated) : null,
            m.note ? el('span', {}, m.note) : null,
          ),
        ),
        el('div', { class: 'model-card-actions' },
          el('button', { type: 'button', class: 'ghost sm', 'aria-label': '调度预览 ' + m.name, onclick: () => previewModel(m) }, '调度预览'),
          el('button', { type: 'button', class: 'ghost sm', 'aria-label': `编辑模型 ${m.name}`, onclick: () => editModel(m) }, '编辑'),
          modelActions(m),
        ),
      ),
      el('details', {
        class: 'model-routes', 'data-model': m.name,
        open: m.name.toLowerCase() === modelFilter.query || (expanded.get(m.name) ?? attentionFlag),
      }, el('summary', {}, '路由与采购价', attentionFlag && el('span', { class: 'sub' },
        [...new Set(m.routes.filter(r => r.enabled && r.state !== 'ready').map(r => routeState[r.state] || r.state))].join('、'))),
      el('div', { class: 'model-card-body' }, renderRouteList(m))),
    ));
  }
}

function modelStatus(m) {
  if (!m.enabled) return { label: '已停用', tone: 'off' };
  if (!m.available) return { label: '不可调用', tone: 'bad' };
  if (modelNeedsAttention(m)) return { label: '部分可用', tone: 'warn' };
  return { label: '可调用', tone: 'ok' };
}

function modelActions(m) {
  const action = (label, run, attrs = {}) => el('button', {
    type: 'button', class: 'link', 'aria-label': label + ' ' + m.name,
    onclick: () => { menu.open = false; trigger.focus(); run(); }, ...attrs,
  }, label);
  const trigger = el('summary', { 'aria-label': m.name + ' 的更多操作' }, '更多');
  const menu = el('details', { class: 'model-options', name: 'model-options' }, trigger,
    el('div', {},
      action('测试模型', () => testModel(m), { disabled: !m.available }),
      action('复制配置', () => editModel(m, { copy: true })),
      action(m.enabled ? '停用模型' : '启用模型', () => toggleModel(m)),
      action('删除模型', () => deleteModel(m), { class: 'danger' })));
  menu.addEventListener('toggle', () => {
    if (menu.open) menu.querySelector('div').scrollIntoView({ block: 'nearest' });
  });
  menu.addEventListener('keydown', event => {
    if (event.key === 'Escape') { menu.open = false; trigger.focus(); }
  });
  menu.addEventListener('focusout', event => {
    if (event.relatedTarget && !menu.contains(event.relatedTarget)) menu.open = false;
  });
  return menu;
}

document.addEventListener('click', event => {
  const menu = $('.model-options[open]');
  if (menu && !menu.contains(event.target)) menu.open = false;
});

function routeGroupName(index) {
  return index === 0 ? '主用组' : `备用组 ${index}`;
}

function routeGroups(routes) {
  const groups = new Map();
  for (const route of routes) {
    if (!groups.has(route.priority)) groups.set(route.priority, []);
    groups.get(route.priority).push(route);
  }
  return [...groups].sort(([a], [b]) => a - b);
}

function routeEligible(route) {
  return route.state === 'ready' || route.state === 'probe_ready';
}

function candidateGroups(groups) {
  return groups.map(({ name, routes }) => ({ name, routes: routes.filter(routeEligible) }))
    .filter((group) => group.routes.length);
}

function routeWeight(routes) {
  return routes.reduce((total, route) => total + route.weight, 0);
}

function renderRouteList(m) {
  if (!m.routes.length) return el('span', { class: 'sub' }, '没有配置路由');
  const groups = routeGroups(m.routes).map(([, routes], index) => ({
    name: routeGroupName(index),
    routes,
  }));
  const first = candidateGroups(groups)[0]?.routes || [];
  const total = routeWeight(first);
  const out = [];
  for (const { name, routes } of groups) {
    const groupTotal = routeWeight(routes.filter((route) => route.enabled));
    const ordered = [...routes].sort((a, b) =>
      a.provider_id.localeCompare(b.provider_id) || a.upstream_model.localeCompare(b.upstream_model));
    const laneItems = ordered.map((route) => {
      const share = first.includes(route) ? route.weight / total : null;
      const configuredShare = route.enabled ? route.weight / groupTotal : null;
      return routeRow(m, route, share, configuredShare);
    });
    out.push(el('div', { class: 'route-lane' },
      el('div', { class: 'route-lane-label' }, name),
      el('div', { class: 'route-lane-list' },
        el('div', { class: 'route-item-meta' }, routePriceBadge(m, routes[0])),
        laneItems,
      ),
    ));
  }
  return out;
}

function routePriceBadge(m, r) {
  if (m.kind === 'embedding') {
    if (r.input_price == null) return el('span', { class: 'tag warn' }, '未设单价');
    return el('span', { class: 'tag outline', title: `${r.input_price} 微元/百万 token` },
      `单价 ¥${formatMicroYuanPerMillion(r.input_price)} / 百万`);
  }
  const priced = r.input_price != null && r.cached_input_price != null && r.output_price != null;
  if (!priced) return el('span', { class: 'tag warn' }, '未设单价');
  return el('span', {
    class: 'tag outline',
    title: `输入 ${r.input_price} · 命中 ${r.cached_input_price} · 输出 ${r.output_price} 微元/百万`,
  }, `输入 ¥${formatMicroYuanPerMillion(r.input_price)} · 命中 ¥${formatMicroYuanPerMillion(r.cached_input_price)} · 输出 ¥${formatMicroYuanPerMillion(r.output_price)} / 百万 Token`);
}

function routeRow(m, r, firstShare, configuredShare) {
  const meta = [];
  if (configuredShare !== null) meta.push(`组内权重 ${r.weight}（${routeShare(configuredShare)}）`);
  if (firstShare !== null && firstShare !== configuredShare) meta.push(`健康权重占比 ${routeShare(firstShare)}`);
  if (firstShare === null && routeEligible(r)) meta.push('前组不可用、拥堵或超时后接替');
  if (r.limit_group) meta.push('限额组 ' + r.limit_group);
  if (r.max_concurrent) meta.push('并发 ' + r.max_concurrent);
  if (r.rpm) meta.push('RPM ' + r.rpm);
  if (r.tpm) meta.push('TPM ' + r.tpm);
  if (r.context_window) meta.push('上下文 ' + r.context_window);
  if (m.kind === 'embedding' && r.max_batch) meta.push(`每批上限 ${r.max_batch} 条`);

  return el('div', { class: 'route-item' + (routeEligible(r) ? '' : ' is-off') },
    el('div', { class: 'route-item-main' },
      el('div', { class: 'route-item-top' },
        el('span', { class: 'mono route-target', title: r.provider_id }, `${providerLabel(r.provider_id)} → ${r.upstream_model}`),
        el('span', { class: 'badge ' + (routeBadge[r.state] || 'off') }, routeState[r.state] || r.state),
        r.supports_tools === false ? el('span', { class: 'tag outline' }, '不接工具') : null,
        r.supports_images === false ? el('span', { class: 'tag outline' }, '不带图片') : null,
      ),
      meta.length ? el('div', { class: 'route-item-meta' }, meta.join(' · ')) : null,
      routeHealthText(r),
    ),
    el('div', { class: 'route-item-ops' },
      el('button', {
        type: 'button', class: 'link',
        disabled: !(routeEligible(r) || r.state === 'cooling'),
        'aria-label': `探测 ${m.name} 的 ${r.provider_id} / ${r.upstream_model} 路由`,
        onclick: () => testModel(m, r),
      }, '探测'),
      el('button', {
        type: 'button', class: 'link',
        'aria-label': `${r.enabled ? '停用' : '启用'} ${m.name} 的 ${r.provider_id} / ${r.upstream_model} 路由`,
        onclick: () => toggleRoute(m, r),
      }, r.enabled ? '停用' : '启用'),
    ),
  );
}

function routeInput(m, r) {
  const out = {
    provider_id: r.provider_id,
    upstream_model: r.upstream_model,
    verified_version: m.model_version || r.upstream_model,
    limit_group: r.limit_group,
    max_concurrent: r.max_concurrent,
    rpm: r.rpm, tpm: r.tpm,
    context_window: r.context_window,
    priority: r.priority,
    weight: r.weight,
    enabled: r.enabled,
    supports_tools: r.supports_tools,
    supports_images: r.supports_images,
  };
  if (r.input_price != null) out.input_price = r.input_price;
  if (m.kind === 'chat') {
    if (r.cached_input_price != null) out.cached_input_price = r.cached_input_price;
    if (r.output_price != null) out.output_price = r.output_price;
  }
  if (m.kind === 'embedding') out.max_batch = r.max_batch;
  return out;
}

function modelInput(m, changes = {}) {
  const body = {
    kind: m.kind,
    model_version: m.model_version,
    enabled: m.enabled,
    note: m.note || '',
    routes: m.routes.map((r) => routeInput(m, r)),
  };
  if (m.kind === 'embedding' && m.dimensions) body.dimensions = m.dimensions;
  return Object.assign(body, changes);
}

async function quickUpdate(m, body, message) {
  if (quickBusy.has(m.name)) return;
  quickBusy.add(m.name);
  try {
    await api('PUT', catalogPath('models', m.name, m), body);
    toast(message);
    await refresh();
  } catch (err) {
    if (!state.token || err.name === 'AbortError') return;
    toast(err.message, { error: true });
    await refresh();
  } finally {
    quickBusy.delete(m.name);
  }
}

async function allowDisable(m) {
  return askConfirm({
    title: '停用模型 ' + m.name + '？',
    message: '新请求将无法使用这个模型。已保存的路由会保留，之后可以重新启用。',
    ok: '停用模型', danger: true,
  });
}

async function toggleModel(m) {
  if (m.enabled && !await allowDisable(m)) return;
  const enabled = !m.enabled;
  quickUpdate(m, modelInput(m, { enabled }), enabled ? `已启用模型 ${m.name}` : `已停用模型 ${m.name}`);
}

async function toggleRoute(m, r) {
  if (r.enabled && routeEligible(r) && !m.routes.some(other => other !== r && routeEligible(other))) {
    if (!await askConfirm({
      title: '停用最后一条可用路由？',
      message: '停用 ' + r.provider_id + ' / ' + r.upstream_model + ' 后，' + m.name + ' 暂时无法接收新请求。',
      ok: '停用路由', danger: true,
    })) return;
  }
  const routes = m.routes.map((route) => routeInput(m, route));
  const target = routes.find((route) => route.provider_id === r.provider_id && route.upstream_model === r.upstream_model);
  if (!target) return;
  target.enabled = !r.enabled;
  quickUpdate(m, modelInput(m, { routes }),
    target.enabled ? `已启用 ${m.name} 的这条路由` : `已停用 ${m.name} 的这条路由`);
}

// ---- 模型编辑抽屉 ----
$('#add-model').addEventListener('click', () => editModel(null));
$('#refresh-models').addEventListener('click', refresh);
$('#add-route').addEventListener('click', () => {
  const row = addRouteRow({}, $('#route-rows').firstElementChild);
  updateRouteControls();
  row.querySelector('[name="provider_id"]').focus();
});
$('#model-form').elements.kind.addEventListener('change', () => {
  syncKind();
  renderRoutePreview();
});
$('#model-form').addEventListener('input', (event) => {
  clearError('model-error');
  if (event.target.name === 'model_version') renderRoutePreview();
  if (event.target.closest('#route-rows') || event.target.name === 'enabled') renderRoutePreview();
});
$('#route-scenario').addEventListener('change', renderRoutePreview);

function syncKind() {
  const form = $('#model-form');
  const emb = form.elements.kind.value === 'embedding';
  form.classList.toggle('is-embedding', emb);
  document.querySelectorAll('#model-dialog .emb-only').forEach((node) => { node.hidden = !emb; });
  document.querySelectorAll('#model-dialog .chat-only').forEach((node) => { node.hidden = emb; });
}

let routeRowID = 0;

function addRouteGroup(priority, price = {}) {
  const cached = priceFieldWithHint('cached_input_price', '缓存命中采购价', price.cached_input_price, '例如 4000');
  const output = priceFieldWithHint('output_price', '输出采购价', price.output_price, '例如 800000');
  cached.classList.add('chat-only');
  output.classList.add('chat-only');
  const group = el('section', { class: 'route-edit-group', 'data-priority': priority },
    el('h4', { class: 'route-edit-title' }),
    el('div', { class: 'route-grid-bottom' },
      priceFieldWithHint('input_price', '输入采购价', price.input_price, '例如 200000'), cached, output),
    el('div', { class: 'route-edit-members' }),
    el('p', { class: 'field-hint route-edit-empty', hidden: true }, '主用组为空，保存后会从首个备用组开始尝试。'),
  );
  $('#route-rows').append(group);
  return group;
}

function moveRoute(row, priority) {
  const groups = [...$('#route-rows').children];
  let group = groups.find((item) => item.dataset.priority === priority);
  if (priority === 'new') {
    let next = Number(groups.at(-1).dataset.priority) + 1;
    if (next > MAX_ROUTE_PRIORITY) {
      groups.forEach((item, index) => { item.dataset.priority = index; });
      next = groups.length;
    }
    group = addRouteGroup(next, readRouteRow(row));
  }
  const members = group.querySelector('.route-edit-members');
  const next = [...members.children].find((member) => Number(member.dataset.position) > Number(row.dataset.position));
  members.insertBefore(row, next || null);
  updateRouteControls();
  row.querySelector('[name="priority"]').focus();
}

function priceFieldWithHint(name, label, value, placeholder) {
  const preview = el('span', { class: 'price-preview' });
  const input = el('input', {
    name,
    type: 'number',
    min: 0,
    max: 1000000000,
    step: 1,
    inputmode: 'numeric',
    value: value ?? '',
    placeholder,
    title: '单位：微元每百万 token（1 元 = 1,000,000 微元），留空表示暂未设置',
  });
  const updatePreview = () => {
    const raw = input.value.trim();
    if (!raw) { preview.textContent = '未设置'; return; }
    const n = Number(raw);
    if (!Number.isInteger(n) || n < 0 || n > 1000000000) { preview.textContent = '需 0–10⁹ 整数'; return; }
    preview.textContent = `= ¥${formatMicroYuanPerMillion(n)} / 百万 token`;
  };
  input.addEventListener('input', updatePreview);
  updatePreview();
  return el('label', { class: 'route-field' }, label, input, preview);
}

function addRouteRow(route, group) {
  const suffix = ++routeRowID;
  const datalist = el('datalist', { id: 'upstream-names-' + suffix });
  const select = el('select', { name: 'provider_id', required: true },
    state.providers.map((p) => el('option', { value: p.id, selected: p.id === route.provider_id }, providerOption(p))));
  if (route.provider_id && !state.providers.some((p) => p.id === route.provider_id)) {
    select.append(el('option', { value: route.provider_id, selected: true }, `${route.provider_id}（来源缺失）`));
  }
  const input = el('input', {
    name: 'upstream_model',
    required: true,
    maxlength: 128,
    list: datalist.id,
    value: route.upstream_model || '',
    placeholder: '例如 deepseek-chat、qwen3.7-text-embedding-flash',
    autocomplete: 'off',
    spellcheck: 'false',
    'aria-label': '来源侧模型名',
  });
  const discover = el('button', { type: 'button', class: 'ghost sm', title: '从当前来源读取模型列表' }, '读取列表');
  const refreshSuggestions = () => {
    discover.hidden = state.providers.find((p) => p.id === select.value)?.protocol === 'dashscope';
    datalist.replaceChildren(...(state.upstreamNames.get(select.value) || []).map((name) => el('option', { value: name })));
  };
  select.addEventListener('change', refreshSuggestions);
  refreshSuggestions();

  discover.addEventListener('click', async () => {
    const provider = select.value;
    if (!provider) return;
    const label = discover.textContent;
    discover.disabled = true;
    discover.textContent = '读取中…';
    try {
      const result = await api('POST', '/providers/' + encodeURIComponent(provider) + '/test');
      if (!result.ok) throw new Error(result.error || '无法获取模型列表');
      const names = result.models || [];
      state.upstreamNames.set(provider, names);
      refreshSuggestions();
      toast(names.length ? `已读取 ${names.length} 个模型，可在输入框中选择` : '来源没有列出模型，可以手工填写');
    } catch (err) {
      toast(err.message, { error: true });
    } finally {
      discover.disabled = false;
      discover.textContent = label;
    }
  });

  const priority = el('select', { name: 'priority', onchange: () => moveRoute(row, priority.value) });
  const weight = el('input', {
    name: 'weight',
    type: 'number',
    min: 1,
    max: 1000,
    step: 1,
    inputmode: 'numeric',
    value: route.weight ?? 1,
    title: '同一讨论固定从同一条路由开始，权重决定会话落到各条路由的比例',
  });
  const batch = el('input', {
    name: 'max_batch',
    type: 'number',
    min: 0,
    max: 2048,
    step: 1,
    inputmode: 'numeric',
    value: route.max_batch ?? 0,
    title: '0 表示不拆分',
  });

  const numberField = (name, label, max) => el('label', { class: 'route-field' }, label,
    el('input', { name, type: 'number', min: 0, max, step: 1, value: route[name] || 0 }));
  const verified = el('input', { name: 'alias_verified', type: 'checkbox', checked: Boolean(route.state) });
  input.addEventListener('input', () => { verified.checked = false; });
  select.addEventListener('change', () => { verified.checked = false; });
  const batchField = el('label', { class: 'route-field emb-only' }, '每批条数（0 不拆）', batch);

  const enabled = el('input', { name: 'route_enabled', type: 'checkbox', checked: route.enabled ?? true });
  const tools = el('input', { name: 'supports_tools', type: 'checkbox', checked: route.supports_tools ?? false });
  const images = el('input', { name: 'supports_images', type: 'checkbox', checked: route.supports_images ?? false });

  const row = el('div', { class: 'route-edit', 'data-position': suffix },
    el('div', { class: 'route-grid-top' },
      el('label', { class: 'route-field' }, '来源', select),
      el('div', { class: 'route-field' },
        el('span', {}, '来源侧模型名'),
        el('div', { class: 'input-with-action' }, input, discover),
        datalist,
      ),
      el('label', { class: 'route-field' }, '路由组', priority),
      el('label', { class: 'route-field field-weight' },
        '会话权重',
        el('span', { class: 'weight-input' }, weight, el('span', { class: 'field-hint route-config-share', 'aria-hidden': 'true' })),
      ),
    ),
    el('details', { class: 'route-limits' },
      el('summary', {}, '限额与上下文', el('span', { class: 'hint' })),
      el('div', { class: 'route-grid-bottom' },
        el('label', { class: 'route-field' }, '路由限额组', el('input', {
          name: 'limit_group', maxlength: 32, pattern: '[a-z0-9][a-z0-9_\\-]{0,31}', value: route.limit_group || '', placeholder: '单独计量',
        })),
        numberField('max_concurrent', '最大并发', 10000),
        numberField('rpm', '每分钟请求数', 10000000),
        numberField('tpm', '每分钟 Token 数', 1000000000000),
        numberField('context_window', '上下文上限', 100000000),
        batchField,
      ),
    ),
    el('label', { class: 'check route-alias', hidden: true }, verified, '已核对该别名对应统一模型版本'),
    el('div', { class: 'route-footer-row' },
      el('label', { class: 'switch route-enabled' },
        enabled,
        el('span', { class: 'switch-track', 'aria-hidden': 'true' }, el('span', { class: 'switch-thumb' })),
        el('span', { class: 'switch-text' }, '启用路由'),
      ),
      el('label', { class: 'check route-tools', title: '按实际调用核对过函数调用；关掉之后带 tools 的请求不会走这条路由' }, tools, '支持工具调用'),
      el('label', { class: 'check route-images', title: '按实际调用核对过图片输入；关掉之后带图片的请求不会走这条路由' }, images, '支持图片输入'),
      el('button', {
        type: 'button',
        class: 'danger route-remove',
        onclick: () => { row.remove(); updateRouteControls(); },
      }, '移除'),
    ),
  );
  const limits = row.querySelector('.route-limits');
  limits.addEventListener('invalid', () => { limits.open = true; }, true);
  group.querySelector('.route-edit-members').append(row);
  return row;
}

function updateRouteControls() {
  const groups = [...$('#route-rows').children].filter((group, index) => {
    if (index === 0 || group.querySelector('.route-edit')) return true;
    group.remove();
    return false;
  });
  const rows = [...$('#route-rows').querySelectorAll('.route-edit')];
  const add = $('#add-route');
  add.disabled = rows.length >= MAX_ROUTES;
  add.textContent = rows.length >= MAX_ROUTES ? `已达 ${MAX_ROUTES} 条上限` : '添加路由';
  for (const [index, group] of groups.entries()) {
    const members = group.querySelectorAll('.route-edit');
    group.querySelector('.route-edit-title').textContent = routeGroupName(index);
    group.querySelector('.route-edit-empty').hidden = members.length > 0;
    for (const row of members) {
      const select = row.querySelector('[name="priority"]');
      select.replaceChildren(
        ...groups.map((item, i) => el('option', { value: item.dataset.priority }, routeGroupName(i))),
        el('option', { value: 'new' }, '新建备用组'),
      );
      select.value = group.dataset.priority;
      const single = members.length < 2;
      const weight = row.querySelector('[name="weight"]');
      if (single && !weight.validity.valid) weight.value = weight.defaultValue;
      row.querySelector('.field-weight').hidden = single;
      const remove = row.querySelector('.route-remove');
      remove.disabled = rows.length <= 1;
      remove.title = rows.length <= 1 ? '至少保留一条路由' : '移除这条路由';
    }
  }
  $('#model-route-count').textContent = rows.length ? `共 ${rows.length} 条路由` : '';
  syncKind();
  renderRoutePreview();
}

function readOptionalPrice(input) {
  const raw = input.value.trim();
  if (!raw) return undefined;
  const n = Number(raw);
  if (!Number.isInteger(n) || n < 0 || n > 1000000000) return NaN;
  return n;
}

function readRouteRow(row) {
  const weight = row.querySelector('[name="weight"]');
  const group = row.closest('.route-edit-group');
  const route = {
    limit_group: row.querySelector('[name="limit_group"]').value.trim(),
    max_concurrent: Number(row.querySelector('[name="max_concurrent"]').value),
    rpm: Number(row.querySelector('[name="rpm"]').value),
    tpm: Number(row.querySelector('[name="tpm"]').value),
    context_window: Number(row.querySelector('[name="context_window"]').value),
    provider_id: row.querySelector('[name="provider_id"]').value,
    upstream_model: row.querySelector('[name="upstream_model"]').value.trim(),
    priority: Number(row.querySelector('[name="priority"]').value),
    weight: weight.validity.valid ? Number(weight.value || 1) : NaN,
    enabled: row.querySelector('[name="route_enabled"]').checked,
    supports_tools: row.querySelector('[name="supports_tools"]').checked,
    supports_images: row.querySelector('[name="supports_images"]').checked,
  };
  const inputPrice = readOptionalPrice(group.querySelector('[name="input_price"]'));
  if (inputPrice !== undefined) route.input_price = inputPrice;
  const kind = $('#model-form').elements.kind.value;
  if (kind === 'chat') {
    const cachedPrice = readOptionalPrice(group.querySelector('[name="cached_input_price"]'));
    const outputPrice = readOptionalPrice(group.querySelector('[name="output_price"]'));
    if (cachedPrice !== undefined) route.cached_input_price = cachedPrice;
    if (outputPrice !== undefined) route.output_price = outputPrice;
  }
  return route;
}

function updateAliasCheck(row, upstream, version) {
  const box = row.querySelector('[name="alias_verified"]');
  const alias = Boolean(version && upstream && upstream !== version);
  if (!alias || (box.dataset.version !== undefined && box.dataset.version !== version)) box.checked = false;
  box.dataset.version = version;
  row.querySelector('.route-alias').hidden = !alias;
}

function renderRoutePreview() {
  const fields = $('#model-form').elements;
  const version = canonicalVersion();
  const modelEnabled = fields.enabled.checked;
  const providers = new Map(state.providers.map((provider) => [provider.id, provider]));
  const current = editingModel && state.models.find((model) => model.name === editingModel.name && model.kind === fields.kind.value);
  const currentRoutes = new Map((current?.routes || []).map((r) => [JSON.stringify([r.provider_id, r.upstream_model]), r.health.state]));
  const groups = [...$('#route-rows').children].map((group, index) => {
    const rows = [...group.querySelectorAll('.route-edit')];
    const routes = rows.map(readRouteRow);
    const total = routeWeight(routes.filter((route) => route.enabled));
    for (const [i, route] of routes.entries()) {
      updateAliasCheck(rows[i], route.upstream_model, version);
      const configured = [route.limit_group, route.max_concurrent, route.rpm, route.tpm, route.context_window, route.max_batch].filter(Boolean);
      rows[i].querySelector('.route-limits .hint').textContent = configured.length ? '已设置 ' + configured.length + ' 项' : '未单独设置';
      rows[i].querySelector('.route-config-share').textContent = route.enabled && total > 0
        ? `占比 ${routeShare(route.weight / total)}` : '';
    }
    return { name: routeGroupName(index), routes };
  });

  const scenarioSelect = $('#route-scenario');
  const sourceOptions = $('#route-source-scenarios');
  const selected = scenarioSelect.value;
  const sourceIDs = new Set(groups.flatMap(({ routes }) => routes.filter((route) => route.enabled).map((route) => route.provider_id)));
  sourceOptions.replaceChildren(...state.providers.filter((provider) =>
    sourceIDs.has(provider.id) && provider.enabled && provider.health.state !== 'key_error',
  ).map((provider) => el('option', { value: `source:${provider.id}` }, `${providerOption(provider)}冷却`)));
  sourceOptions.hidden = !sourceOptions.children.length;
  scenarioSelect.value = [...scenarioSelect.options].some((option) => option.value === selected) ? selected : 'current';
  const scenario = scenarioSelect.value;
  const primarySources = new Set(groups[0]?.routes.filter((route) => route.enabled).map((route) => route.provider_id));

  for (const { routes } of groups) {
    for (const route of routes) {
      const provider = providers.get(route.provider_id);
      const localState = currentRoutes.get(JSON.stringify([route.provider_id, route.upstream_model]));
      const health = [provider?.health.state, localState];
      const simulatedCooling = scenario === 'all' || scenario === `source:${route.provider_id}` ||
        (scenario === 'primary' && primarySources.has(route.provider_id));
      if (!modelEnabled || !route.enabled) route.state = 'disabled';
      else if (!provider) route.state = 'provider_missing';
      else if (!provider.enabled) route.state = 'provider_disabled';
      else if (health.includes('key_error')) route.state = 'key_error';
      else if (simulatedCooling || health.includes('cooling')) route.state = 'cooling';
      else if (health.includes('probing')) route.state = 'probing';
      else if (health.includes('probe_ready')) route.state = 'probe_ready';
      else route.state = 'ready';
    }
  }

  const result = $('#route-preview-result');
  if (!modelEnabled) {
    result.replaceChildren(el('p', { class: 'field-hint' }, '模型停用后暂停路由。'));
    return;
  }
  if (groups.some(({ routes }) => routes.some((route) => route.enabled && !route.upstream_model))) {
    result.replaceChildren(el('p', { class: 'field-hint' }, '填写启用路由的来源侧模型名后即可预览。'));
    return;
  }
  if (groups.some(({ routes }) => routes.some((route) => route.enabled && !Number.isFinite(route.weight)))) {
    result.replaceChildren(el('p', { class: 'field-hint warn' }, '请使用 1 到 1000 的整数作为权重。'));
    return;
  }
  const candidates = candidateGroups(groups);
  const first = candidates[0]?.routes || [];
  const total = routeWeight(first);
  const order = candidates.map((group) => group.name).join(' → ');
  result.replaceChildren(
    el('p', { class: 'field-hint' }, order ? `候选组顺序：${order}` : '当前没有可尝试的路由。'),
    el('ul', { class: 'route-preview-list' }, groups.flatMap(({ name, routes }) => routes.filter((route) => route.enabled).map((route) => {
      const label = `${name} · ${providerLabel(route.provider_id)} → ${route.upstream_model}`;
      const share = first.includes(route) ? route.weight / total : null;
      const status = share !== null
        ? `首选 ${routeShare(share)}`
        : routeEligible(route) ? '前组不可用或失败后接替' : routeState[route.state];
      return el('li', {},
        el('span', { class: 'route-preview-name mono' }, label),
        share !== null ? el('progress', { max: 1, value: share, 'aria-hidden': 'true' }) : null,
        el('span', { class: 'route-preview-share' }, status + (route.state === 'probe_ready' ? ' · 待试探' : '')),
      );
    }))),
  );
}

let editingModel = null;

function canonicalVersion() {
  const first = [...document.querySelectorAll('#route-rows .route-edit')].sort((a, b) => a.dataset.position - b.dataset.position)[0];
  return $('#model-form').elements.model_version.value.trim() || first?.querySelector('[name="upstream_model"]').value.trim() || '';
}

function editModel(m, { copy = false, source, upstream = '' } = {}) {
  if (!state.providers.length) { toast('请先新增至少一个上游来源', { error: true }); return; }
  editingModel = m && !copy ? m : null;
  const form = $('#model-form');
  const f = form.elements;
  form.reset();
  f.name.value = m && !copy ? m.name : '';
  f.name.readOnly = Boolean(editingModel);
  f.model_version.value = m?.model_version || upstream;
  f.kind.value = m ? m.kind : source?.protocol === 'dashscope' ? 'embedding' : 'chat';
  syncSegmented(f.kind);
  f.dimensions.value = m && m.dimensions ? String(m.dimensions) : '';
  f.enabled.checked = m ? m.enabled : true;
  f.note.value = m ? m.note : '';
  $('#model-title').textContent = copy ? '复制模型' : m ? '编辑模型 ' + m.name : '新增模型';
  $('#model-desc').textContent = copy
    ? `复制自 ${m.name}，路由已按原模型填好；为新模型指定名称后保存。`
    : m ? '路由整体保存，保存后立即生效。'
        : '对外模型是客户端请求时使用的名字，路由决定请求发到哪个来源。';
  $('#route-rows').replaceChildren();
  if (source) $('#model-desc').textContent = source.protocol === 'dashscope'
    ? '已选百炼原生来源，请填写上游模型名、向量维度和单价。'
    : '已预填来源，请核对模型种类、上游模型名和单价。';
  const routes = m?.routes.length ? m.routes : [{ priority: 0, provider_id: source?.id, upstream_model: upstream }];
  const groups = new Map(routeGroups(routes).map(([priority, members]) => [priority, addRouteGroup(priority, members[0])]));
  for (const route of routes) addRouteRow(route, groups.get(route.priority));
  updateRouteControls();
  checkModelName();
  clearError('model-error');
  $('#model-dialog').showModal();
  requestAnimationFrame(() => syncSegmented(f.kind));
  markClean(form);
  f.name.focus();
}

function checkModelName() {
  const hint = $('#model-name-hint');
  hint.classList.remove('warn');
  if (editingModel) {
    hint.textContent = '保存后不能改名；客户端请求里的 model 就是这个名字';
    return;
  }
  const name = $('#model-form').elements.name.value.trim();
  if (name && state.models.some((m) => m.name === name)) {
    hint.textContent = '已有同名模型，不能再用这个名称新增；要修改它请关闭抽屉，在列表里点“编辑”。';
    hint.classList.add('warn');
    return;
  }
  hint.textContent = '客户端请求里的 model，例如 zhixin-chat；可用字母、数字与 . _ : -';
}

$('#model-form').elements.name.addEventListener('input', checkModelName);

$('#model-form').addEventListener('submit', async (event) => {
  event.preventDefault();
  const form = event.target;
  const f = form.elements;
  const name = f.name.value.trim();
  const kind = f.kind.value;
  const rows = [...document.querySelectorAll('#route-rows .route-edit')].sort((a, b) => a.dataset.position - b.dataset.position);
  if (!rows.length) {
    showError('model-error', '至少添加一条路由。', $('#add-route'));
    return;
  }
  const routes = [];
  const version = canonicalVersion();
  let firstProtocol;
  for (const row of rows) {
    const route = readRouteRow(row);
    const group = row.closest('.route-edit-group');
    const verified = row.querySelector('[name="alias_verified"]');
    if (route.upstream_model && route.upstream_model !== version && !verified.checked) {
      showError('model-error', '请核对并确认来源别名使用相同的模型版本。', verified);
      return;
    }
    route.verified_version = version;
    const protocol = state.providers.find((p) => p.id === route.provider_id)?.protocol;
    firstProtocol ??= protocol;
    if (kind === 'chat' && protocol === 'dashscope') {
      showError('model-error', '百炼原生协议仅支持嵌入，请为聊天模型选择 OpenAI 兼容来源。', row.querySelector('[name="provider_id"]'));
      return;
    }
    if (kind === 'embedding' && protocol !== firstProtocol) {
      showError('model-error', '同一嵌入模型的所有路由须使用相同的来源协议。', row.querySelector('[name="provider_id"]'));
      return;
    }
    if (!route.upstream_model) {
      showError('model-error', '请填写每一条路由的来源侧模型名。', row.querySelector('[name="upstream_model"]'));
      return;
    }
    if (Number.isNaN(route.input_price)) {
      showError('model-error', '采购价须为 0 到 1000000000 的整数。', group.querySelector('[name="input_price"]'));
      return;
    }
    if (kind === 'chat') {
      if (Number.isNaN(route.cached_input_price)) {
        showError('model-error', '采购价须为 0 到 1000000000 的整数。', group.querySelector('[name="cached_input_price"]'));
        return;
      }
      if (Number.isNaN(route.output_price)) {
        showError('model-error', '采购价须为 0 到 1000000000 的整数。', group.querySelector('[name="output_price"]'));
        return;
      }
      const count = [route.input_price, route.cached_input_price, route.output_price].filter((v) => v !== undefined).length;
      if (count > 0 && count < 3) {
        showError('model-error', '请同时填写本组的输入、命中与输出采购价，或全部留空。', group.querySelector('[name="input_price"]'));
        return;
      }
    }
    if (f.enabled.checked && route.enabled) {
      if (route.input_price === undefined ||
        (kind === 'chat' && (route.cached_input_price === undefined || route.output_price === undefined))) {
        showError('model-error', '启用路由前请完整填写所在组的采购价。', group.querySelector('[name="input_price"]'));
        return;
      }
    }
    if (kind === 'embedding') route.max_batch = Number(row.querySelector('[name="max_batch"]').value || 0);
    routes.push(route);
  }
  const seen = new Set();
  for (const route of routes) {
    const key = route.provider_id + '\u0000' + route.upstream_model;
    if (seen.has(key)) {
      showError('model-error', `来源 ${providerLabel(route.provider_id)} 与模型 ${route.upstream_model} 出现了重复路由。`);
      return;
    }
    seen.add(key);
  }
  if (!editingModel && state.models.some((m) => m.name === name)) {
    checkModelName();
    showError('model-error', `已存在同名模型 ${name}，不能再用这个名称新增；要修改它请关闭抽屉，在列表里点“编辑”。`, f.name);
    return;
  }
  const body = { kind, model_version: version, enabled: f.enabled.checked, note: f.note.value.trim(), routes };
  if (kind === 'embedding' && f.dimensions.value) body.dimensions = Number(f.dimensions.value);
  const editing = editingModel;
  if (editing?.enabled && !body.enabled && !await allowDisable(editing)) return;
  if (!editing) body.name = name;
  await runSave($('#model-save'), async () => {
    try {
      await api(editing ? 'PUT' : 'POST', editing ? catalogPath('models', name, editing) : '/models', body);
    } catch (err) {
      if (err.data?.code === 'conflict') {
        await refresh();
        if (editing) throw new Error('模型已被修改或删除，未覆盖最新路由。你填写的内容仍在这里，请核对后重新打开模型。');
        checkModelName();
        throw new Error(`已存在同名模型 ${name}；要修改它请关闭抽屉，在列表里点“编辑”，或换一个名称。`);
      }
      if (err.data?.code === 'not_found') {
        await refresh();
        throw new Error('这个模型已经不存在，可能刚被删除；列表已刷新。');
      }
      throw err;
    }
    $('#model-dialog').close();
    toast(editing ? '已保存，路由立即生效' : `已新增模型 ${name}`);
    refresh();
  }, 'model-error');
});

async function deleteModel(m) {
  const ok = await askConfirm({
    title: '删除这个模型？',
    message: `删除 ${m.name} 之后，客户端再请求这个名字会得到 model_not_allowed，相关的路由也会一并清理。`,
    ok: '删除',
    danger: true,
  });
  if (!ok) return;
  try {
    await api('DELETE', catalogPath('models', m.name, m));
    toast('已删除模型 ' + m.name);
    refresh();
  } catch (err) {
    if (!state.token || err.name === 'AbortError') return;
    toast(err.message, { error: true });
    if (err.status === 409) refresh();
  }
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
      const r = await api('POST', '/models/' + encodeURIComponent(m.name) + '/test?' + query, null, signal);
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
      if (!signal.aborted) result.textContent = e.message;
    } finally {
      submit.disabled = false;
    }
  };
  form.addEventListener('submit', (e) => { e.preventDefault(); run(); });
  run();
}

async function testModel(m, route) {
  const title = route ? `探测 ${m.name} · ${route.provider_id} / ${route.upstream_model}` : `测试模型 ${m.name}`;
  const query = route ? '?' + new URLSearchParams({ provider_id: route.provider_id, upstream_model: route.upstream_model }) : '';
  const target = route ? '仅向这条路由发送测试请求。' : '按调度顺序发送测试请求，失败时可能尝试其他来源。';
  if (!await askConfirm({
    title: title + '？',
    message: target + '上游可能计费，测试会更新健康状态，不扣用户积分。只想核对顺序时可使用“调度预览”。',
    ok: '发送测试',
  })) return;
  const signal = beginProbe(title);
  try {
    const r = await api('POST', '/models/' + encodeURIComponent(m.name) + '/test' + query, null, signal);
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
    refresh();
  } catch (err) {
    if (!signal.aborted) showProbe(title, el('p', { class: 'form-error' }, err.message));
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
  $('#probe-body').replaceChildren();
}

$('#probe-close').addEventListener('click', closeProbe);

export {
  refresh as loadCatalog, resetCatalog, closeProbe, focusAttentionModels, modelNeedsAttention, modelStatus, providerNeedsAttention, resetProviderFilters,
  routeGroups, candidateGroups, routeEligible, routeState, focusModel, modelInput, readRouteRow, updateAliasCheck,
};
