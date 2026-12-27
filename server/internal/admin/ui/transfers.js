import { $, api, el, number, moment, setBanner, clearBanner } from './shared.js';

const dialog = $('#transfer-dialog');
const area = $('#transfer-stats');
const refresh = $('#refresh-transfers');
const requestLabels = { sync: '同步', upload: '中转上传', download: '中转下载', confirm: '完成确认' };
const eventLabels = {
  direct_start: '直传签发', direct_upload: '直传完成', multipart_upload: '分片完成',
  fallback_upload: '上传改用中转', dedup: '免传', resume_upload: '上传续传',
  direct_download: '下载签发', fallback_download: '下载改用中转', ticket_reuse: '复用票据',
  range_download: '分段下载',
};
const decimal = new Intl.NumberFormat('zh-CN', { maximumFractionDigits: 2 });
let active = null;

function size(bytes) {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
  let unit = 0;
  while (bytes >= 1024 && unit < units.length - 1) {
    bytes /= 1024;
    unit++;
  }
  return decimal.format(bytes) + ' ' + units[unit];
}

function render(data) {
  $('#transfer-since').textContent = '启动于 ' + moment(data.since);
  const requests = [];
  for (const [key, name] of Object.entries(requestLabels)) {
    const row = data.requests[key];
    if (!row) continue;
    requests.push(el('section', { class: 'transfer-request' },
      el('h3', {}, name, el('span', { class: row.failed ? 'pending-value' : 'hint' },
        `${number.format(row.count)} 次，失败 ${number.format(row.failed)} 次`)),
      el('p', {}, `${size(row.bytes)} · 平均 ${size(row.bytes_per_second)}/s`),
      el('p', { class: 'hint' }, `P50 ${row.p50_ms} ms · P95 ${row.p95_ms} ms`)));
  }
  const events = [];
  for (const [key, name] of Object.entries(eventLabels)) {
    const event = data.events[key];
    if (!event) continue;
    events.push(el('div', {}, el('dt', {}, name), el('dd', {}, `${number.format(event.count)} 次 · ${size(event.bytes)}`)));
  }
  area.replaceChildren();
  if (requests.length) {
    area.append(el('div', {}, el('h3', {}, '请求与耗时'),
      el('p', { class: 'hint' }, '按每类最近 512 次请求计算耗时，P50 是中位数，95% 的请求耗时不超过 P95。')),
      el('div', { class: 'field-grid-2' }, requests));
  }
  if (events.length) area.append(el('h3', {}, '传输事件'), el('dl', { class: 'feedback-facts' }, events));
  if (!requests.length && !events.length) area.append(el('p', { class: 'hint' }, '本次启动以来还没有传输记录。'));
}

async function load() {
  active?.abort();
  active = new AbortController();
  const { signal } = active;
  refresh.disabled = true;
  setBanner('transfer-status', '正在读取传输统计…');
  try {
    const stats = await api('GET', '/transfer-stats', undefined, signal);
    if (signal.aborted) return;
    if (!stats.since || !stats.requests || !stats.events) throw new Error('未收到完整的传输统计。');
    render(stats);
    clearBanner('transfer-status');
  } catch (err) {
    if (signal.aborted) return;
    const retained = area.childElementCount ? '下方保留上次读取的结果。' : '';
    setBanner('transfer-status', err.message + retained, { tone: 'error' });
  } finally {
    if (!signal.aborted) refresh.disabled = false;
  }
}

export function resetTransfers() {
  active?.abort();
  active = null;
  area.replaceChildren();
  $('#transfer-since').textContent = '';
  clearBanner('transfer-status');
}

$('#open-transfers').addEventListener('click', () => {
  dialog.showModal();
  load();
});
refresh.addEventListener('click', load);
dialog.addEventListener('close', () => {
  if (!dialog.open) resetTransfers();
});
