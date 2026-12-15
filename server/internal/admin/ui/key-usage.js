import { $, api, el, svgEl, number, percent, moment, formatCostYuan, copyChip, openTab, setBanner, clearBanner, syncSearchField } from './shared.js';

let request;
let userID = '';
let selectedDay = '';
let report;
let sortState = { key: 'chat', dir: -1 };

function openKeyUsage(id) {
  userID = id;
  $('#key-usage-user').value = id;
  syncSearchField($('#key-usage-user'));
  selectedDay = '';
  loadKeyUsage();
}

function resetKeyUsage() {
  request?.abort();
  report = null;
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
  setBanner(status, '正在读取密钥用量…');
  $('#key-usage-report').hidden = true;
  $('#clear-key-usage-user').hidden = !userID;

  const params = new URLSearchParams({ days: $('#key-usage-days').value });
  if (userID) params.set('user_id', userID);
  try {
    const result = await api('GET', '/key-usage?' + params, null, current.signal);
    if (current.signal.aborted) return;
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
    'aria-label': '每日用量趋势',
  });
  dates.forEach((day, idx) => {
    const obs = key.daily[day];
    const cost = obs ? obs.chat.cost_micro_yuan + obs.embedding.cost_micro_yuan : 0;
    const barH = cost ? Math.max(3, Math.round((cost / peak) * (h - 2))) : 2;
    const rect = svgEl('rect', {
      x: idx * (barW + gap),
      y: h - barH,
      width: barW,
      height: barH,
      rx: 1,
      class: cost ? 'chart-bar-chat' : 'chart-grid-line',
    });
    const title = svgEl('title');
    title.textContent = `${day}：${number.format(cost)} 微元（${formatCostYuan(cost)}）`;
    rect.append(title);
    svg.append(rect);
  });
  return svg;
}

function keyUsageRow(key, usage, dates, peak, perPoint) {
  const tokenRow = !key.key_id;
  const name = tokenRow ? '访问令牌' : key.key_present ? key.name || '未命名密钥' : '已清理的密钥';
  const statusBadge = tokenRow
    ? el('span', { class: 'tag outline' }, '登录会话')
    : !key.key_present
      ? el('span', { class: 'tag' }, '已清理')
      : key.revoked
        ? el('span', { class: 'badge warn' }, '已撤销')
        : el('span', { class: 'badge ok' }, '在用');
  const sub = tokenRow ? '客户端直接调用' : key.prefix || key.key_id;
  const totalCost = usage.chat.cost_micro_yuan + usage.embedding.cost_micro_yuan;
  const points = perPoint > 0 ? '≈' + number.format(Math.ceil(totalCost / perPoint)) : '—';
  const shortID = key.user_id.length <= 12 ? key.user_id : key.user_id.slice(0, 8) + '…';
  const cacheText = usage.chat.input_tokens > 0
    ? `命中 ${percent.format(usage.chat.cached_tokens / usage.chat.input_tokens)}`
    : '';
  const attempts = usage.chat.attempts + usage.embedding.attempts;
  const failures = usage.chat.failures + usage.embedding.failures;
  const reserved = usage.chat.reserved_micro_yuan + usage.embedding.reserved_micro_yuan;

  return el('tr', {},
    el('td', {}, el('span', { class: 'mono' }, name), el('div', { class: 'sub mono' }, sub)),
    el('td', {},
      el('div', { class: 'inline-copy' },
        el('button', {
          type: 'button',
          class: 'link mono',
          title: key.user_id,
          'aria-label': `在账号管理中查找 ${key.user_id}`,
          onclick: () => openTab('accounts', key.user_id),
        }, shortID),
        copyChip(key.user_id, ''),
      ),
    ),
    el('td', { class: 'numeric' },
      number.format(usage.chat.cost_micro_yuan),
      el('div', { class: 'sub' }, formatCostYuan(usage.chat.cost_micro_yuan) + (cacheText ? ` · ${cacheText}` : '')),
    ),
    el('td', { class: 'numeric' }, points),
    el('td', { class: 'numeric' },
      number.format(usage.embedding.cost_micro_yuan),
      el('div', { class: 'sub' }, formatCostYuan(usage.embedding.cost_micro_yuan)),
    ),
    el('td', { class: 'numeric' }, number.format(attempts)),
    el('td', { class: 'numeric' },
      failures > 0 ? el('span', { class: 'badge bad' }, number.format(failures)) : '0',
    ),
    el('td', { class: 'numeric' }, number.format(reserved)),
    el('td', { class: 'numeric' }, keySparkline(key, dates, peak)),
    el('td', { class: 'nowrap' }, key.last_used_at ? moment(key.last_used_at) : '—'),
    el('td', {}, statusBadge),
  );
}

function keySortVal(usage, key) {
  switch (key) {
    case 'embedding': return usage.embedding.cost_micro_yuan;
    case 'attempts': return usage.chat.attempts + usage.embedding.attempts;
    case 'failures': return usage.chat.failures + usage.embedding.failures;
    default: return usage.chat.cost_micro_yuan;
  }
}

function renderKeyUsage() {
  if (!report) return;
  const perPoint = report.micro_yuan_per_point;
  const dates = reportDates();
  const peak = report.keys.reduce((max, key) => Object.values(key.daily)
    .reduce((value, day) => Math.max(value, day.chat.cost_micro_yuan + day.embedding.cost_micro_yuan), max), 1);

  const rows = [];
  let chat = 0;
  let embedding = 0;
  let reserved = 0;
  let attempts = 0;
  let failures = 0;
  for (const key of report.keys) {
    const usage = selectedDay ? key.daily[selectedDay] : key;
    if (!usage) continue;
    chat += usage.chat.cost_micro_yuan;
    embedding += usage.embedding.cost_micro_yuan;
    reserved += usage.chat.reserved_micro_yuan + usage.embedding.reserved_micro_yuan;
    attempts += usage.chat.attempts + usage.embedding.attempts;
    failures += usage.chat.failures + usage.embedding.failures;
    rows.push({ key, usage });
  }

  document.querySelectorAll('[data-key-sort]').forEach((btn) => {
    const active = btn.dataset.keySort === sortState.key;
    btn.classList.toggle('is-active', active);
    btn.textContent = btn.textContent.replace(/[↑↓]$/, '').trim() + (active ? (sortState.dir > 0 ? ' ↑' : ' ↓') : '');
  });

  rows.sort((a, b) =>
    sortState.dir * (keySortVal(a.usage, sortState.key) - keySortVal(b.usage, sortState.key)) ||
    b.usage.chat.cost_micro_yuan - a.usage.chat.cost_micro_yuan ||
    a.key.user_id.localeCompare(b.key.user_id) ||
    a.key.key_id.localeCompare(b.key.key_id),
  );

  const body = $('#key-usage-rows');
  body.replaceChildren();
  if (rows.length) {
    const fragment = document.createDocumentFragment();
    for (const { key, usage } of rows) fragment.append(keyUsageRow(key, usage, dates, peak, perPoint));
    body.append(fragment);
  } else {
    body.append(el('tr', {}, el('td', { class: 'empty', colspan: 11 }, '所选范围内没有调用记录。')));
  }

  $('#key-usage-chat').textContent = number.format(chat);
  $('#key-usage-embedding').textContent = number.format(embedding);
  $('#key-usage-attempts').textContent = number.format(attempts);
  $('#key-usage-ratio').textContent = `${formatCostYuan(chat)} · ` +
    (perPoint > 0 ? `每积分 ${number.format(perPoint)} 微元` : '未配置积分比例');
  $('#key-usage-reserved').textContent = `${formatCostYuan(embedding)} · 共 ${number.format(reserved)} 微元在途`;
  $('#key-usage-failures').textContent = `${number.format(failures)} 次未成功`;
}

document.querySelectorAll('[data-key-sort]').forEach((btn) => {
  btn.addEventListener('click', () => {
    const key = btn.dataset.keySort;
    if (sortState.key === key) sortState.dir = -sortState.dir;
    else sortState = { key, dir: -1 };
    renderKeyUsage();
  });
});

$('#key-usage-filter').addEventListener('submit', (event) => {
  event.preventDefault();
  userID = $('#key-usage-user').value.trim();
  loadKeyUsage();
});
$('#clear-key-usage-user').addEventListener('click', () => {
  userID = '';
  $('#key-usage-user').value = '';
  syncSearchField($('#key-usage-user'));
  $('#key-usage-user').focus();
  loadKeyUsage();
});
$('#refresh-key-usage').addEventListener('click', loadKeyUsage);
$('#key-usage-days').addEventListener('change', loadKeyUsage);
$('#key-usage-day').addEventListener('change', (event) => {
  selectedDay = event.target.value;
  renderKeyUsage();
});

export { loadKeyUsage, resetKeyUsage, openKeyUsage };
