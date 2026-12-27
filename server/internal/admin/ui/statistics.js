import { $, api, el, moment, setBanner, clearBanner, askConfirm } from './shared.js';

let current;
// 统计筛选、正在编辑的版本、最近一次读到的价目有各自的生命周期。
let tariff;
let latest;
let publishing;
const prices = [...document.querySelectorAll('#tariff-editor input')];
const labels = {
  input_points: '输入', output_points: '输出', embedding_points: '嵌入', pdf_page_points: '解析每页',
};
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
  if (!rows.length) return emptySection(title);
  return el('section', { class: 'surface-card' },
    el('h2', {}, title),
    el('div', { class: 'scroll table-frame', role: 'region', 'aria-label': title, tabindex: '0' },
      el('table', { class: 'grid usage-table' },
        el('thead', {}, el('tr', {}, ...headers.map(text => el('th', { scope: 'col' }, text)))),
        el('tbody', {}, rows.map(values => el('tr', {}, values.map(text => el('td', {}, text))))))));
}

function emptySection(title) {
  return el('section', { class: 'surface-card' },
    el('h2', {}, title), el('p', { class: 'hint' }, '所选范围暂无记录。'));
}

function routeReport(routes) {
  if (!routes.length) return emptySection('来源与路由');
  const firsts = new Map();
  for (const r of routes) firsts.set(r.model, (firsts.get(r.model) || 0) + r.first_attempts);
  const value = (label, text) => el('span', { class: 'route-report-value' },
    el('span', { class: 'hint' }, label), el('strong', {}, text ?? '—'));
  return el('section', { class: 'surface-card' }, el('h2', {}, '来源与路由'),
    el('div', {}, routes.map(r => {
      const entries = [
        ['优先级', r.priority], ['最近权重', r.weight || '—'], ['首选占比', rate(r.first_attempts, firsts.get(r.model))],
        ['在途', r.in_flight], ['限流', r.limited], ['拥堵或超时接手', r.capacity + r.latency],
        ['同组重试', r.same_group], ['跨组接手', r.cross_group], ['恢复试探', r.probes],
        ['粘滞命中', r.sticky], ['缓存命中', rate(r.cached, r.inputs)], ['缓存上报', rate(r.cache_reports, r.attempts)],
        ['首字 P95', time(r.first_p95_ms)],
      ];
      if (r.unknown) entries.push(['费用待核对', r.unknown + ' 次'], ['已记录成本', money(r.cost)]);
      return el('details', { class: 'route-report' },
        el('summary', {},
          el('span', { class: 'route-report-name' }, el('strong', {}, r.model),
            el('span', { class: 'hint' }, r.provider_id + ' → ' + r.route)),
          value('尝试', r.attempts), value('失败', r.failures),
          value('耗时 P95', time(r.p95_ms)), value('采购成本', r.unknown ? '待核对' : money(r.cost))),
        el('dl', {}, entries.map(([key, val]) =>
          el('div', {}, el('dt', {}, key), el('dd', {}, val ?? '—')))));
    })));
}

const states = { success: '完成', canceled: '已停止', step: '工具步骤', pending: '处理中',
  failed: '失败', interrupted: '中断', truncated: '达到输出上限' };
const costState = { unknown: '待核对', reported: '上报', estimated: '估算', zero: '无费用' };
function audit(task) {
  return el('details', {}, el('summary', {}, task.task_id),
    el('ol', {}, ...task.attempts.map(a => el('li', {},
      '步骤 ' + a.step + ' · ' + a.provider + ' / ' + a.route + ' · 优先级 ' + a.priority + ' · ' + (states[a.state] || a.state),
      el('br'), '用户 ' + metric.format(a.points) + ' 分，免费 ' + metric.format(a.free) + ' 分，价目 ' + a.tariff,
      el('br'), '采购 ' + (a.status === 'unknown' ? '待核对' : money(a.cost) + '（' + (costState[a.status] || a.status) + '）') +
      '，报价版本 ' + a.quote))));
}

export function showReport(report) {
  const { tasks: t, routes, points: p, procurement: c, payments: pay } = report;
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
    ], '同期全站核销不受上述用途、入口和任务筛选影响。已申请 ' + pay.applied + ' 分，成功 ' + pay.charged + ' 分，待核对 ' + pay.unsettled + ' 分，免扣 ' + pay.waived + ' 分。'),
    metrics('上游采购', [
      ['已记录成本', c.settled && !c.covered ? '待核对' : money(c.total), '在途 ' + money(c.reserved)],
      ['每个完成任务', t.complete && c.unknown ? '待核对' : t.complete && c.covered ? money(c.total / t.complete) : '—', '包含失败与重试支出'],
      ['失败成本', money(c.failed), '重试 ' + money(c.retried)],
      ['备用组支出', money(c.standby), '共 ' + c.attempts + ' 次尝试'],
    ], '成本覆盖率 ' + rate(c.covered,c.settled) + '，缓存节省 ' + money(c.cache_saved) + '。上游用量折算 ' + money(c.reported) + '，估算 ' + money(c.estimated) + '，另有 ' + c.unknown + ' 次待核对。失败、重试和备用组支出可能重叠。'),
    routeReport(routes),
    reportTable('失败原因', ['影响范围', '原因', '次数'], report.failures.map(r => [scope[r.failure_scope] || '任务',r.failure_reason || '未取得有效结果',r.attempts])),
    reportTable('待核对任务 · 最近 50 条', ['受理时间','任务编号','用途','状态','核对项'],report.anomalies.map(r => [moment(r.started),audit(r),r.purpose,states[r.state] || r.state,problem[r.problem] || r.problem])),
  );
  if (!publishing) acceptTariff(report.prices);
}

export function tariffDirty() {
  return !!tariff && prices.some(input => Number(input.value) !== tariff[input.name]);
}

function acceptTariff(value, replace = false) {
  latest = value;
  if (replace || !tariffDirty()) {
    tariff = value;
    for (const input of prices) input.value = tariff[input.name];
  }
  $('#tariff-card').hidden = false;
  syncTariff();
}

function priceChanges() {
  return prices.filter(i => Number(i.value) !== tariff[i.name]).map(i =>
    labels[i.name] + ' ' + metric.format(tariff[i.name]) + ' → ' +
    (i.value === '' ? '待填写' : metric.format(Number(i.value))) + ' 分');
}

function syncTariff() {
  const conflict = tariff.version !== latest.version;
  const changes = priceChanges();
  for (const input of prices) input.disabled = !!publishing;
  $('#tariff-version').textContent = tariff.version;
  $('#tariff-draft').hidden = !changes.length && !conflict;
  $('#tariff-draft').textContent = conflict ? '版本已更新' : changes.length + ' 项未发布';
  $('#tariff-discard').hidden = !changes.length && !conflict;
  $('#tariff-discard').disabled = !!publishing;
  $('#tariff-discard').textContent = conflict ? '载入最新价目' : '放弃修改';
  $('#tariff-publish').disabled = !!publishing || conflict || !changes.length;
  $('#tariff-publish').textContent = publishing ? '正在发布…' : '发布新价目';
  const review = $('#tariff-review');
  review.textContent = conflict
    ? '当前生效版本为 ' + latest.version + '，编辑内容已保留。请核对最新价目后再修改。' +
      prices.map(i => labels[i.name] + ' ' + metric.format(latest[i.name]) + ' 分').join('，')
    : changes.join('，');
  review.hidden = !review.textContent;
}

export function resetStatistics() {
  current?.abort();
  current = null;
  publishing?.abort();
  publishing = null;
  tariff = latest = null;
  $('#tariff-card').open = false;
  $('#tariff-card').hidden = true;
  $('#tariff-review').textContent = '';
  $('#tariff-version').textContent = '';
  $('#stats-period').textContent = '';
  clearBanner('tariff-status');
  clearBanner('stats-status');
  $('#stats-content').replaceChildren();
  $('#stats-report').hidden = true;
  $('#stats-filter').reset();
  $('#tariff-editor').reset();
}

export async function loadStatistics() {
  current?.abort();
  const request = current = new AbortController();
  const status = $('#stats-status');
  $('#stats-report').hidden = true;
  $('#stats-period').textContent = '';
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
$('#stats-filter').addEventListener('change', loadStatistics);
$('#tariff-editor').addEventListener('input', () => {
  clearBanner('tariff-status');
  syncTariff();
});
$('#tariff-discard').addEventListener('click', async () => {
  if (tariffDirty() && !await askConfirm({
    title: '放弃未发布的修改？', message: '恢复到已读取的价目，当前填写的数字将丢失。', ok: '放弃修改', danger: true,
  })) return;
  clearBanner('tariff-status');
  acceptTariff(latest, true);
});
$('#tariff-editor').addEventListener('submit', async event => {
  event.preventDefault();
  if (!tariff || $('#tariff-publish').disabled) return;
  const draft = { ...tariff };
  for (const input of prices) draft[input.name] = Number(input.value);
  if (!await askConfirm({
    title: '发布新的积分价目？',
    message: priceChanges().join('\n') + '\n\n新受理的任务按新价目计费，已受理的任务仍按原价计费。',
    ok: '确认发布',
  })) return;
  if (!tariff || latest.version !== draft.version) return;
  const write = publishing = new AbortController();
  clearBanner('tariff-status');
  syncTariff();
  try {
    const result = await api('PUT', '/tariff', draft, write.signal);
    if (write.signal.aborted) return;
    if (!result?.version) throw new Error('未能确认发布结果，请刷新核对。');
    acceptTariff(result, true);
    setBanner('tariff-status', '已发布 ' + result.version + '，新受理的任务将使用此价目。');
  } catch (err) {
    if (write.signal.aborted) return;
    setBanner('tariff-status', err.status === 409 ? '已有新版本，未发布这次修改。' : err.message, { tone: 'error' });
  } finally {
    if (publishing === write) {
      publishing = null;
      syncTariff();
      // 丢弃发布前发出的旧查询。即便写入时断线，也重新核对服务端版本。
      loadStatistics();
    }
  }
});
