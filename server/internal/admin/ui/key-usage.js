import { $, api, el, svgEl, number, percent, moment, kpiCard, copyChip, openTab, setBanner, clearBanner, syncSearchField } from './shared.js';

const points = new Intl.NumberFormat('zh-CN', { maximumFractionDigits: 4 });
export const usagePoints = (units, perPoint) => perPoint > 0 ? points.format(units / perPoint) : '—';
const asPoints = units => usagePoints(units, report.micro_yuan_per_point);
let request;
let userID = '';
let selectedDay = '';
let report;
let descending = true;

function openKeyUsage(id) {
  userID = id;
  $('#key-usage-user').value = id;
  syncSearchField($('#key-usage-user'));
  selectedDay = '';
  loadKeyUsage();
}

function resetKeyUsage() {
  request?.abort();
  request = null;
  report = null;
  $('#key-usage-report').hidden = true;
  for (const name of ['period', 'rows', 'day', 'kpis', 'summary']) {
    $('#key-usage-' + name).replaceChildren();
  }
  clearBanner('key-usage-status');
  userID = '';
  selectedDay = '';
  $('#key-usage-user').value = '';
  syncSearchField($('#key-usage-user'));
}

async function loadKeyUsage() {
  request?.abort();
  const current = new AbortController();
  request = current;
  report = null;
  const status = $('#key-usage-status');
  $('#key-usage-period').textContent = '';
  setBanner(status, '正在读取密钥用量…');
  $('#key-usage-report').hidden = true;

  const params = new URLSearchParams({ days: $('#key-usage-days').value });
  if (userID) params.set('user_id', userID);
  try {
    const result = await api('GET', '/key-usage?' + params, null, current.signal);
    if (current.signal.aborted) return;
    if (!Array.isArray(result.keys) || !(result.micro_yuan_per_point > 0)) throw new Error('未收到完整的用量和换算单位。');
    report = result;
    $('#key-usage-period').textContent = `${report.from_day} 至 ${report.to_day} · ${report.timezone}`;
    populateDates();
    renderKeyUsage();
    $('#key-usage-report').hidden = false;
    clearBanner(status);
  } catch (err) {
    if (!current.signal.aborted) setBanner(status, '读取密钥用量失败：' + err.message, { tone: 'error' });
  }
}

function reportDates() {
  const dates = [];
  const date = new Date(report.from_day);
  const last = new Date(report.to_day);
  for (; date <= last; date.setUTCDate(date.getUTCDate() + 1)) {
    dates.push(date.toISOString().slice(0, 10));
  }
  return dates;
}

function populateDates() {
  const dates = reportDates();
  if (!dates.includes(selectedDay)) selectedDay = '';
  const field = $('#key-usage-day');
  field.replaceChildren(
    el('option', { value: '' }, '整个区间'),
    ...dates.map((day) => el('option', { value: day }, day)),
  );
  field.value = selectedDay;
}

function keySparkline(key, dates, peak) {
  const barW = 4;
  const gap = 2;
  const w = Math.max(24, dates.length * (barW + gap) - gap);
  const h = 20;
  const svg = svgEl('svg', {
    class: 'key-spark-svg',
    width: w,
    height: h,
    viewBox: `0 0 ${w} ${h}`,
    role: 'img',
    'aria-label': `区间趋势，从 ${dates[0]} 到 ${dates.at(-1)}`,
  });
  dates.forEach((day, idx) => {
    const obs = key.daily[day];
    const cost = obs ? totals(obs).total : 0;
    const barH = cost ? Math.max(3, Math.round((cost / peak) * (h - 2))) : 2;
    const rect = svgEl('rect', {
      x: idx * (barW + gap),
      y: h - barH,
      width: barW,
      height: barH,
      rx: 1,
      class: day === selectedDay ? 'spark-selected' : cost ? 'chart-bar-chat' : 'chart-grid-line',
    });
    const title = svgEl('title');
    title.textContent = `${day}：${asPoints(cost)} 分`;
    rect.append(title);
    svg.append(rect);
  });
  return svg;
}

function totals({ chat, embedding }) {
  return {
    total: chat.cost_micro_yuan + embedding.cost_micro_yuan,
    chat: chat.cost_micro_yuan,
    embedding: embedding.cost_micro_yuan,
    reserved: chat.reserved_micro_yuan + embedding.reserved_micro_yuan,
    attempts: chat.attempts + embedding.attempts,
    failures: chat.failures + embedding.failures,
  };
}

export function usageSummary(keys, day, sort, descending) {
  const rows = [];
  const summary = { total: 0, chat: 0, embedding: 0, attempts: 0, failures: 0, reserved: 0 };
  let peak = 1;
  for (const key of keys) {
    const usage = day ? key.daily[day] : key;
    if (!usage) continue;
    const counts = totals(usage);
    for (const field in summary) summary[field] += counts[field];
    for (const values of Object.values(key.daily)) peak = Math.max(peak, totals(values).total);
    rows.push({ key, counts, chat: usage.chat });
  }
  rows.sort((a, b) =>
    (descending ? -1 : 1) * (a.counts[sort] - b.counts[sort]) ||
    b.counts.total - a.counts.total ||
    a.key.user_id.localeCompare(b.key.user_id) ||
    a.key.key_id.localeCompare(b.key.key_id));
  return { rows, summary, peak };
}

function keyUsageRow({ key, counts, chat }, dates, peak) {
  const tokenRow = !key.key_id;
  const name = tokenRow ? '访问令牌' : key.key_present ? key.name || '未命名密钥' : '已清理的密钥';
  const badge = tokenRow ? el('span', { class: 'tag outline' }, '登录会话')
    : !key.key_present ? null : key.revoked
      ? el('span', { class: 'badge warn' }, '已撤销')
      : el('span', { class: 'badge ok' }, '在用');
  const shortID = key.user_id.length <= 12 ? key.user_id : key.user_id.slice(0, 8) + '…';
  const cell = (label, ...children) => el('td', { class: 'numeric', 'data-label': label }, ...children);
  const cache = chat.input_tokens > 0 ?
    el('div', { class: 'sub' }, `命中 ${percent.format(chat.cached_tokens / chat.input_tokens)}`) : null;
  return el('tr', {},
    el('td', { class: 'key-identity' },
      el('div', { class: 'inline-copy' }, el('strong', {}, name), badge),
      !tokenRow && el('div', { class: 'sub mono' }, key.prefix || key.key_id),
      el('div', { class: 'inline-copy' },
        el('button', {
          type: 'button', class: 'link mono', title: key.user_id,
          'aria-label': `在账号管理中查找 ${key.user_id}`,
          onclick: () => openTab('accounts', key.user_id),
        }, shortID),
        copyChip(key.user_id, ''),
      )),
    cell('合计积分', el('strong', {}, asPoints(counts.total))),
    cell('聊天积分', asPoints(counts.chat), cache),
    cell('嵌入积分', asPoints(counts.embedding)),
    cell('在途积分', asPoints(counts.reserved)),
    cell('未成功 / 尝试', el('span', { class: counts.failures ? 'badge bad' : '' },
      number.format(counts.failures)), ' / ' + number.format(counts.attempts)),
    el('td', { class: 'key-trend', 'data-label': '区间趋势' },
      dates.length === 1 && !key.last_used_at && '—',
      dates.length > 1 && keySparkline(key, dates, peak),
      key.last_used_at && el('div', { class: 'sub' }, '最近使用 ' + moment(key.last_used_at))),
  );
}

function renderKeyUsage() {
  if (!report) return;
  const dates = reportDates();
  const { rows, summary, peak } = usageSummary(report.keys, selectedDay, $('#key-usage-sort').value, descending);
  const show = rows.length > 0;
  const info = $('#key-usage-summary');
  const who = userID ? `账号 ${userID} · ` : '';
  const when = selectedDay ? selectedDay + ' · ' : '';
  info.textContent = who + when + (show ? `共 ${number.format(rows.length)} 条用量记录` : '没有聊天或嵌入用量记录。');
  $('#key-usage-detail').hidden = !show;
  $('#key-usage-kpis').hidden = !show;
  $('#key-usage-report .key-order').hidden = rows.length < 2;
  $('#key-usage-rows').replaceChildren(...rows.map(row => keyUsageRow(row, dates, peak)));
  const kpis = $('#key-usage-kpis');
  if (!show) {
    kpis.replaceChildren();
    return;
  }
  kpis.replaceChildren(
    kpiCard({ label: '合计积分', value: asPoints(summary.total), subs: ['含免费与购买用量'] }),
    kpiCard({ label: '聊天积分', value: asPoints(summary.chat) }),
    kpiCard({ label: '嵌入积分', value: asPoints(summary.embedding) }),
    kpiCard({ label: '在途积分', value: asPoints(summary.reserved), subs: ['尚未结算'] }),
  );
  info.textContent += `，尝试 ${number.format(summary.attempts)} 次，其中 ${number.format(summary.failures)} 次未成功。`;
}

$('#key-usage-sort').addEventListener('change', renderKeyUsage);
$('#key-usage-direction').addEventListener('click', event => {
  descending = !descending;
  event.currentTarget.textContent = descending ? '从高到低' : '从低到高';
  renderKeyUsage();
});

function applyUser() {
  const value = $('#key-usage-user').value.trim();
  if (value !== userID) selectedDay = '';
  userID = value;
  return loadKeyUsage();
}

$('#key-usage-filter').addEventListener('submit', event => {
  event.preventDefault();
  applyUser();
});
$('#key-usage-user').addEventListener('input', event => {
  if (!event.target.value && userID) applyUser();
});
$('#refresh-key-usage').addEventListener('click', applyUser);
$('#key-usage-days').addEventListener('change', () => {
  selectedDay = '';
  applyUser();
});
$('#key-usage-day').addEventListener('change', event => {
  selectedDay = event.target.value;
  renderKeyUsage();
});

export { loadKeyUsage, resetKeyUsage, openKeyUsage };
