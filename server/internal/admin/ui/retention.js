import { $, api, el, number, compactNumber, percent, kpiCard, renderBarChart, setBanner, clearBanner } from './shared.js';

const state = { retention: null };
let retentionRequest;
const DAY_MS = 86400000;

function retentionDays(from, to) {
  return Math.round((Date.parse(to + 'T00:00:00Z') - Date.parse(from + 'T00:00:00Z')) / DAY_MS);
}

const retentionRate = (part, total) => (total > 0 ? percent.format(part / total) : '—');

$('#retention-days').addEventListener('change', loadRetention);
$('#refresh-retention').addEventListener('click', loadRetention);

async function loadRetention() {
  retentionRequest?.abort();
  const current = new AbortController();
  retentionRequest = current;
  state.retention = null;
  const status = $('#retention-status');
  setBanner(status, '正在读取留存数据…');
  $('#retention-report').hidden = true;
  try {
    const report = await api('GET', '/retention?days=' + $('#retention-days').value, null, current.signal);
    if (current.signal.aborted) return;
    state.retention = report;
    renderRetention();
    clearBanner(status);
    $('#retention-report').hidden = false;
  } catch (err) {
    if (!current.signal.aborted) setBanner(status, '读取留存失败：' + err.message, { tone: 'error' });
  }
}

function renderRetention() {
  const report = state.retention;
  if (!report) return;
  const today = report.daily.length ? report.daily.at(-1).day : '';
  $('#retention-period').textContent = report.daily.length
    ? `${report.daily[0].day} 至 ${today} · ${report.timezone}`
    : report.timezone;
  const cohortStats = renderRetentionCohorts(report.cohorts, today);
  renderRetentionKpis(report.daily, cohortStats);
  renderRetentionChart(report.daily);
  renderRetentionDaily(report.daily);
}

function renderRetentionKpis(daily, stats) {
  const latest = daily.at(-1);
  $('#retention-kpis').replaceChildren(
    kpiCard({ label: '区间新增安装', value: number.format(stats.installs), subs: [`${stats.cohortCount} 个首次出现日批次`] }),
    kpiCard({
      label: '7 日加权留存',
      value: stats.weekInstalls ? retentionRate(stats.weekReturned, stats.weekInstalls) : '—',
      tone: stats.weekInstalls ? 'ok' : '',
      subs: [stats.weekInstalls ? `${number.format(stats.weekReturned)} / ${number.format(stats.weekInstalls)}（观察满 7 天）` : '暂无观察满 7 天的批次'],
    }),
    kpiCard({
      label: '28 日加权留存',
      value: stats.monthInstalls ? retentionRate(stats.monthReturned, stats.monthInstalls) : '—',
      subs: [stats.monthInstalls ? `${number.format(stats.monthReturned)} / ${number.format(stats.monthInstalls)}（观察满 28 天）` : '暂无观察满 28 天的批次'],
    }),
    kpiCard({
      label: '最新日活',
      value: latest ? `${number.format(latest.installs)} / ${number.format(latest.users)}` : '—',
      subs: [latest ? `${latest.day} · 匿名安装 / 登录账号` : '暂无日活记录'],
    }),
  );
}

function renderRetentionChart(daily) {
  const wrap = $('#retention-chart-wrap');
  if (!daily.length) {
    wrap.replaceChildren(el('p', { class: 'empty' }, '暂无每日活跃数据。'));
    return;
  }
  renderBarChart(wrap, {
    days: daily.map((d) => ({ day: d.day, installs: d.installs, users: d.users })),
    series: [
      { key: 'installs', className: 'chart-bar-chat' },
      { key: 'users', className: 'chart-bar-emb' },
    ],
    stacked: false,
    formatValue: (v) => compactNumber.format(v),
    tooltipText: (d) => `${d.day} · 匿名安装 ${number.format(d.installs)} · 登录账号 ${number.format(d.users)}`,
  });
}

function retentionMeterCell(part, total) {
  const pct = total > 0 ? Math.min(100, (part / total) * 100) : 0;
  const bar = el('span');
  bar.style.width = `${pct.toFixed(1)}%`;
  return el('div', { class: 'retention-cell' },
    el('span', { class: 'retention-meter', 'aria-hidden': 'true' }, bar),
    el('span', {}, retentionRate(part, total)),
  );
}

function renderRetentionCohorts(cohorts, today) {
  const body = $('#retention-cohort-rows');
  body.replaceChildren();
  $('#retention-cohort-empty').hidden = cohorts.length > 0;
  let installs = 0;
  let weekInstalls = 0;
  let weekReturned = 0;
  let monthInstalls = 0;
  let monthReturned = 0;
  let pending = false;

  for (const cohort of cohorts) {
    installs += cohort.installs;
    const age = retentionDays(cohort.first_day, today);
    const weekClosed = age >= 7;
    const monthClosed = age >= 28;
    if (weekClosed) {
      weekInstalls += cohort.installs;
      weekReturned += cohort.returned_7d;
    }
    if (monthClosed) {
      monthInstalls += cohort.installs;
      monthReturned += cohort.returned_28d;
    }
    if (!monthClosed) pending = true;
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
  if (cohorts.length) parts.push(`${number.format(installs)} 台新安装`);
  if (weekInstalls) parts.push(`7 日留存 ${retentionRate(weekReturned, weekInstalls)}`);
  if (monthInstalls) parts.push(`28 日留存 ${retentionRate(monthReturned, monthInstalls)}`);
  $('#retention-summary').textContent = parts.length
    ? parts.join(' · ') + (pending ? '（只汇总观察期已满的批次）' : '')
    : '';

  return { cohortCount: cohorts.length, installs, weekInstalls, weekReturned, monthInstalls, monthReturned };
}

function renderRetentionDaily(daily) {
  const body = $('#retention-daily-rows');
  body.replaceChildren();
  for (const day of [...daily].reverse()) {
    body.append(el('tr', {},
      el('td', { class: 'mono nowrap' }, day.day),
      el('td', { class: 'numeric' }, number.format(day.installs)),
      el('td', { class: 'numeric' }, number.format(day.users)),
    ));
  }
}

function resetRetention() {
  retentionRequest?.abort();
  state.retention = null;
}

export { loadRetention, resetRetention };
