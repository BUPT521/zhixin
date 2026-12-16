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

export function resetSettings() {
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

export function loadSettings() {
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
