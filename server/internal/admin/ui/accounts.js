import {
  $, el, api, toast, copyText, copyChip, number, moment,
  openTab, askConfirm, markClean, requestClose, showError, clearError, runSave,
} from './shared.js';
import { pagedList } from './list.js';

let detailRequest;
let accountQuotaAccount = null;
let accountDeleteAccount = null;
const accounts = pagedList({
  id: 'account', path: 'accounts', label: '账号', unit: '个', columns: 5,
  body: $('#accounts'), row: accountRow, cancelDetail: () => detailRequest?.abort(),
});
const { load: loadAccounts, find: openAccountSearch } = accounts;

// 与服务端 config.MaxDailyFreePoints 一致。
const MAX_DAILY_POINTS = 1000000;

// 每日免费额度按积分配置与显示（docs/积分规则.md 第 2 条），正数显示积分值。
const accountLimitText = (value) => (value != null ? `${number.format(value)} 积分` : '—');

function accountIdentities(account) {
  return account.identities.map((identity) => identity.identifier).filter(Boolean);
}

function accountLabel(account) {
  const identifiers = accountIdentities(account);
  return identifiers.length ? identifiers.join('、') : account.id;
}

function accountVerified(account) {
  return account.identities.some((identity) => identity.verified);
}

function accountRow(account) {
  const quota = account.quota;
  const hasOverride = quota.daily_points_override != null;
  return el('tr', {},
    el('td', { class: 'account-cell', 'data-label': '账号' },
      el('div', { class: 'account-email' }, account.identities.length ? accountLabel(account) : '（没有登录方式）'),
      el('div', { class: 'account-id-row' }, copyChip(account.id)),
    ),
    el('td', { 'data-label': '验证状态' },
      el('span', { class: 'badge ' + (accountVerified(account) ? 'ok' : 'muted') },
        accountVerified(account) ? '已验证' : '未验证'),
    ),
    el('td', { 'data-label': '注册时间' }, moment(account.created_at) || '—'),
    el('td', { class: 'account-quota', 'data-label': '每日免费积分' },
      el('div', {},
        accountLimitText(quota.daily_points),
        hasOverride ? el('span', { class: 'quota-tag' }, '已调整') : el('span', { class: 'quota-tag default' }, '默认'),
      ),
      quota.note ? el('div', { class: 'sub' }, quota.note) : null,
    ),
    el('td', { class: 'ops', 'data-label': '操作' }, el('div', { class: 'row-actions' },
      el('button', {
        type: 'button', class: 'ghost sm',
        'aria-label': `查看 ${account.id} 的账号详情`,
        onclick: () => openQuota(account),
      }, '详情'),
    )),
  );
}

const pointChargeStatus = {
  pending: ['待核销', 'warn'],
  processing: ['处理中', 'warn'],
  succeeded: ['已核销', 'ok'],
  failed: ['失败', 'bad'],
  abandoned: ['不再补查', 'muted'],
  waived: ['免扣', 'muted'],
};

function renderAccountPoints(points) {
  const enabled = Boolean(points && points.enabled);
  $('#quota-points-body').hidden = !enabled;
  $('#quota-points-refresh').hidden = !enabled;
  $('#quota-points-note').textContent = enabled
    ? '余额由支付宝保管，积分扣减由即刻收完成。这里只能查看和刷新余额。'
    : '这个实例没有开通积分收款。';
  if (!enabled) return;
  $('#quota-points-remaining').textContent = points.remaining == null
    ? '还没有同步' : number.format(points.remaining);
  $('#quota-points-charged').textContent = number.format(points.charged_today || 0);
  $('#quota-points-synced').textContent = points.synced_at ? moment(points.synced_at) : '—';
  const body = $('#quota-points-charges');
  body.replaceChildren();
  const charges = points.charges || [];
  for (const charge of charges) {
    const [label, tone] = pointChargeStatus[charge.status] || [charge.status, 'muted'];
    body.append(el('tr', {},
      el('td', { class: 'nowrap' }, moment(charge.created_at) || charge.day),
      el('td', { class: 'numeric' }, number.format(charge.points)),
      el('td', { class: 'numeric' }, String(charge.cost_micro_yuan / 2000)),
      el('td', {}, el('span', { class: 'badge ' + tone }, label)),
    ));
  }
  const table = body.closest('table');
  if (table) table.parentElement.hidden = charges.length === 0;
  $('#quota-points-empty').hidden = charges.length > 0;
}

function updateQuotaPreview() {
  if (!accountQuotaAccount) return;
  const { quota } = accountQuotaAccount;
  const form = $('#quota-form');
  const raw = form.elements.daily_points.value.trim();
  const preview = $('#quota-daily-preview');
  const save = $('#quota-save');
  const daily = raw ? Number(raw) : null;
  const valid = !form.elements.daily_points.validity.badInput && (daily == null ||
    (Number.isSafeInteger(daily) && daily >= 1 && daily <= MAX_DAILY_POINTS));
  if (!valid) {
    preview.textContent = '请输入 1 到 ' + number.format(MAX_DAILY_POINTS) + ' 的整数，或留空。';
    save.disabled = true;
    return;
  }
  const changed = daily !== (quota.daily_points_override ?? null);
  const effective = daily ?? quota.default_daily_points;
  preview.textContent = changed
    ? '保存后每天 ' + accountLimitText(effective) + (daily == null ? '，跟随实例默认值' : '，单独设置')
    : '当前每天 ' + accountLimitText(quota.daily_points);
  save.disabled = !changed && form.elements.note.value.trim() === (quota.note || '');
}

$('#quota-form').addEventListener('input', updateQuotaPreview);

async function openQuota(account) {
  detailRequest?.abort();
  const current = new AbortController();
  detailRequest = current;
  try {
    const detail = await api('GET', '/accounts/' + encodeURIComponent(account.id), null, current.signal);
    if (current.signal.aborted || $('#tab-accounts').hidden) return;
    accountQuotaAccount = detail;
    const form = $('#quota-form');
    form.reset();
    form.elements.daily_points.value = detail.quota.daily_points_override ?? '';
    form.elements.note.value = detail.quota.note || '';
    $('#quota-account').textContent = detail.id;
    $('#quota-usage-day').textContent = detail.usage?.day || '';
    $('#quota-identities').replaceChildren(...detail.identities.map((identity) =>
      el('li', {}, identity.identifier, el('span', { class: 'badge ' + (identity.verified ? 'ok' : 'muted') },
        identity.verified ? '已验证' : '未验证'))));
    const chatMicro = detail.usage?.chat_micro_yuan || 0;
    const embMicro = detail.usage?.embedding_micro_yuan || 0;
    const pdfMicro = detail.usage?.pdf_micro_yuan || 0;
    $('#quota-chat-used').textContent = `${chatMicro / 2000} 分`;
    $('#quota-embedding-used').textContent = `${embMicro / 2000} 分`;
    $('#quota-pdf-used').textContent = `${pdfMicro / 2000} 分`;
    $('#quota-daily-default').textContent = accountLimitText(detail.quota.default_daily_points);
    $('#quota-updated').textContent = detail.quota.updated_at ? '最近保存 ' + moment(detail.quota.updated_at) : '';
    updateQuotaPreview();
    renderAccountPoints(detail.points);
    $('#quota-reset').hidden = detail.quota.daily_points_override == null && !detail.quota.note;
    clearError('quota-error');
    markClean(form);
    $('#quota-dialog').showModal();
    $('#quota-dialog .dialog-body').scrollTop = 0;
  } catch (err) {
    if (!current.signal.aborted && !$('#tab-accounts').hidden) toast(err.message, { error: true });
  } finally {
    if (detailRequest === current) detailRequest = null;
  }
}

$('#quota-copy-id').addEventListener('click', () => {
  if (accountQuotaAccount) copyText(accountQuotaAccount.id, `已复制账号编号 ${accountQuotaAccount.id}`);
});

function quotaInput(form, name) {
  const raw = form.elements[name].value.trim();
  if (!raw) return null;
  const value = Number(raw);
  if (!Number.isSafeInteger(value) || value < 1 || value > MAX_DAILY_POINTS) {
    throw new Error(`每日免费积分必须是 1 到 ${number.format(MAX_DAILY_POINTS)} 的整数，留空表示使用默认值。`);
  }
  return value;
}

$('#quota-form').addEventListener('submit', async (event) => {
  event.preventDefault();
  if (!accountQuotaAccount) return;
  const form = event.currentTarget;
  let daily;
  try {
    daily = quotaInput(form, 'daily_points');
  } catch (err) {
    showError('quota-error', err.message);
    return;
  }
  const note = form.elements.note.value.trim();
  await runSave($('#quota-save'), async () => {
    const account = accountQuotaAccount;
    await api('PUT', '/accounts/' + encodeURIComponent(account.id) + '/quota', { daily_points: daily, note });
    if (accountQuotaAccount === account) $('#quota-dialog').close();
    toast('已保存，下一次模型请求使用新额度。');
    await loadAccounts();
  }, 'quota-error');
});

$('#quota-points-refresh').addEventListener('click', async () => {
  if (!accountQuotaAccount) return;
  const button = $('#quota-points-refresh');
  if (button.disabled) return;
  const account = accountQuotaAccount;
  const label = button.textContent;
  button.disabled = true;
  button.textContent = '刷新中…';
  clearError('quota-error');
  try {
    const points = await api('POST', '/accounts/' + encodeURIComponent(account.id) + '/points/refresh');
    if (accountQuotaAccount !== account || !$('#quota-dialog').open) return;
    account.points = points;
    renderAccountPoints(points);
    toast('余额已刷新。');
  } catch (err) {
    if (accountQuotaAccount === account && $('#quota-dialog').open) showError('quota-error', err.message);
  } finally {
    button.disabled = false;
    button.textContent = label;
  }
});

$('#quota-reset').addEventListener('click', async () => {
  if (!accountQuotaAccount) return;
  const account = accountQuotaAccount;
  const ok = await askConfirm({
    title: '恢复默认额度并清除备注？',
    message: accountLabel(account) + ' 将恢复为每天 ' + accountLimitText(account.quota.default_daily_points) +
      '。单独设置的额度、备注和未保存的修改都会清除。只想恢复额度时，可清空积分输入框后保存。',
    ok: '恢复并清除',
    danger: true,
  });
  if (!ok || accountQuotaAccount !== account) return;
  await runSave($('#quota-reset'), async () => {
    await api('DELETE', '/accounts/' + encodeURIComponent(account.id) + '/quota');
    if (accountQuotaAccount === account) $('#quota-dialog').close();
    toast('已恢复默认额度并清除备注。');
    await loadAccounts();
  }, 'quota-error');
});

function openAccountDelete(account) {
  accountDeleteAccount = account;
  const form = $('#account-delete-form');
  form.reset();
  $('#account-delete-summary').textContent = `即将注销 ${accountLabel(account)}（${account.id}）。`;
  $('#account-delete-hint').textContent = accountIdentities(account).length
    ? '可输入任一登录邮箱或账号编号。' : '请输入账号编号。';
  clearError('account-delete-error');
  $('#account-delete-dialog').showModal();
}

$('#account-delete-form').addEventListener('submit', async (event) => {
  event.preventDefault();
  if (!accountDeleteAccount) return;
  const form = event.currentTarget;
  const typed = form.elements.confirm.value.trim();
  const accepted = [accountDeleteAccount.id, ...accountIdentities(accountDeleteAccount)];
  if (!accepted.some((value) => value.toLowerCase() === typed.toLowerCase())) {
    showError('account-delete-error', '输入的邮箱或账号编号与要注销的账号不一致。');
    return;
  }
  await runSave($('#account-delete-submit'), async () => {
    await api('DELETE', '/accounts/' + encodeURIComponent(accountDeleteAccount.id),
      { user_id: accountDeleteAccount.id });
    $('#account-delete-dialog').close();
    toast('账号已注销。');
    await loadAccounts();
  }, 'account-delete-error');
});

async function leaveQuota(continueWith) {
  const account = accountQuotaAccount;
  if (!account) return;
  await requestClose('quota-dialog');
  if (!$('#quota-dialog').open && accountQuotaAccount === account) continueWith(account);
}

$('#quota-key-usage').addEventListener('click', () => leaveQuota(account => openTab('key-usage', account.id)));
$('#quota-delete').addEventListener('click', () => leaveQuota(openAccountDelete));

function clearQuota() {
  accountQuotaAccount = null;
  $('#quota-form').reset();
  for (const name of ['account', 'usage-day', 'identities', 'chat-used', 'embedding-used', 'pdf-used',
    'daily-default', 'daily-preview', 'updated', 'points-remaining', 'points-charged', 'points-synced', 'points-charges']) {
    $('#quota-' + name).replaceChildren();
  }
  clearError('quota-error');
}

function clearDeletion() {
  accountDeleteAccount = null;
  $('#account-delete-form').reset();
  $('#account-delete-summary').textContent = '';
  clearError('account-delete-error');
}

$('#quota-dialog').addEventListener('close', () => {
  if (!$('#quota-dialog').open) clearQuota();
});
$('#account-delete-dialog').addEventListener('close', () => {
  if (!$('#account-delete-dialog').open) clearDeletion();
});

function resetAccounts() {
  accounts.reset();
  clearQuota();
  clearDeletion();
}

export { loadAccounts, resetAccounts, openAccountSearch };
