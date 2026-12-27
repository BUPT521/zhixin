import { $, api, el, number, compactNumber, percent, kpiCard, renderBarChart, setBanner, clearBanner } from './shared.js';

let retentionRequest;
const DAY_MS = 86400000;
const FEATURE_LABELS = Object.freeze({
  library: '学习库',
  search: '查找',
  ai_chat: 'AI 对话',
  todo: '待办',
  materials: '材料',
  memory: '记忆',
  sync_backup: '同步备份',
  import_export: '导入导出',
});

function retentionDays(from, to) {
  return Math.round((Date.parse(to + 'T00:00:00Z') - Date.parse(from + 'T00:00:00Z')) / DAY_MS);
}

const retentionRate = (part, total) => (total > 0 ? percent.format(part / total) : '—');

$('#retention-days').addEventListener('change', loadRetention);
$('#refresh-retention').addEventListener('click', loadRetention);

export function hasRetentionData(report) {
  return report.daily.some(d => d.devices || d.users || d.installs)
    || report.cohorts.length > 0
    || Object.values(report.active_windows || {}).some(n => n > 0)
    || report.features?.some(row => row.used_installs || row.active_installs)
    || report.versions?.length > 0 || report.platforms?.length > 0;
}

async function loadRetention() {
  retentionRequest?.abort();
  const current = new AbortController();
  retentionRequest = current;
  const status = $('#retention-status');
  $('#retention-period').textContent = '';
  $('#retention-empty').hidden = true;
  setBanner(status, '正在读取留存数据…');
  $('#retention-report').hidden = true;
  try {
    const report = await api('GET', '/retention?days=' + $('#retention-days').value, null, current.signal);
    if (current.signal.aborted) return;
    const available = hasRetentionData(report);
    $('#retention-report').hidden = !available;
    $('#retention-empty').hidden = available;
    renderRetention(report, available);
    clearBanner(status);
  } catch (err) {
    if (current.signal.aborted) return;
    $('#retention-report').hidden = true;
    $('#retention-empty').hidden = true;
    setBanner(status, '读取留存失败，' + err.message, { tone: 'error' });
  }
}

function renderRetention(report, available) {
  const today = report.daily.length ? report.daily.at(-1).day : '';
  $('#retention-period').textContent = report.daily.length
    ? `${report.daily[0].day} 至 ${today} · ${report.timezone}`
    : report.timezone;
  if (!available) return;
  const cohortStats = renderRetentionCohorts(report.cohorts, today);
  renderRetentionKpis(report.daily, cohortStats);
  renderRetentionChart(report.daily);
  renderRetentionDaily(report.daily);
  renderRetentionWindows(report.active_windows);
  renderRetentionShares(report.versions, report.platforms);
  renderRetentionFeatures(report);
}

function renderRetentionKpis(daily, stats) {
  const latest = daily.at(-1);
  $('#retention-kpis').replaceChildren(
    kpiCard({ label: '首次上报的匿名安装', value: number.format(stats.installs),
      subs: [stats.cohortCount ? `${stats.cohortCount} 个首次出现日批次` : '所选区间暂无新增记录'] }),
    kpiCard({
      label: '7 日加权留存',
      value: stats.weekInstalls ? retentionRate(stats.weekReturned, stats.weekInstalls) : '—',
      subs: [stats.weekInstalls ? `${number.format(stats.weekReturned)} / ${number.format(stats.weekInstalls)}（观察满 7 天）` : '暂无观察满 7 天的批次'],
    }),
    kpiCard({
      label: '28 日加权留存',
      value: stats.monthInstalls ? retentionRate(stats.monthReturned, stats.monthInstalls) : '—',
      subs: [stats.monthInstalls ? `${number.format(stats.monthReturned)} / ${number.format(stats.monthInstalls)}（观察满 28 天）` : '暂无观察满 28 天的批次'],
    }),
    kpiCard({
      label: '最新日活',
      value: latest ? number.format(latest.devices) : '—',
      subs: [latest ? `${latest.day} · 全设备日活，按安装哈希去重` : '暂无日活记录'],
    }),
  );
}

function renderRetentionChart(daily) {
  const wrap = $('#retention-chart-wrap');
  if (!daily.some(day => day.devices > 0)) {
    wrap.replaceChildren(el('p', { class: 'empty' }, '暂无每日活跃数据。'));
    return;
  }
  renderBarChart(wrap, {
    days: daily.map((d) => ({ day: d.day, devices: d.devices })),
    series: [{ key: 'devices', className: 'chart-bar-chat' }],
    stacked: false,
    formatValue: (v) => compactNumber.format(v),
    tooltipText: (d) => `${d.day} · 全设备日活 ${number.format(d.devices)}`,
  });
}

function retentionMeterCell(part, total) {
  const pct = total > 0 ? Math.min(100, (part / total) * 100) : 0;
  const bar = el('span', { class: 'retention-meter-fill' });
  bar.style.width = `${pct.toFixed(1)}%`;
  return el('div', { class: 'retention-cell' },
    el('span', { class: 'retention-meter', 'aria-hidden': 'true' }, bar),
    el('span', {}, retentionRate(part, total)),
  );
}

function renderRetentionCohorts(cohorts, today) {
  const body = $('#retention-cohort-rows');
  body.replaceChildren();
  $('#retention-cohorts').hidden = !cohorts.length;
  let installs = 0;
  let weekInstalls = 0;
  let weekReturned = 0;
  let monthInstalls = 0;
  let monthReturned = 0;

  for (const cohort of cohorts) {
    installs += cohort.installs;
    const age = retentionDays(cohort.first_day, today);
    const weekClosed = age > 7;
    const monthClosed = age > 28;
    if (weekClosed) {
      weekInstalls += cohort.installs;
      weekReturned += cohort.returned_7d;
    }
    if (monthClosed) {
      monthInstalls += cohort.installs;
      monthReturned += cohort.returned_28d;
    }
    body.append(el('tr', {},
      el('td', { class: 'mono nowrap' }, cohort.first_day),
      el('td', { class: 'numeric' }, number.format(cohort.installs)),
      el('td', { class: 'numeric' }, number.format(cohort.returned_7d)),
      el('td', { class: 'numeric' }, weekClosed
        ? retentionMeterCell(cohort.returned_7d, cohort.installs)
        : el('span', { class: 'tag' }, '观察未满')),
      el('td', { class: 'numeric' }, number.format(cohort.returned_28d)),
      el('td', { class: 'numeric' }, monthClosed
        ? retentionMeterCell(cohort.returned_28d, cohort.installs)
        : el('span', { class: 'tag' }, '观察未满')),
    ));
  }

  const parts = [];
  if (cohorts.length) parts.push(`${number.format(installs)} 台首次上报的匿名安装`);
  if (weekInstalls) parts.push(`7 日留存 ${retentionRate(weekReturned, weekInstalls)}`);
  if (monthInstalls) parts.push(`28 日留存 ${retentionRate(monthReturned, monthInstalls)}`);
  $('#retention-summary').textContent = parts.join(' · ');

  return { cohortCount: cohorts.length, installs, weekInstalls, weekReturned, monthInstalls, monthReturned };
}

function renderRetentionDaily(daily) {
  const body = $('#retention-daily-rows');
  body.replaceChildren();
  for (const day of [...daily].reverse()) {
    body.append(el('tr', {},
      el('td', { class: 'mono nowrap' }, day.day),
      el('td', { class: 'numeric' }, number.format(day.devices)),
      el('td', { class: 'numeric' }, number.format(day.installs)),
      el('td', { class: 'numeric' }, number.format(day.users)),
    ));
  }
}

function renderRetentionWindows(windows) {
  const wrap = $('#retention-window-kpis');
  wrap.hidden = !windows;
  if (!windows) return wrap.replaceChildren();
  const w = windows;
  wrap.replaceChildren(
    kpiCard({
      label: '近 7 天活跃设备',
      value: w.devices_7d == null ? '—' : number.format(w.devices_7d),
      subs: ['全设备日活去重 · 含今天'],
    }),
    kpiCard({
      label: '近 28 天活跃设备',
      value: w.devices_28d == null ? '—' : number.format(w.devices_28d),
      subs: ['全设备日活去重 · 含今天'],
    }),
    kpiCard({
      label: '近 7 天活跃账号',
      value: w.users_7d == null ? '—' : number.format(w.users_7d),
      subs: ['有鉴权请求的登录账号'],
    }),
    kpiCard({
      label: '近 28 天活跃账号',
      value: w.users_28d == null ? '—' : number.format(w.users_28d),
      subs: ['有鉴权请求的登录账号'],
    }),
  );
}

function renderRetentionShares(versions, platforms) {
  const body = $('#retention-share-rows');
  body.replaceChildren();
  const groups = [
    ['版本', versions || []],
    ['平台', platforms || []],
  ];
  let any = false;
  for (const [dimension, rows] of groups) {
    const sum = rows.reduce((acc, row) => acc + row.installs, 0);
    for (const row of rows) {
      any = true;
      body.append(el('tr', {},
        el('td', {}, el('span', { class: 'tag' }, dimension)),
        el('td', { class: 'mono' }, row.label),
        el('td', { class: 'numeric' }, number.format(row.installs)),
        el('td', {}, retentionRate(row.installs, sum)),
      ));
    }
  }
  $('#retention-share-empty').hidden = any;
  body.closest('.table-frame').hidden = !any;
}

function featureLabel(feature) {
  return FEATURE_LABELS[feature] || feature;
}

export function featureRate(used, active) {
  if (used == null || active == null) return '未上报';
  if (used > active) return '上报不完整';
  return active > 0 ? retentionRate(used, active) : '无活跃记录';
}

function featureUsageCell(row) {
  const used = row?.used_installs;
  const active = row?.active_installs;
  if (!active || used == null || used > active) {
    return el('span', { class: 'hint' }, featureRate(used, active));
  }
  const width = (used / active) * 100;
  const bar = el('span', { class: 'retention-meter-fill' });
  bar.style.width = `${width.toFixed(1)}%`;
  return el('div', { class: 'retention-cell' },
    el('span', { class: 'retention-meter', 'aria-hidden': 'true' }, bar),
    el('span', {}, `${featureRate(used, active)} · ${number.format(used)} / ${number.format(active)}`),
  );
}

function renderRetentionFeatures(report) {
  const body = $('#retention-feature-rows');
  body.replaceChildren();
  const byDays = new Map((report.feature_windows || []).map((window) => [window.days, window.features]));
  const mapByFeature = (rows) => new Map((rows || []).map((row) => [row.feature, row]));
  const week = mapByFeature(byDays.get(7));
  const month = mapByFeature(byDays.get(28));
  const selected = report.features || [];
  body.closest('section').hidden = !selected.some(row => row.used_installs || row.active_installs)
    && ![...week.values(), ...month.values()].some(row => row.used_installs || row.active_installs);
  for (const row of selected) {
    body.append(el('tr', {},
      el('td', {}, el('div', {}, featureLabel(row.feature)), el('div', { class: 'hint small-hint mono' }, row.feature)),
      el('td', {}, featureUsageCell(row)),
      el('td', {}, featureUsageCell(week.get(row.feature))),
      el('td', {}, featureUsageCell(month.get(row.feature))),
    ));
  }

  const featureIds = selected.map((row) => row.feature);
  const head = $('#retention-feature-daily-head');
  head.replaceChildren(
    el('th', { scope: 'col' }, '日期'),
    el('th', { scope: 'col' }, '全设备日活分母'),
    ...featureIds.map((feature) => el('th', { scope: 'col' }, featureLabel(feature))),
  );
  const dailyBody = $('#retention-feature-daily-rows');
  dailyBody.replaceChildren();
  for (const day of [...(report.feature_daily || [])].reverse()) {
    const counts = new Map((day.features || []).map((row) => [row.feature, row.used_installs]));
    dailyBody.append(el('tr', {},
      el('td', { class: 'mono nowrap' }, day.day),
      el('td', { class: 'numeric' }, number.format(day.active_installs)),
      ...featureIds.map((feature) => el('td', { class: 'numeric' },
        featureRate(counts.get(feature), day.active_installs))),
    ));
  }
}

function resetRetention() {
  retentionRequest?.abort();
  retentionRequest = null;
  $('#retention-empty').hidden = true;
  $('#retention-period').textContent = '';
  clearBanner('retention-status');
  $('#retention-report').hidden = true;
}

export { loadRetention, resetRetention };
