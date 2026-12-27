import {
  $, apiResult, askConfirm, clearBanner, el, setBanner, syncSearchField, syncSegmented,
} from './shared.js';
import { resetTransfers } from './transfers.js';

const field = $('#register-domains');
const summary = $('#settings-summary');
const save = $('#save-settings');
const refresh = $('#refresh-settings');
const domainsGroup = $('#domains-group');
const groups = $('#service-groups');
const search = $('#service-search');
const filter = $('#service-filter');
const serviceSave = $('#service-save');
const reload = $('#service-reload');
const modes = { live: '立即生效', restart: '重启生效', deployment: '仅供核对' };
let saved = null;
let domainVersion = null;
let serviceVersion = null;
let request = null;
let serviceRequest = null;
let sections = [];
let beforeFilter = null;

function domainsDirty() {
  return saved !== null && field.value !== saved;
}

export function settingsDirty() {
  return domainsDirty() || sections.some(sectionDirty);
}

export function resetSettings() {
  request?.abort();
  serviceRequest?.abort();
  request = serviceRequest = null;
  saved = domainVersion = serviceVersion = beforeFilter = null;
  sections = [];
  groups.replaceChildren();
  domainsGroup.open = false;
  field.value = '';
  summary.textContent = '';
  clearBanner('settings-status');
  clearBanner('service-status');
  resetTransfers();
  clearFilter();
}

export function loadSettings() {
  if (!sections.some(sectionDirty)) updateService();
  if (!domainsDirty()) return updateSettings();
}

function syncDomains() {
  refresh.disabled = !!request;
  field.disabled = !!request || saved === null;
  save.disabled = field.disabled || !domainsDirty();
  const badge = $('#domains-state');
  badge.textContent = domainsDirty() ? '未保存' : '立即生效';
  badge.classList.toggle('changed', domainsDirty());
}

async function updateSettings(domains) {
  if (request) return;
  request = new AbortController();
  const { signal } = request;
  syncDomains();
  setBanner('settings-status', domains ? '正在保存…' : '正在读取…');
  try {
    const { data, etag } = domains
      ? await apiResult('PUT', '/settings', { register_email_domains: domains }, signal, domainVersion)
      : await apiResult('GET', '/settings', undefined, signal);
    if (signal.aborted) return;
    const list = data?.register_email_domains;
    if (!etag || !Array.isArray(list)) throw new Error('未收到有效的域名清单，请刷新核对。');
    domainVersion = etag;
    saved = list.length ? list.join('\n') : '*';
    field.value = saved;
    summary.textContent = list.length ? `允许 ${list.length} 个域名注册` : '允许所有邮箱注册';
    if (domains) setBanner('settings-status', '注册域名已保存并生效。');
    else clearBanner('settings-status');
  } catch (err) {
    if (signal.aborted) return;
    summary.textContent = '未能核对当前域名';
    setBanner('settings-status', err.message, { tone: 'error' });
  } finally {
    if (!signal.aborted) {
      request = null;
      syncService();
    }
  }
}

refresh.addEventListener('click', async () => {
  if (domainsDirty() && !await askConfirm({
    title: '放弃未保存的域名修改？', message: '刷新将重新读取当前生效的域名清单。', ok: '刷新',
  })) return;
  await updateSettings();
});

field.addEventListener('input', () => {
  clearBanner('settings-status');
  syncService();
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

function makeField(field) {
  const name = 'ZHIXIN_' + field.key;
  const id = 'service-' + field.key;
  const secret = field.kind === 'secret';
  const label = el('label', { for: id }, field.label);
  const row = el('div', { class: 'form-section' }, label, el('span', { class: 'hint setting-key' }, name));
  const options = field.kind === 'provider'
    ? [['', '关闭'], ['paddleocr', 'PaddleOCR 官方服务'], ['http', '自托管 HTTP 适配器']]
    : field.kind === 'switch' ? [['1', '开启'], ['0', '关闭']] : null;
  const input = options ? el('select', { id }, options.map(([value, title]) => el('option', { value }, title)))
    : el('input', {
      id, type: secret ? 'password' : 'text', spellcheck: 'false',
      autocomplete: secret ? 'new-password' : 'off', maxlength: 4096,
      placeholder: secret ? field.value + '，留空保留' : field.kind === 'duration' ? '例如 30s、2m、1h' : null,
    });
  const clear = el('input', { type: 'checkbox' });
  if (field.mode === 'deployment') {
    label.removeAttribute('for');
    row.append(el('span', { class: 'setting-readonly' }, field.value || '未设置'));
  } else {
    row.append(input);
  }
  if (secret) {
    if (field.value === '已配置') row.append(el('label', { class: 'check' }, clear, '清除已保存的凭据'));
  } else {
    input.value = field.value;
  }
  if (field.pending_restart) {
    row.append(el('span', { class: 'hint pending-value' },
      secret ? (field.active === field.value ? '凭据已更换，重启后生效' : `当前${field.active}，重启后${field.value}`)
        : `当前使用 ${field.active || '默认值'}，重启后切换`));
  } else if (field.overridden) {
    row.append(el('span', { class: 'hint' }, '使用后台设置'));
  }
  return { field, row, input, clear, secret, keywords: (field.label + ' ' + name).toLowerCase() };
}

function renderService(fields) {
  const opened = new Set(sections.filter(s => s.card.open).map(s => s.group));
  const byGroup = Map.groupBy(fields, field => field.group);
  sections = Array.from(byGroup, ([group, list]) => {
    const mode = list[0].mode;
    const badge = el('span', { class: 'setting-mode' });
    const count = el('span', { class: 'hint' });
    const title = el('summary', {}, el('span', {}, group), count, badge);
    const card = el('details', { class: 'surface-card setting-group', open: opened.has(group) }, title);
    const controls = list.map(makeField);
    if (mode === 'live') {
      card.append(el('p', { class: 'hint' }, '切换解析服务将清除原服务的凭据。更换适配器地址时请重新填写密钥。超时可设为 1 秒至 1 小时，每页单价为 0 至 1 亿微元。'));
    } else if (mode === 'restart') {
      const duration = list.some(f => f.kind === 'duration') ? '时长请带单位，例如 30s、2m、1h。' : '';
      card.append(el('p', { class: 'hint' }, '保存后需重启服务。' + duration));
    }
    card.append(el('div', { class: 'field-grid-2' }, controls.map(c => c.row)));
    const reset = el('input', { type: 'checkbox' });
    if (list.some(f => f.overridden)) {
      card.append(el('label', { class: 'check' }, reset, '整组恢复为部署值'));
    }
    return { card, group, controls, reset, mode, badge, count };
  });
  groups.replaceChildren(...sections.map(s => s.card));
}

function applicable(control, provider) {
  switch (control.field.key) {
    case 'PDF_PARSER_URL':
    case 'PDF_PARSER_KEY': return provider === 'http';
    case 'PADDLEOCR_ACCESS_TOKEN': return provider === 'paddleocr';
    default: return true;
  }
}

function changed({ field, input, clear, secret }) {
  return secret ? clear.checked || input.value !== '' : input.value !== field.value;
}

function providerOf(controls) {
  return controls.find(c => c.field.kind === 'provider')?.input.value;
}

function sectionDirty({ mode, reset, controls }) {
  if (mode === 'deployment') return false;
  const provider = providerOf(controls);
  return reset.checked || controls.some(c => applicable(c, provider) && changed(c));
}

// 搜索和筛选只影响显示。保存时逐组核对，凭据与地址不会出现在确认框中。
export function servicePlan(items) {
  const values = {};
  const reset = [];
  const lines = [];
  for (const section of items) {
    if (!sectionDirty(section)) continue;
    const { group, mode, controls } = section;
    const provider = providerOf(controls);
    lines.push(`${group} · ${modes[mode]}`);
    if (section.reset.checked) {
      const saved = controls.filter(c => c.field.overridden);
      reset.push(...saved.map(c => c.field.key));
      lines.push(`整组恢复为部署值，将清除 ${saved.length} 项后台设置。`);
      continue;
    }
    for (const control of controls) {
      if (!applicable(control, provider) || !changed(control)) continue;
      const { field, input, secret, clear } = control;
      const value = clear.checked ? '' : input.value;
      values[field.key] = value;
      let action;
      if (secret) action = value ? '设置新凭据' : '清除凭据';
      else if (field.kind === 'url') action = value ? '更换地址，旧密钥不会沿用' : '清除地址及密钥';
      else if (field.kind === 'provider') action = '切换至' + input.selectedOptions[0].text + '，清除原服务凭据';
      else if (field.kind === 'switch') action = value === '1' ? '开启' : '关闭';
      else action = `${field.value || '未设置'} → ${value.trim() || '留空'}`;
      lines.push(`${field.label}　${action}`);
    }
  }
  return { changes: { values, reset }, message: lines.join('\n') };
}

function syncService() {
  syncDomains();
  const query = search.value.trim().toLowerCase();
  const filterBy = filter.value;
  const filtering = !!query || filterBy !== 'all';
  if (filtering && !beforeFilter) {
    beforeFilter = new Set(sections.filter(s => s.card.open).map(s => s.group));
    if (domainsGroup.open) beforeFilter.add('注册域名');
  }
  const show = (card, group, visible) => {
    card.hidden = !visible;
    if (filtering && visible) card.open = true;
    else if (!filtering && beforeFilter) card.open = beforeFilter.has(group);
  };
  const domainMatch = ['注册域名', '注册邮箱域名', 'zhixin_register_email_domains'].some(s => s.includes(query));
  const directMatch = domainMatch || sections.some(s => s.controls.some(c => c.keywords.includes(query)));
  show(domainsGroup, '注册域名', domainMatch && (filterBy === 'all' || (filterBy === 'draft' && domainsDirty())));
  let shown = domainsGroup.hidden ? 0 : 1;
  let dirty = 0;
  let pending = 0;
  for (const { card, group, controls, reset, mode, badge, count } of sections) {
    const provider = providerOf(controls);
    const name = group.toLowerCase();
    const wholeGroup = name === query || (!directMatch && name.includes(query))
      || (mode === 'live' && controls.some(c => c.keywords.includes(query)));
    const restarting = controls.filter(c => c.field.pending_restart).length;
    let edits = 0;
    let visible = 0;
    reset.disabled = !!serviceRequest;
    for (const c of controls) {
      const { field, input, row, clear } = c;
      const enabled = applicable(c, provider);
      const edited = mode !== 'deployment' && (reset.checked ? field.overridden : enabled && changed(c));
      if (edited) edits++;
      const match = filterBy === 'pending' ? field.pending_restart
        : filterBy === 'draft' ? edited || input === document.activeElement : true;
      row.hidden = !enabled || !match || !(wholeGroup || c.keywords.includes(query));
      if (!row.hidden) visible++;
      clear.disabled = !!serviceRequest || reset.checked;
      input.disabled = !enabled || mode === 'deployment' || clear.disabled || clear.checked;
      row.classList.toggle('is-modified', edited);
    }
    dirty += edits;
    pending += restarting;
    const resetVisible = reset.checked && filterBy === 'draft' && (wholeGroup || controls.some(c => c.keywords.includes(query)));
    show(card, group, visible > 0 || resetVisible);
    if (!card.hidden) shown++;
    count.textContent = visible + ' 项';
    badge.textContent = edits ? edits + ' 项未保存' : restarting ? restarting + ' 项待重启' : modes[mode];
    badge.classList.toggle('changed', edits > 0);
    badge.classList.toggle('pending-value', !edits && restarting > 0);
  }
  if (!filtering) beforeFilter = null;
  const empty = !shown && filtering && !!serviceVersion && !serviceRequest;
  $('#service-empty').hidden = !empty;
  $('#service-empty-text').textContent = empty ? query ? '没有符合条件的设置' :
    filterBy === 'draft' ? '没有未保存的修改' : '没有等待重启的配置' : '';
  $('#service-form').hidden = !groups.querySelector('details:not([hidden])');
  $('#service-count').textContent = serviceVersion
    ? [`${shown} 组`, `${pending} 项待重启`, dirty && `${dirty} 项未保存`, domainsDirty() && '域名单独保存'].filter(Boolean).join(' · ')
    : '';
  serviceSave.disabled = !!serviceRequest || !dirty;
  serviceSave.hidden = !dirty;
  reload.disabled = !!serviceRequest || !!request;
}

function clearFilter() {
  search.value = '';
  filter.value = 'all';
  syncSearchField(search);
  syncSegmented(filter);
  syncService();
}

async function updateService(changes) {
  if (serviceRequest) return;
  serviceRequest = new AbortController();
  const { signal } = serviceRequest;
  syncService();
  setBanner('service-status', changes ? '正在保存…' : '正在读取…');
  try {
    const { data: fields, etag } = await apiResult(changes ? 'PUT' : 'GET', '/settings/service',
      changes, signal, changes ? serviceVersion : null);
    if (signal.aborted) return;
    if (!etag || !Array.isArray(fields) || !fields.length) throw new Error('未收到完整的服务配置，请重新读取。');
    renderService(fields);
    serviceVersion = etag;
    if (changes) {
      const pending = fields.filter(f => f.pending_restart).length;
      setBanner('service-status', pending ? `配置已保存，${pending} 项待重启。` : '服务配置已保存并生效。');
    } else clearBanner('service-status');
  } catch (err) {
    if (!signal.aborted) setBanner('service-status', err.message, { tone: 'error' });
  } finally {
    if (!signal.aborted) {
      serviceRequest = null;
      syncService();
    }
  }
}

search.addEventListener('input', syncService);
filter.addEventListener('change', syncService);
$('#service-clear').addEventListener('click', () => {
  clearFilter();
  search.focus();
});
$('#service-form').addEventListener('input', () => {
  clearBanner('service-status');
  syncService();
});
reload.addEventListener('click', async () => {
  if (settingsDirty() && !await askConfirm({
    title: '放弃未保存的设置？', message: '将重新读取服务参数和注册域名。', ok: '重新读取',
  })) return;
  await Promise.all([updateService(), updateSettings()]);
});
$('#service-form').addEventListener('submit', async event => {
  event.preventDefault();
  if (serviceSave.disabled) return;
  const { changes, message } = servicePlan(sections);
  if (!await askConfirm({ title: '保存服务配置？', message, ok: '保存' })) return;
  await updateService(changes);
});
