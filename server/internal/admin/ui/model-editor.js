import {
  $, state, api, el, toast, routeShare,
  formatMicroYuanPerMillion, syncSegmented, markClean, askConfirm, showError, clearError,
  runSave,
} from './shared.js';
import { catalogPath, loadCatalog, providerProbePath, sameProviderConfig, writeCatalog } from './catalog.js';
import {
  routeState, providerLabel, providerOption, routeGroupName, routeGroups, routeEligible,
  candidateGroups, routeWeight,
} from './routing.js';

const MAX_ROUTES = 16;
const MAX_ROUTE_PRIORITY = 100;

function allowDisable(m) {
  return askConfirm({
    title: '停用模型 ' + m.name + '？',
    message: '新请求将无法使用这个模型。已保存的路由会保留，之后可以重新启用。',
    ok: '停用模型', danger: true,
  });
}

$('#add-model').addEventListener('click', () => editModel(null));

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
    const selected = () => state.providers.find(p => p.id === select.value);
    const provider = selected();
    if (!provider || provider.protocol === 'dashscope') return;
    const label = discover.textContent;
    discover.disabled = true;
    discover.textContent = '读取中…';
    try {
      const result = await api('POST', providerProbePath(provider));
      if (!row.isConnected || !sameProviderConfig(provider, selected())) return;
      if (!result.ok) throw new Error(result.error || '无法获取模型列表');
      const names = result.models || [];
      state.upstreamNames.set(provider.id, names);
      refreshSuggestions();
      toast(names.length ? `已读取 ${names.length} 个模型，可在输入框中选择` : '来源没有列出模型，可以手工填写');
    } catch (err) {
      if (err.name === 'AbortError' || !row.isConnected || !sameProviderConfig(provider, selected())) return;
      toast(err.message, { error: true });
      if (err.status === 409) loadCatalog();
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

// 浏览器校验时必须能聚焦出错的输入框，先展开包含错误的路由限制。
const modelForm = $('#model-form');
modelForm.noValidate = true;
modelForm.addEventListener('submit', async (event) => {
  event.preventDefault();
  const form = event.target;
  for (const limits of form.querySelectorAll('.route-limits:not([open])')) {
    if (limits.querySelector(':invalid')) limits.open = true;
  }
  if (!form.reportValidity()) return;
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
      await writeCatalog(editing ? 'PUT' : 'POST', editing ? catalogPath('models', name, editing) : '/models',
        body, editing ? '已保存，路由立即生效' : `已新增模型 ${name}`);
    } catch (err) {
      if (err.data?.code === 'conflict') {
        await loadCatalog();
        if (editing) throw new Error('模型已被修改或删除，未覆盖最新路由。你填写的内容仍在这里，请核对后重新打开模型。');
        checkModelName();
        throw new Error(`已存在同名模型 ${name}；要修改它请关闭抽屉，在列表里点“编辑”，或换一个名称。`);
      }
      if (err.data?.code === 'not_found') {
        await loadCatalog();
        throw new Error('这个模型已经不存在，可能刚被删除；列表已刷新。');
      }
      throw err;
    }
    $('#model-dialog').close();
    loadCatalog();
  }, 'model-error');
});

function resetModelEditor() {
  editingModel = null;
  $('#model-form').reset();
  for (const id of ['model-title', 'model-desc', 'model-name-hint', 'model-route-count',
    'route-rows', 'route-source-scenarios', 'route-preview-result']) {
    $('#' + id).replaceChildren();
  }
  clearError('model-error');
}

$('#model-dialog').addEventListener('close', () => {
  if (!$('#model-dialog').open) resetModelEditor();
});

export { renderRoutePreview, readRouteRow, updateAliasCheck, editModel, allowDisable, resetModelEditor };
