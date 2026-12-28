import { $, api, el, moment, setBanner, clearBanner, toast } from './shared.js';

let current;
let tariff;
const metric = new Intl.NumberFormat('zh-CN', { maximumFractionDigits: 4 });
const cost = new Intl.NumberFormat('zh-CN', { style: 'currency', currency: 'CNY', maximumFractionDigits: 6 });
const money = units => cost.format(units / 1e6);
const rate = (n, d) => d ? (100 * n / d).toFixed(1) + '%' : '—';
const time = ms => ms == null ? '—' : metric.format(Math.round(ms)) + ' ms';
const problem = {unearned: '未交付却扣分', repriced: '价目版本变化', duplicate: '重复结算', reservation: '重试预留变化', stale: '长期占用', unknown: '采购费用待核对'};
const scope = { source: '来源', route: '路由', request: '请求', shared: '共享额度或凭据' };

function metrics(title, entries, note) {
  return el('section', { class: 'surface-card' },
    el('h2', {}, title),
    el('dl', { class: 'kpi-grid kpi-4' }, ...entries.map(([label, value, detail]) =>
      el('div', { class: 'kpi-card' },
        el('dt', {}, label),
        el('dd', { class: 'kpi-value' }, String(value)),
        el('dd', { class: 'kpi-sub' }, detail)))),
    el('p', { class: 'hint card-footnote' }, note));
}

function reportTable(title, headers, rows) {
  return el('section', { class: 'surface-card' },
    el('h2', {}, title),
    el('div', { class: 'scroll table-frame', role: 'region', 'aria-label': title, tabindex: '0' },
      el('table', { class: 'grid usage-table' },
        el('thead', {}, el('tr', {}, ...headers.map(text => el('th', { scope: 'col' }, text)))),
        el('tbody', {}, ...rows.map(values => el('tr', {}, ...values.map(text => el('td', { class: 'nowrap' }, text)))),
          ...(rows.length ? [] : [el('tr', {}, el('td', { class: 'empty', colspan: headers.length }, '所选范围暂无记录。'))])))));
}

const states = { success: '完成', canceled: '已停止', step: '工具步骤', pending: '处理中',
  failed: '失败', interrupted: '中断', truncated: '达到输出上限' };
const costState = { unknown: '待核对', reported: '上报', estimated: '估算', zero: '无费用' };
function audit(task) {
  return el('details', {}, el('summary', {}, task.task_id),
    el('ol', {}, ...task.attempts.map(a => el('li', {},
      '步骤 ' + a.step + ' · ' + a.provider + ' / ' + a.route + ' · 优先级 ' + a.priority + ' · ' + (states[a.state] || a.state),
      el('br'), '用户 ' + metric.format(a.points) + ' 分，免费 ' + metric.format(a.free) + ' 分，价目 ' + a.tariff,
      el('br'), '采购 ' + money(a.cost) + '（' + (costState[a.status] || a.status) + '），报价版本 ' + a.quote))));
}

export function showReport(report) {
  const { tasks: t, routes, points: p, procurement: c, payments: pay } = report;
  const firsts = new Map();
  for (const r of routes) firsts.set(r.model, (firsts.get(r.model) || 0) + r.first_attempts);
  $('#stats-period').textContent = report.from_day + ' 至 ' + report.to_day + ' · 按任务首次受理日统计，仅含启用任务记录后的数据';
  $('#stats-content').replaceChildren(
    metrics('学习任务', [
      ['已受理', t.total, '进行中 ' + t.pending + ' · 主动停止 ' + t.canceled],
      ['完整交付', rate(t.complete, t.complete + t.failed), '完成 ' + t.complete + ' · 失败或截断 ' + t.failed],
      ['首个有效输出 P95', time(t.p95_ms), 'P50 ' + time(t.p50_ms) + ' · 无输出 ' + t.no_output],
      ['换路挽回率', rate(t.rescued, t.initial_failures), '挽回 ' + t.rescued + ' / 首选失败 ' + t.initial_failures],
    ], '有效批改 ' + t.graded + ' / ' + t.grades + '。已拒绝、尚未完成和主动停止的请求不计入完整交付率。'),
    metrics('用户积分', [
      ['已结算', metric.format(p.total), '个人 API ' + metric.format(p.api)],
      ['使用免费积分', metric.format(p.free), '按账号每日额度'],
      ['使用购买积分', metric.format(p.paid), '累计取整前'],
      ['在途预留', metric.format(p.reserved), '结算时释放'],
    ], '同期全站核销（独立于用途筛选）  已申请 ' + pay.applied + ' 分，成功 ' + pay.charged + ' 分，待核对 ' + pay.unsettled + ' 分，免扣 ' + pay.waived + ' 分。'),
    metrics('上游采购', [
      ['已记录成本', c.settled && !c.covered ? '待核对' : money(c.total), '在途 ' + money(c.reserved)],
      ['每个完成任务', t.complete && c.covered ? money(c.total / t.complete) : '—', '含全部失败与重试支出'],
      ['失败成本', money(c.failed), '重试 ' + money(c.retried)],
      ['备用组支出', money(c.standby), '共 ' + c.attempts + ' 次尝试'],
    ], '成本覆盖率 ' + rate(c.covered,c.settled) + '，缓存节省 ' + money(c.cache_saved) + '。上游用量折算 ' + money(c.reported) + '，估算 ' + money(c.estimated) + '，另有 ' + c.unknown + ' 次待核对。失败、重试和备用组支出可能重叠。'),
    reportTable('来源与路由', ['服务 / 来源','优先级','最近权重','首选占比','尝试','在途','失败','限流','拥堵接手','同组重试','跨组接手','恢复试探','粘滞命中','首字 P95','耗时 P95','缓存命中','缓存上报','采购成本'],
      routes.map(r => [r.model + ' / ' + r.provider_id + ' · ' + r.route,r.priority,r.weight || '—',rate(r.first_attempts,firsts.get(r.model)),r.attempts,r.in_flight,r.failures,r.limited,r.capacity+r.latency,r.same_group,r.cross_group,r.probes,r.sticky,time(r.first_p95_ms),time(r.p95_ms),rate(r.cached,r.inputs),rate(r.cache_reports,r.attempts),money(r.cost)])),
    reportTable('失败原因', ['影响范围', '原因', '次数'], report.failures.map(r => [scope[r.failure_scope] || '任务',r.failure_reason || '未取得有效结果',r.attempts])),
    reportTable('待核对任务 · 最近 50 条', ['受理时间','任务编号','用途','状态','核对项'],report.anomalies.map(r => [moment(r.started),audit(r),r.purpose,states[r.state] || r.state,problem[r.problem] || r.problem])),
  );
  tariff = report.prices;
  $('#tariff-version').textContent = tariff.version;
  for (const input of document.querySelectorAll('#tariff-editor input')) input.value = tariff[input.name];
}

export function resetStatistics() {
  current?.abort();
  current = null;
  tariff = null;
  $('#stats-content').replaceChildren();
  $('#stats-report').hidden = true;
  $('#stats-filter').reset();
  $('#tariff-editor').reset();
}

export async function loadStatistics() {
  current?.abort();
  const request = current = new AbortController();
  const status = $('#stats-status');
  tariff = null;
  setBanner(status, '正在读取模型统计…');
  const params = new URLSearchParams(new FormData($('#stats-filter')));
  try {
    const report = await api('GET','/statistics?' + params, null, request.signal);
    if (request.signal.aborted) return;
    showReport(report);
    $('#stats-report').hidden = false;
    clearBanner(status);
  } catch (err) {
    if (!request.signal.aborted) setBanner(status,'统计读取失败，请重试。' + err.message,{ tone: 'error' });
  }
}

$('#stats-filter').addEventListener('submit', event => { event.preventDefault(); loadStatistics(); });
$('#stats-filter').addEventListener('change', () => {
  $('#stats-report').hidden = true;
  loadStatistics();
});
$('#tariff-editor').addEventListener('submit', async event => {
  event.preventDefault();
  if (!tariff) return;
  const updated = { ...tariff };
  for (const [field,value] of new FormData(event.currentTarget)) updated[field] = Number(value);
  if (!window.confirm('确认发布新的积分价目？发布后受理的任务将使用新价格。')) return;
  const source = current;
  const submit = event.currentTarget.querySelector('button');
  submit.disabled = true;
  try {
    await api('PUT', '/tariff', updated);
    if (current !== source) return;
    toast('已发布新价目');
    await loadStatistics();
  } catch (e) {
    if (current !== source) return;
    setBanner('stats-status', '发布失败，请刷新核对价目。' + e.message, { tone: 'error' });
  } finally {
    submit.disabled = false;
  }
});
