import {
  $, state, api, el, number, compactNumber, percent, kindList, kindName,
  routeShare, formatCostYuan, renderBarChart, openTab, setBanner, clearBanner,
} from './shared.js';

// ---- 路由统计 ----
let usageRequest;
let usageFilters = {};
let usageDay = null;
let report = null;
let sortState = { key: 'tokens', dir: -1 };

const usagePart = () => ({
  attempts: 0,
  first_attempts: 0,
  failover_attempts: 0,
  successes: 0,
  truncated_attempts: 0,
  canceled_attempts: 0,
  tokens: 0,
  estimated_tokens: 0,
  input_tokens: 0,
  cached_tokens: 0,
  first_input_tokens: 0,
  first_cached_tokens: 0,
  failover_input_tokens: 0,
  failover_cached_tokens: 0,
  first_input_reports: 0,
  first_cached_reports: 0,
  failover_input_reports: 0,
  failover_cached_reports: 0,
  cost_micro_yuan: 0,
});

function addUsage(total, part) {
  for (const field of Object.keys(total)) total[field] += part[field];
  return total;
}

function successRate(u) {
  return u.attempts ? percent.format(u.successes / u.attempts) : '—';
}

function estimateNote(tokens, estimated) {
  return estimated > tokens ? `另估算 ${number.format(estimated)}` : `含估算 ${number.format(estimated)}`;
}

function cacheRatio(input, cached, inputReports, cachedReports) {
  return input > 0 && inputReports > 0 && inputReports === cachedReports
    ? routeShare(cached / input) : '';
}

function cacheHitRate(u) {
  if (u.input_tokens !== u.first_input_tokens + u.failover_input_tokens) return '';
  return cacheRatio(u.input_tokens, u.cached_tokens,
    u.first_input_reports + u.failover_input_reports, u.first_cached_reports + u.failover_cached_reports);
}

function cacheNotes(u) {
  const reports = u.first_input_reports + u.failover_input_reports;
  const reported = u.first_cached_reports + u.failover_cached_reports;
  const parts = [];
  const hit = cacheHitRate(u);
  if (hit) parts.push(`输入缓存命中 ${hit}`);
  const first = cacheRatio(u.first_input_tokens, u.first_cached_tokens, u.first_input_reports, u.first_cached_reports);
  const failover = cacheRatio(u.failover_input_tokens, u.failover_cached_tokens, u.failover_input_reports, u.failover_cached_reports);
  if (!hit && first) parts.push(`首次命中 ${first}`);
  if (!hit && failover) parts.push(`换路命中 ${failover}`);
  if (hit && first && failover) parts.push(`首次 ${first} · 换路 ${failover}`);
  if (reports > reported) parts.push(`缓存字段缺报 ${number.format(reports - reported)}/${number.format(reports)} 条`);
  if (u.input_tokens !== u.first_input_tokens + u.failover_input_tokens) parts.push('部分输入缺少缓存字段覆盖记录');
  return parts.join(' · ');
}

function renderEmbeddingCache(cache, kinds, model, date) {
  const value = $('#usage-embedding-cache');
  const detail = $('#usage-embedding-cache-detail');
  const rows = (cache || []).filter((row) => kinds.includes('embedding') && (!model || row.model === model));
  let hits = 0;
  let writes = 0;
  const parts = [];
  for (const row of rows) {
    const counts = date ? row.daily[date] : { hits: row.hits, writes: row.writes };
    if (!counts || (!counts.hits && !counts.writes)) continue;
    hits += counts.hits;
    writes += counts.writes;
    parts.push(`${row.model} ${number.format(counts.hits)}/${number.format(counts.writes)}`);
  }
  if (!parts.length) {
    value.textContent = '—';
    detail.textContent = kinds.includes('embedding') ? '所选范围内暂无共享池写入或命中' : '已按聊天用途筛选';
    return;
  }
  const ratio = hits + writes ? percent.format(hits / (hits + writes)) : '—';
  value.textContent = `${number.format(hits)} 命中 / ${number.format(writes)} 写入`;
  detail.textContent = `${date ? date + ' · ' : ''}命中率 ${ratio} · ${parts.join('，')}`;
}

$('#usage-days').addEventListener('change', loadUsage);
$('#refresh-usage').addEventListener('click', loadUsage);
$('#usage-kind').addEventListener('change', () => {
  usageFilters.kind = $('#usage-kind').value;
  renderUsage();
});
for (const field of ['model', 'provider', 'upstream']) {
  $('#usage-' + field).addEventListener('change', (event) => {
    usageFilters[field] = event.target.value;
    if (field !== 'upstream') usageFilters.upstream = '';
    renderUsage();
  });
}
$('#clear-usage-filters').addEventListener('click', () => {
  usageFilters = {};
  renderUsage();
  $('#usage-kind').focus();
});
$('#usage-metric').addEventListener('change', renderUsage);
$('#usage-group').addEventListener('change', renderUsage);
$('#clear-usage-day').addEventListener('click', () => {
  usageDay = null;
  renderUsage();
  $('#usage-group').focus();
});

document.querySelectorAll('[data-usage-sort]').forEach((btn) => {
  btn.addEventListener('click', () => {
    const key = btn.dataset.usageSort;
    if (sortState.key === key) sortState.dir = -sortState.dir;
    else sortState = { key, dir: -1 };
    renderUsage();
  });
});

function openRouteUsage(model, route) {
  usageFilters = {
    kind: model.kind,
    model: model.name,
    provider: route.provider_id,
    upstream: route.upstream_model,
  };
  usageDay = null;
  $('#usage-group').value = 'route';
  openTab('usage');
}

function setUsageOptions(field, items, placeholder) {
  const select = $('#usage-' + field);
  const selected = usageFilters[field] || '';
  const values = [...new Set([...items, selected])].filter(Boolean).sort((a, b) => a.localeCompare(b));
  select.replaceChildren(
    el('option', { value: '' }, placeholder),
    ...values.map((value) => el('option', { value }, value)),
  );
  select.value = selected;
}

function renderUsageFilters(routes) {
  const { kind = 'all', model, provider, upstream } = usageFilters;
  $('#usage-kind').value = kind;
  setUsageOptions('model', [...state.models.map((m) => m.name), ...routes.map((r) => r.model)], '全部模型');
  setUsageOptions('provider', [...state.providers.map((p) => p.id), ...routes.map((r) => r.provider_id)], '全部来源');
  $('#usage-upstream-field').hidden = !model || !provider;
  if (model && provider) {
    const configured = state.models.find((m) => m.name === model)?.routes ?? [];
    const upstreams = [
      ...configured.filter((r) => r.provider_id === provider),
      ...routes.filter((r) => r.model === model && r.provider_id === provider),
    ];
    setUsageOptions('upstream', upstreams.map((r) => r.upstream_model), '全部来源侧模型');
  }
  $('#clear-usage-filters').hidden = kind === 'all' && !model && !provider && !upstream;
}

async function loadUsage() {
  usageRequest?.abort();
  const current = new AbortController();
  usageRequest = current;
  report = null;
  const status = $('#usage-status');
  setBanner(status, '正在读取路由用量…');
  $('#usage-report').hidden = true;
  try {
    const result = await api('GET', '/usage?days=' + $('#usage-days').value, null, current.signal);
    if (current.signal.aborted) return;
    report = result;
    renderUsage();
    clearBanner(status);
    $('#usage-report').hidden = false;
  } catch (err) {
    if (!current.signal.aborted) {
      setBanner(status, '读取用量失败：' + err.message, { tone: 'error' });
    }
  }
}

function resetUsage() {
  usageRequest?.abort();
  report = null;
  usageFilters = {};
  usageDay = null;
}

function renderUsage() {
  if (!report) return;
  renderUsageFilters(report.routes);
  const { kind = 'all', model, provider, upstream } = usageFilters;
  const kinds = kind === 'all' ? kindList : [kind];
  const routes = report.routes.filter((r) =>
    kinds.includes(r.kind) &&
    (!model || r.model === model) &&
    (!provider || r.provider_id === provider) &&
    (!upstream || r.upstream_model === upstream),
  );
  const days = report.daily.map(({ day }) => ({ day, chat: usagePart(), embedding: usagePart() }));
  const byDate = new Map(days.map((day) => [day.day, day]));
  for (const route of routes) {
    for (const [date, usage] of Object.entries(route.daily)) {
      const target = byDate.get(date);
      if (target) addUsage(target[route.kind], usage);
    }
  }
  if (!byDate.has(usageDay)) usageDay = null;

  const totals = usagePart();
  const chatTotals = usagePart();
  for (const day of days) {
    for (const k of kinds) addUsage(totals, day[k]);
    if (kinds.includes('chat')) addUsage(chatTotals, day.chat);
  }

  $('#usage-period').textContent = days.length
    ? `${days[0].day} 至 ${days.at(-1).day} · ${report.timezone}`
    : report.timezone;
  $('#usage-tokens').textContent = number.format(totals.tokens);
  $('#usage-estimate').textContent = estimateNote(totals.tokens, totals.estimated_tokens);
  $('#usage-cost').textContent = `成本 ${formatCostYuan(totals.cost_micro_yuan)}（${number.format(totals.cost_micro_yuan)} 微元）`;
  $('#usage-cache').textContent = cacheNotes(chatTotals);
  renderEmbeddingCache(report.cache, kinds, model, usageDay);

  $('#usage-attempts').textContent = number.format(totals.attempts);
  $('#usage-attempt-detail').textContent = `${number.format(totals.first_attempts)} 首次 · ${number.format(totals.failover_attempts)} 故障切换`;
  $('#usage-unsuccessful').textContent = `${number.format(totals.attempts - totals.successes)} 次未成功`;
  $('#usage-success-rate').textContent = successRate(totals);
  $('#usage-successes').textContent = `${number.format(totals.successes)} 次成功`;

  const selectUsageDay = (date) => updateUsageDay(date, routes, byDate, kinds);
  renderUsageChart(days, kinds, totals.attempts > 0, selectUsageDay);
  updateUsageDay(usageDay, routes, byDate, kinds);
}

function renderUsageChart(days, kinds, hasAttempts, selectUsageDay) {
  for (const kind of kindList) $('#legend-' + kind).hidden = !kinds.includes(kind);
  $('#usage-legend').hidden = !hasAttempts;
  $('#usage-chart-empty').hidden = hasAttempts;
  const wrap = $('#usage-chart-wrap');
  wrap.hidden = !hasAttempts;
  if (!hasAttempts) {
    wrap.replaceChildren();
    return;
  }

  const metric = $('#usage-metric');
  const metricKey = metric.value;
  const metricLabel = metric.selectedOptions[0].textContent;
  const amount = (u) => (metricKey === 'unsuccessful' ? u.attempts - u.successes : u[metricKey]);
  const chartDays = days.map((d) => ({
    day: d.day,
    chat: kinds.includes('chat') ? amount(d.chat) : 0,
    embedding: kinds.includes('embedding') ? amount(d.embedding) : 0,
  }));
  const series = [
    ...(kinds.includes('chat') ? [{ key: 'chat', className: 'chart-bar-chat' }] : []),
    ...(kinds.includes('embedding') ? [{ key: 'embedding', className: 'chart-bar-emb' }] : []),
  ];

  renderBarChart(wrap, {
    days: chartDays,
    series,
    stacked: true,
    selectedDay: usageDay,
    onSelect: selectUsageDay,
    formatValue: (v) => (metricKey === 'cost_micro_yuan' ? formatCostYuan(v) : compactNumber.format(v)),
    tooltipText: (d) => {
      const sum = d.chat + d.embedding;
      const val = metricKey === 'cost_micro_yuan' ? `${formatCostYuan(sum)}（${number.format(sum)} 微元）` : number.format(sum);
      return `${d.day} · ${metricLabel}：${val}`;
    },
  });
}

function updateUsageDay(date, routes, byDate, kinds) {
  usageDay = date;
  for (const col of $('#usage-chart-wrap').querySelectorAll('.chart-day-col')) {
    col.setAttribute('aria-pressed', String(col.dataset.day === date));
  }
  $('#usage-table-scope').textContent = date || '整个区间';
  $('#clear-usage-day').hidden = !date;
  const day = byDate.get(date);
  const detail = $('#usage-day-detail');
  const total = day ? addUsage(addUsage(usagePart(), day.chat), day.embedding) : null;
  detail.textContent = total
    ? `${date} · ${number.format(total.tokens)} Token（${estimateNote(total.tokens, total.estimated_tokens)}） · 成本 ${formatCostYuan(total.cost_micro_yuan)} · ${number.format(total.attempts)} 次尝试（${number.format(total.first_attempts)} 首次，${number.format(total.failover_attempts)} 切换） · ${number.format(total.attempts - total.successes)} 次未成功${cacheHitRate(day.chat) ? ` · 输入缓存命中 ${cacheHitRate(day.chat)}` : ''}`
    : ($('#usage-chart-wrap').hidden ? '' : '点击柱状图中的任意日期可筛选当天明细。');
  if (report) renderEmbeddingCache(report.cache, kinds, usageFilters.model, usageDay);
  renderUsageTable(routes, date);
}

function sortMetricValue(u, key) {
  switch (key) {
    case 'cost': return u.cost_micro_yuan;
    case 'attempts': return u.attempts;
    case 'unsuccessful': return u.attempts - u.successes;
    case 'rate': return u.attempts ? u.successes / u.attempts : -1;
    default: return u.tokens;
  }
}

function renderUsageTable(routes, date) {
  const group = $('#usage-group').value;
  const rows = new Map();
  for (const r of routes) {
    const usage = date ? r.daily[date] : r.usage;
    if (!usage) continue;
    const label = group === 'provider' ? r.provider_id : r.model;
    const sub = group === 'route' ? `${r.provider_id} → ${r.upstream_model}` : '';
    const key = JSON.stringify([label, r.kind, sub]);
    if (!rows.has(key)) rows.set(key, { label, sub, kind: r.kind, usage: usagePart() });
    addUsage(rows.get(key).usage, usage);
  }

  document.querySelectorAll('[data-usage-sort]').forEach((btn) => {
    const active = btn.dataset.usageSort === sortState.key;
    btn.classList.toggle('is-active', active);
    btn.textContent = btn.textContent.replace(/[↑↓]$/, '').trim() + (active ? (sortState.dir > 0 ? ' ↑' : ' ↓') : '');
  });

  const target = $('#usage-rows');
  target.replaceChildren();
  if (!rows.size) {
    target.append(el('tr', {}, el('td', { colspan: 10, class: 'empty' }, '没有符合条件的用量记录。')));
    return;
  }

  const sorted = [...rows.values()].sort((a, b) =>
    sortState.dir * (sortMetricValue(a.usage, sortState.key) - sortMetricValue(b.usage, sortState.key)) ||
    b.usage.tokens - a.usage.tokens ||
    a.label.localeCompare(b.label),
  );

  for (const { label, sub, kind, usage: u } of sorted) {
    const incomplete = [
      u.truncated_attempts ? `截断 ${number.format(u.truncated_attempts)}` : '',
      u.canceled_attempts ? `取消 ${number.format(u.canceled_attempts)}` : '',
    ].filter(Boolean).join(' · ');
    const cache = kind === 'chat' ? cacheNotes(u) : '';
    target.append(el('tr', {},
      el('td', {}, el('span', { class: 'mono' }, label), sub ? el('div', { class: 'sub mono' }, sub) : null),
      el('td', { class: 'nowrap' }, el('span', { class: 'tag' }, kindName[kind])),
      el('td', { class: 'numeric' }, number.format(u.tokens), cache ? el('div', { class: 'sub' }, cache) : null),
      el('td', { class: 'numeric' }, number.format(u.estimated_tokens)),
      el('td', { class: 'numeric', title: `${number.format(u.cost_micro_yuan)} 微元` }, formatCostYuan(u.cost_micro_yuan)),
      [u.attempts, u.first_attempts, u.failover_attempts].map((n) => el('td', { class: 'numeric' }, number.format(n))),
      el('td', { class: 'numeric' }, number.format(u.attempts - u.successes), incomplete ? el('div', { class: 'sub' }, incomplete) : null),
      el('td', { class: 'numeric' }, successRate(u)),
    ));
  }
}

export { loadUsage, resetUsage, openRouteUsage };
