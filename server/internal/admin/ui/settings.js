import { $, api, askConfirm, clearBanner, setBanner } from './shared.js';

const field = $('#register-domains');
const summary = $('#settings-summary');
const save = $('#save-settings');
const refresh = $('#refresh-settings');
let saved = null;
let request = null;

function syncControls() {
  refresh.disabled = !!request;
  field.disabled = !!request || saved === null;
  save.disabled = field.disabled || field.value === saved;
}

export function settingsDirty() {
  return (saved !== null && field.value !== saved) || serviceDirty() > 0;
}

export function resetSettings() {
  transfers?.abort();
  transfers = null;
  $('#transfer-stats').replaceChildren();
  resetService();
  request?.abort();
  request = null;
  saved = null;
  field.value = '';
  summary.textContent = '';
  clearBanner('settings-status');
  syncControls();
}

async function updateSettings(domains) {
  if (request) return;
  request = new AbortController();
  const { signal } = request;
  syncControls();
  setBanner('settings-status', domains ? '正在保存…' : '正在读取…');
  try {
    const result = domains
      ? await api('PUT', '/settings', { register_email_domains: domains }, signal)
      : await api('GET', '/settings', undefined, signal);
    if (signal.aborted) return;
    const list = result?.register_email_domains;
    if (!Array.isArray(list)) throw new Error('未收到有效的域名清单，请刷新核对。');
    saved = list.length ? list.join('\n') : '*';
    field.value = saved;
    summary.textContent = list.length ? `当前允许 ${list.length} 个域名注册` : '当前允许所有邮箱注册';
    if (domains) setBanner('settings-status', '设置已保存并生效。');
    else clearBanner('settings-status');
  } catch (err) {
    if (!signal.aborted) setBanner('settings-status', err.message, { tone: 'error' });
  } finally {
    if (!signal.aborted) {
      request = null;
      syncControls();
    }
  }
}

let transfers = null;
const requestLabels = { sync: '同步', upload: '中转上传', download: '中转下载', confirm: '完成确认' };
const eventLabels = {
  direct_start: '直传签发', direct_upload: '直传完成', multipart_upload: '分片完成',
  fallback_upload: '上传改用中转', dedup: '免传', resume_upload: '上传续传',
  direct_download: '下载签发', fallback_download: '下载改用中转', ticket_reuse: '复用票据',
  range_download: '分段下载',
};
const mib = n => (n / 1048576).toFixed(2);

async function loadTransferStats() {
  transfers?.abort();
  transfers = new AbortController();
  const { signal } = transfers;
  const area = $('#transfer-stats');
  try {
    const data = await api('GET', '/transfer-stats', undefined, signal);
    if (signal.aborted) return;
    const start = new Date(data.since).toLocaleString();
    area.replaceChildren(element('p', `自 ${start} 服务启动起累计。耗时取每类最近 512 次请求，直连签发量不代表实际网络流量。`, 'hint'));
    for (const [key, name] of Object.entries(requestLabels)) {
      const r = data.requests[key];
      if (r) area.append(element('p', `${name} · ${r.count} 次，失败 ${r.failed} 次，${mib(r.bytes)} MiB，平均 ${mib(r.bytes_per_second)} MiB/s，P50 / P95 为 ${r.p50_ms} / ${r.p95_ms} ms`));
    }
    const events = Object.entries(eventLabels).map(([key, name]) => {
      const e = data.events[key];
      return e ? `${name} ${e.count} 次（${mib(e.bytes)} MiB）` : '';
    }).filter(Boolean);
    if (events.length) area.append(element('p', events.join('，')));
    else if (!Object.keys(data.requests).length) area.append(element('p', '暂无传输记录'));
  } catch {
    if (!signal.aborted) area.textContent = '未能读取传输统计，请稍后刷新。';
  }
}

$('#refresh-transfers').addEventListener('click', loadTransferStats);

export function loadSettings() {
  loadTransferStats();
  if (!serviceDirty()) updateService();
  if (saved === null || field.value === saved) return updateSettings();
}

refresh.addEventListener('click', async () => {
  if (saved !== null && field.value !== saved && !await askConfirm({
    title: '放弃未保存的修改？', message: '刷新将重新读取当前生效的域名清单。', ok: '刷新',
  })) return;
  await updateSettings();
});

field.addEventListener('input', () => {
  clearBanner('settings-status');
  syncControls();
});

$('#settings-form').addEventListener('submit', async (event) => {
  event.preventDefault();
  if (save.disabled) return;
  const domains = field.value.split(/[,，\n]/).map(item => item.trim()).filter(Boolean);
  if (!domains.length || (domains.includes('*') && domains.length > 1)) {
    setBanner('settings-status', '请填写允许注册的域名，或单独填写 * 开放注册。', { tone: 'error' });
    field.focus();
    return;
  }
  if (domains[0] === '*' && !await askConfirm({
    title: '向所有邮箱开放注册？',
    message: '保存后，任何邮箱都可以接收注册验证码并注册新账号。',
    ok: '开放注册', danger: true,
  })) return;
  await updateSettings(domains);
});

const groups = $('#service-groups');
const search = $('#service-search');
const serviceSave = $('#service-save');
const reload = $('#service-reload');
const modes = { live: '立即生效', restart: '重启生效', deployment: '部署配置 · 只读' };
let serviceRequest = null;
let sections = [];

function resetService() {
  serviceRequest?.abort();
  serviceRequest = null;
  sections = [];
  groups.replaceChildren();
  search.value = '';
  clearBanner('service-status');
  syncService();
}

function element(tag, text, className) {
  const node = document.createElement(tag);
  if (text) node.textContent = text;
  if (className) node.className = className;
  return node;
}

function makeField(field) {
  const row = element('div', '', 'form-section');
  const label = element('label', field.label);
  const name = 'ZHIXIN_' + field.key;
  row.append(label, element('span', name, 'hint'));
  const secret = field.kind === 'secret';
  const options = field.kind === 'provider'
    ? [['', '关闭'], ['paddleocr', 'PaddleOCR 官方服务'], ['http', '自托管 HTTP 适配器']]
    : field.kind === 'switch' ? [['1', '开启'], ['0', '关闭']] : null;
  const input = element(options ? 'select' : 'input');
  input.id = 'service-' + field.key;
  label.htmlFor = input.id;
  if (options) {
    for (const [value, title] of options) input.add(new Option(title, value));
  } else {
    input.type = secret ? 'password' : 'text';
    input.spellcheck = false;
    input.autocomplete = secret ? 'new-password' : 'off';
    if (field.kind === 'duration') input.placeholder = '例如 30s、2m、1h';
  }
  const clear = element('input');
  clear.type = 'checkbox';
  row.append(input);
  if (secret) {
    input.placeholder = field.value + '，留空保留';
    const toggle = element('label', '', 'check');
    toggle.append(clear, '清除已保存的凭据');
    row.append(toggle);
  } else {
    input.value = field.value;
  }
  if (field.mode === 'deployment') input.disabled = true;
  if (field.active !== field.value) {
    row.append(element('span', '当前生效 ' + field.active + ' · 待重启', 'hint pending-value'));
  } else if (field.overridden) {
    row.append(element('span', '使用后台设置', 'hint'));
  }
  return { field, row, input, clear, secret };
}

function renderService(fields) {
  const opened = new Set(sections.filter(s => s.card.open).map(s => s.group));
  groups.replaceChildren();
  sections = [];
  for (const group of new Set(fields.map(f => f.group))) {
    const list = fields.filter(f => f.group === group);
    const mode = list[0].mode;
    const card = element('details', '', 'surface-card');
    card.open = mode === 'live' || opened.has(group);
    const title = element('summary', group + ' · ' + list.length);
    const pending = list.filter(f => f.value !== f.active).length;
    title.append(element('span', pending ? pending + ' 项待重启' : modes[mode], pending ? 'hint pending-value' : 'hint'));
    card.append(title);
    if (mode === 'live') {
      card.append(element('p', '切换服务会清除原服务的凭据。更换适配器地址时请重新填写密钥。超时范围为 1s 至 1h，每页单价为 0 至 1 亿微元。', 'hint'));
    } else if (mode === 'restart') {
      card.append(element('p', '时长请带单位，例如 30s、2m、1h。保存后需重启服务。', 'hint'));
    }
    const grid = element('div', '', 'field-grid-2');
    const controls = list.map(makeField);
    grid.append(...controls.map(c => c.row));
    card.append(grid);
    const reset = element('input');
    reset.type = 'checkbox';
    if (list.some(f => f.overridden)) {
      const label = element('label', '', 'check');
      label.append(reset, '整组恢复为部署值');
      card.append(label);
    }
    sections.push({ card, group, controls, reset, mode });
    groups.append(card);
  }
  syncService();
}

function serviceChanges() {
  const values = {};
  const reset = [];
  for (const section of sections) {
    if (section.mode === 'deployment') continue;
    for (const { field, input, clear, secret, row } of section.controls) {
      if (section.reset.checked) {
        reset.push(field.key);
      } else if (!row.hidden) {
        if (secret && clear.checked) values[field.key] = '';
        else if (input.value !== (secret ? '' : field.value)) values[field.key] = input.value;
      }
    }
  }
  return { values, reset };
}

function serviceDirty() {
  const { values, reset } = serviceChanges();
  return reset.length + Object.keys(values).length;
}

function syncService() {
  const query = search.value.trim().toLowerCase();
  let count = 0;
  let pending = 0;
  for (const { card, group, controls, reset, mode } of sections) {
    const provider = controls.find(c => c.field.kind === 'provider')?.input.value;
    reset.disabled = !!serviceRequest;
    card.hidden = !controls.some(({ field }) =>
      (group + field.label + 'ZHIXIN_' + field.key).toLowerCase().includes(query));
    if (!card.hidden && query) card.open = true;
    for (const { field, row, input, clear } of controls) {
      row.hidden = (['PDF_PARSER_URL', 'PDF_PARSER_KEY'].includes(field.key) && provider !== 'http')
        || (field.key === 'PADDLEOCR_ACCESS_TOKEN' && provider !== 'paddleocr');
      clear.disabled = !!serviceRequest || reset.checked;
      input.disabled = mode === 'deployment' || clear.disabled || clear.checked;
      const match = mode === 'live' || (group + field.label + 'ZHIXIN_' + field.key).toLowerCase().includes(query);
      row.classList.toggle('search-hidden', !match);
      if (!card.hidden && !row.hidden && match) count++;
      if (field.active !== field.value) pending++;
    }
  }
  $('#settings-form').hidden = !'注册邮箱域名zhixin_register_email_domains'.includes(query);
  const dirty = serviceDirty();
  $('#service-count').textContent = '显示 ' + count + ' 项 · 待重启 ' + pending + ' 项 · 未保存 ' + dirty + ' 项';
  serviceSave.disabled = !!serviceRequest || !dirty;
  reload.disabled = !!serviceRequest;
}

async function updateService(changes) {
  if (serviceRequest) return;
  serviceRequest = new AbortController();
  const { signal } = serviceRequest;
  syncService();
  setBanner('service-status', changes ? '正在保存…' : '正在读取…');
  try {
    const fields = await api(changes ? 'PUT' : 'GET', '/settings/service', changes, signal);
    if (signal.aborted) return;
    if (!Array.isArray(fields) || !fields.length) throw new Error('未收到服务配置。');
    renderService(fields);
    if (changes) setBanner('service-status', '服务配置已保存。' + (fields.some(f => f.active !== f.value) ? '部分设置需重启服务后生效。' : ''));
    else clearBanner('service-status');
  } catch (err) {
    if (!signal.aborted) setBanner('service-status', err.message, { tone: 'error' });
  } finally {
    if (!signal.aborted) {
      serviceRequest = null;
      syncService();
    }
  }
}

$('#service-form').addEventListener('input', syncService);
search.addEventListener('input', () => {
  $('#service-form').scrollIntoView({ block: 'start' });
});
reload.addEventListener('click', async () => {
  if (serviceDirty() && !await askConfirm({ title: '放弃未保存的服务配置？', message: '将重新读取所有服务参数。', ok: '重新读取' })) return;
  await updateService();
});
$('#service-form').addEventListener('submit', async event => {
  event.preventDefault();
  if (serviceSave.disabled) return;
  const changes = serviceChanges();
  const labels = sections.flatMap(s => s.reset.checked ? [s.group + '（恢复部署值）']
    : s.controls.filter(c => Object.hasOwn(changes.values, c.field.key)).map(c => c.field.label));
  if (!await askConfirm({ title: '保存服务配置？', message: labels.join('、') + '。OCR 立即生效，其他参数需重启。', ok: '保存' })) return;
  await updateService(changes);
});
