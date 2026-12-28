import {
  $, state, el, svgIcon, toast,
  openTab, copyChip, kindName, moment, clock, routeShare, formatMicroYuanPerMillion,
  kpiCard, emptyCard, syncSegmented, askConfirm, syncSearchField,
} from './shared.js';
import { catalogPath, loadCatalog, writeCatalog } from './catalog.js';
import {
  routeState, routeBadge, providerLabel, modelNeedsAttention, modelStatus,
  routeGroupName, routeGroups, routeEligible, candidateGroups, routeWeight, routeInput,
  modelInput,
} from './routing.js';
import { allowDisable, editModel, resetModelEditor } from './model-editor.js';
import { previewModel, testModel } from './probes.js';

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
    // WebKit 点击按钮时可能先将焦点移到菜单外，按钮收到点击之前须保留菜单。
    if (event.key === 'Tab') {
      requestAnimationFrame(() => {
        if (!menu.contains(document.activeElement)) menu.open = false;
      });
    }
  });
  return menu;
}

document.addEventListener('click', event => {
  const menu = $('.model-options[open]');
  if (menu && !menu.contains(event.target)) menu.open = false;
});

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

async function quickUpdate(m, body, message) {
  if (quickBusy.has(m.name)) return;
  quickBusy.add(m.name);
  try {
    await writeCatalog('PUT', catalogPath('models', m.name, m), body, message);
    await loadCatalog();
  } catch (err) {
    if (!state.token || err.name === 'AbortError') return;
    toast(err.message, { error: true });
    await loadCatalog();
  } finally {
    quickBusy.delete(m.name);
  }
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

$('#refresh-models').addEventListener('click', loadCatalog);

async function deleteModel(m) {
  const ok = await askConfirm({
    title: '删除这个模型？',
    message: `删除 ${m.name} 之后，客户端再请求这个名字会得到 model_not_allowed，相关的路由也会一并清理。`,
    ok: '删除',
    danger: true,
  });
  if (!ok) return;
  try {
    await writeCatalog('DELETE', catalogPath('models', m.name, m), null, '已删除模型 ' + m.name);
    loadCatalog();
  } catch (err) {
    if (!state.token || err.name === 'AbortError') return;
    toast(err.message, { error: true });
    if (err.status === 409) loadCatalog();
  }
}

function resetModels() {
  quickBusy.clear();
  modelFilter.query = '';
  modelFilter.kind = $('#model-kind').value = 'all';
  modelFilter.attention = $('#model-attention').checked = false;
  $('#model-search').value = '';
  syncSearchField($('#model-search'));
  syncSegmented($('#model-kind'));
  $('#models-list').replaceChildren();
  $('#model-kpis').replaceChildren();
  $('#model-filter-count').textContent = '';
  resetModelEditor();
}

export { focusModel, focusAttentionModels, renderModels, resetModels };
