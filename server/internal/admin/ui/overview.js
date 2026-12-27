import {
  $, api, state, el, svgIcon, setBanner, clearBanner, openTab, kindName, number, clock, renderBarChart, syncSegmented,
} from './shared.js';
import { loadCatalog, modelNeedsAttention, providerNeedsAttention, routeEligible, routeState } from './catalog.js';

const range = $('#overview-days');
const refresh = $('#refresh-overview');
const activity = $('#overview-activity');
const catalog = $('#overview-catalog-body');
const points = new Intl.NumberFormat('zh-CN', { maximumFractionDigits: 4 });
let request;

// 日期取自服务端计费日。补齐没有任务的日期时，不让浏览器所在时区改变横轴。
export function calendar(report) {
  const rows = new Map(report.daily.map(row => [row.day, row]));
  const days = [];
  const until = Date.parse(report.to_day);
  for (let time = Date.parse(report.from_day); time <= until; time += 86400000) {
    const day = new Date(time).toISOString().slice(0, 10);
    days.push(rows.get(day) || { day, complete: 0, failed: 0, pending: 0, canceled: 0, total: 0 });
  }
  return days;
}

function metric(icon, label, value, detail) {
  return el('div', { class: 'overview-stat' },
    el('dt', {}, svgIcon(icon, 16), label),
    el('dd', { class: 'overview-value' }, value),
    detail && el('dd', { class: 'hint' }, detail));
}

function link(label, action) {
  return el('button', { type: 'button', class: 'link', onclick: action }, label, svgIcon('arrowRight', 15));
}

const outcomes = [
  { key: 'complete', className: 'chart-bar-chat', label: '完整交付' },
  { key: 'failed', className: 'chart-bar-failed', label: '失败或截断' },
  { key: 'canceled', className: 'chart-bar-canceled', label: '主动停止' },
  { key: 'pending', className: 'chart-bar-pending', label: '处理中' },
];

function renderActivity(report) {
  const { tasks, points: billed } = report;
  const viewReport = link('查看模型统计', () => openTab('statistics', { days: range.value }));
  const days = calendar(report);
  if (!tasks.total) {
    activity.replaceChildren(el('div', { class: 'overview-head' },
      el('span', { class: 'leading-icon' }, svgIcon('usage')),
      el('strong', {}, '所选日期内还没有任务记录'), viewReport));
    return;
  }
  const settled = tasks.complete + tasks.failed;
  const rate = settled ? (100 * tasks.complete / settled).toFixed(1) + '%' : '—';
  const latency = tasks.p95_ms == null ? '—' : number.format(Math.round(tasks.p95_ms)) + ' ms';
  const metrics = el('dl', { class: 'overview-metrics' },
    metric('usage', '受理任务', number.format(tasks.total), '含应用内与个人 API'),
    metric('checkCircle', '完整交付率', rate, settled ? '不计主动停止和处理中' : '暂无已结束的交付结果'),
    metric('retention', '首个有效输出 P95', latency,
      tasks.p50_ms == null ? '暂无响应时间记录' : '中位数 ' + number.format(Math.round(tasks.p50_ms)) + ' ms'),
    metric('coins', '已结算积分', points.format(billed.total),
      '免费 ' + points.format(billed.free) + ' · 购买 ' + points.format(billed.paid)));
  const chart = el('div', { class: 'svg-chart-wrap' });
  const breakdown = el('div', { class: 'outcomes' },
    outcomes.map(({ key, label }) => el('div', { class: 'outcome' },
      el('i', { class: 'swatch-' + key }), label, el('strong', {}, number.format(tasks[key])))));
  const head = el('div', { class: 'overview-head' }, el('h2', {}, '每日任务'), viewReport);
  activity.replaceChildren(metrics, head, el('div', { class: 'activity-detail' }, chart, breakdown));
  renderBarChart(chart, {
    days, series: outcomes, label: '每日受理与交付情况',
    tooltipText: d => d.day + ' · 受理 ' + d.total + ' 次\n' +
      outcomes.map(o => o.label + ' ' + d[o.key]).join(' · '),
  });
}

async function loadActivity() {
  request?.abort();
  const current = request = new AbortController();
  const days = range.value;
  refresh.disabled = true;
  setBanner('overview-status', '正在读取任务记录…');
  activity.hidden = true;
  $('#overview-period').textContent = '';
  try {
    const report = await api('GET', '/statistics?summary=true&days=' + days, null, current.signal);
    if (current.signal.aborted) return;
    renderActivity(report);
    $('#overview-period').textContent = report.from_day + ' 至 ' + report.to_day + ' · 按任务受理日统计';
    activity.hidden = false;
    clearBanner('overview-status');
  } catch (err) {
    if (!current.signal.aborted) setBanner('overview-status', '未能读取任务记录。' + err.message, { tone: 'error' });
  } finally {
    if (request === current) {
      request = null;
      refresh.disabled = false;
    }
  }
}

function modelRow(model) {
  const warning = modelNeedsAttention(model);
  const status = !model.enabled ? '已停用' : !model.available ? '不可调用' : warning ? '部分可用' : '可调用';
  const usable = model.routes.filter(routeEligible).length;
  const reason = model.enabled
    ? [...new Set(model.routes.filter(r => r.enabled && r.state !== 'ready').map(r => routeState[r.state] || '状态未知'))].join('、')
    : '';
  return el('button', { class: 'model-summary', type: 'button',
    onclick: () => openTab('models', { name: model.name }) },
    el('span', { class: 'leading-icon' }, svgIcon(model.kind === 'embedding' ? 'sparkles' : 'routes', 17)),
    el('span', { class: 'summary-name' }, el('strong', {}, model.name), el('span', { class: 'sub' }, kindName[model.kind])),
    el('span', { class: 'hint summary-routes' },
      model.enabled ? (model.routes.length ? usable + ' / ' + model.routes.length + ' 条路由可用' : '未配置路由') : '已暂停调度',
      reason && el('span', { class: 'summary-reason' }, reason)),
    el('span', { class: 'badge ' + (!model.enabled ? 'off' : !model.available ? 'bad' : warning ? 'warn' : 'ok') }, status),
    svgIcon('arrowRight', 15));
}

function renderCatalog() {
  $('#overview-catalog-time').textContent = state.catalogAt ? clock(state.catalogAt) + ' 读取' : '';
  catalog.replaceChildren();
  const status = 'overview-catalog-status';
  if (!state.token) return clearBanner(status);
  if (state.catalogBusy) return setBanner(status, '正在读取模型和来源…');
  if (state.catalogError) return setBanner(status, state.catalogError, { tone: 'error' });
  clearBanner(status);
  if (!state.models.length) {
    const hasSources = state.providers.length > 0;
    catalog.append(el('div', { class: 'overview-head' },
      el('span', { class: 'hint' }, hasSources ? '已有上游来源，还未配置模型。' : '请先添加上游来源，再配置模型。'),
      link(hasSources ? '配置模型' : '前往上游来源', () => openTab(hasSources ? 'models' : 'providers'))));
  } else {
    const byAttention = m => modelNeedsAttention(m) ? 0 : m.enabled ? 1 : 2;
    const models = [...state.models].sort((a,b) => byAttention(a) - byAttention(b));
    catalog.append(...models.map(modelRow));
  }
  const blocked = state.providers.filter(providerNeedsAttention);
  if (blocked.length) catalog.append(link(blocked.length + ' 个来源需核对', () => openTab('providers', { attention: true })));
}

function loadOverview() {
  renderCatalog();
  return loadActivity();
}

function resetOverview() {
  request?.abort();
  request = null;
  range.selectedIndex = 0;
  syncSegmented(range);
  refresh.disabled = false;
  activity.hidden = true;
  activity.replaceChildren();
  catalog.replaceChildren();
  $('#overview-period').textContent = '';
  $('#overview-catalog-time').textContent = '';
  clearBanner('overview-catalog-status');
  clearBanner('overview-status');
}

range.addEventListener('change', loadActivity);
refresh.addEventListener('click', () => {
  loadCatalog();
  loadActivity();
});
$('#overview-models').addEventListener('click', () => openTab('models'));
document.addEventListener('admin:catalog-updated', renderCatalog);

export { loadOverview, resetOverview };
