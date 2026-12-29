import {
  $, el, api, toast, copyText, copyChip, number, moment,
  openTab, askConfirm, markClean, requestClose, showError, clearError, setBanner, clearBanner, syncSearchField, runSave,
} from './shared.js';

// ---- 账号管理 ----
const state = { accounts: [], accountTotal: 0, accountLimit: 20, accountOffset: 0, accountQuery: '' };
let detailRequest;
let accountRequest;
let accountQuotaAccount = null;
let accountDeleteAccount = null;
let accountSearchTimer;

// 与服务端 config.MaxDailyFreePoints 和 config.PointUnits 一致。
const MAX_DAILY_POINTS = 1000000;
const LARGE_GRANT_THRESHOLD = 10000;
const MAX_NOTE_LENGTH = 200;
const POINT_UNITS = 10000;
const PENDING_GRANT_KEY = 'zhixin-admin-pending-grant';
let grantRequestID = null;
let grantBusy = false;

function newGrantRequestID() {
  if (globalThis.crypto?.randomUUID) return globalThis.crypto.randomUUID();
  return 'grant-' + Date.now().toString(36) + '-' + Math.random().toString(36).slice(2, 12);
}

function readPendingGrant() {
  try {
    const raw = globalThis.sessionStorage?.getItem?.(PENDING_GRANT_KEY);
    if (!raw) return null;
    const parsed = JSON.parse(raw);
    if (!parsed || typeof parsed.request_id !== 'string' || !parsed.request_id) return null;
    return parsed;
  } catch {
    return null;
  }
}

function writePendingGrant(entry) {
  try {
    if (!entry) globalThis.sessionStorage?.removeItem?.(PENDING_GRANT_KEY);
    else globalThis.sessionStorage?.setItem?.(PENDING_GRANT_KEY, JSON.stringify(entry));
  } catch {
    // 浏览器禁用 sessionStorage 时退回当前弹窗内复用 request_id。
  }
}

function resolveGrantRequestID(userID, points, note) {
  if (grantRequestID) return grantRequestID;
  const pending = readPendingGrant();
  if (pending && pending.user_id === userID && pending.points === points && pending.note === note) {
    grantRequestID = pending.request_id;
    return grantRequestID;
  }
  grantRequestID = newGrantRequestID();
  return grantRequestID;
}

function resetGrantForm() {
  grantRequestID = null;
  $('#grant-points').value = '';
  $('#grant-note').value = '';
}

// 每日免费额度按积分配置与显示（docs/积分规则.md 第 2 条），正数显示积分值。
const accountLimitText = (value) => (value > 0 ? `${number.format(value)} 积分` : '—');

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
      el('button', {
        type: 'button', class: 'danger',
        'aria-label': `注销 ${account.id}`,
        onclick: () => openAccountDelete(account),
      }, '注销'),
    )),
  );
}

function renderAccounts() {
  const body = $('#accounts');
  body.replaceChildren();
  const total = state.accountTotal;
  const shown = state.accounts.length;
  $('#account-summary').textContent = state.accountQuery
    ? `搜索“${state.accountQuery}”，匹配 ${number.format(total)} 个账号`
    : `共 ${number.format(total)} 个账号`;
  $('#account-filter-count').textContent = shown ? `当前显示 ${number.format(shown)} 个` : '';
  const start = shown ? state.accountOffset + 1 : 0;
  const end = state.accountOffset + shown;
  $('#account-page').textContent = total
    ? `第 ${number.format(start)}–${number.format(end)} 个，共 ${number.format(total)} 个`
    : '';
  $('#account-prev').disabled = state.accountOffset === 0;
  $('#account-next').disabled = end >= total;
  if (!shown) {
    body.append(el('tr', {}, el('td', { class: 'empty', colspan: '5' },
      state.accountQuery ? '没有匹配的账号。' : '还没有账号。')));
    return;
  }
  for (const account of state.accounts) body.append(accountRow(account));
}

async function loadAccounts() {
  accountRequest?.abort();
  // 搜索、翻页和刷新都会替换原列表，旧行的迟到详情不应再弹窗或报错。
  detailRequest?.abort();
  const controller = new AbortController();
  accountRequest = controller;
  const status = $('#account-status');
  $('#accounts').replaceChildren();
  $('#account-summary').textContent = '';
  $('#account-filter-count').textContent = '';
  $('#account-page').textContent = '';
  $('#account-prev').disabled = true;
  $('#account-next').disabled = true;
  setBanner(status, '正在读取账号…');
  const params = new URLSearchParams({
    limit: String(state.accountLimit),
    offset: String(state.accountOffset),
  });
  if (state.accountQuery) params.set('query', state.accountQuery);
  try {
    const data = await api('GET', '/accounts?' + params, null, controller.signal);
    if (controller.signal.aborted) return;
    state.accounts = data.data || [];
    state.accountTotal = data.total || 0;
    // 其他会话可能已移除末页账号，刷新时保留搜索条件并回到最后一个有效页。
    if (!state.accounts.length && state.accountOffset > 0 && state.accountOffset >= state.accountTotal) {
      state.accountOffset = Math.max(0, Math.ceil(state.accountTotal / state.accountLimit) - 1) * state.accountLimit;
      if (state.accountTotal > 0) return loadAccounts();
    }
    renderAccounts();
    clearBanner(status);
  } catch (err) {
    if (controller.signal.aborted) return;
    setBanner(status, err.message, { tone: 'error' });
  } finally {
    if (accountRequest === controller) accountRequest = null;
  }
}

function setAccountQuery(value) {
  const query = value.trim();
  if (query === state.accountQuery) return;
  state.accountQuery = query;
  state.accountOffset = 0;
  loadAccounts();
}

$('#account-search').addEventListener('input', (event) => {
  clearTimeout(accountSearchTimer);
  accountSearchTimer = setTimeout(() => setAccountQuery(event.target.value), 250);
});
$('#account-search').addEventListener('keydown', (event) => {
  if (event.key !== 'Enter') return;
  event.preventDefault();
  clearTimeout(accountSearchTimer);
  setAccountQuery(event.target.value);
});
$('#refresh-accounts').addEventListener('click', () => loadAccounts());
$('#account-prev').addEventListener('click', () => {
  if (state.accountOffset === 0) return;
  state.accountOffset = Math.max(0, state.accountOffset - state.accountLimit);
  loadAccounts();
});
$('#account-next').addEventListener('click', () => {
  if (state.accountOffset + state.accounts.length >= state.accountTotal) return;
  state.accountOffset += state.accountLimit;
  loadAccounts();
});

const pointChargeStatus = {
  pending: ['待核销', 'warn'],
  processing: ['处理中', 'warn'],
  succeeded: ['已核销', 'ok'],
  failed: ['失败', 'bad'],
  abandoned: ['不再补查', 'muted'],
  waived: ['免扣', 'muted'],
};

function renderAccountPoints(points) {
  $('#quota-grants-remaining').textContent = number.format(points?.grant_remaining || 0);
  $('#quota-grants-total').textContent = number.format(points?.grant_total || 0);
  $('#quota-grants-used').textContent = number.format(points?.grant_used_today || 0);
  const waivedToday = points?.grant_waived_today || 0;
  const waivedHint = $('#quota-grants-waived');
  waivedHint.hidden = waivedToday <= 0;
  waivedHint.textContent = waivedToday > 0
    ? `今日另有 ${number.format(waivedToday)} 积分因未开通即刻收且赠送额度不足按免扣记录（不追扣）。`
    : '';
  const grantsBody = $('#quota-grants-rows');
  grantsBody.replaceChildren();
  const grants = points?.grants || [];
  for (const grant of grants) {
    const shortID = grant.id && grant.id.length > 14 ? grant.id.slice(0, 11) + '…' : (grant.id || '—');
    grantsBody.append(el('tr', {},
      el('td', { class: 'nowrap' }, moment(grant.created_at)),
      el('td', { class: 'nowrap' }, grant.id ? copyChip(grant.id, shortID) : '—'),
      el('td', { class: 'numeric' }, '+' + number.format(grant.points)),
      el('td', {}, grant.note || '—'),
    ));
  }
  const grantsTable = grantsBody.closest('table');
  if (grantsTable?.parentElement) grantsTable.parentElement.hidden = grants.length === 0;
  $('#quota-grants-empty').hidden = grants.length > 0;

  const enabled = Boolean(points && points.enabled);
  $('#quota-points-body').hidden = !enabled;
  $('#quota-points-refresh').hidden = !enabled;
  $('#quota-points-note').textContent = enabled
    ? '只读：余额在支付宝一侧，扣减由即刻收完成。'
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
      el('td', { class: 'numeric' }, String(charge.cost_micro_yuan / POINT_UNITS)),
      el('td', {}, el('span', { class: 'badge ' + tone }, label)),
    ));
  }
  const table = body.closest('table');
  if (table) table.parentElement.hidden = charges.length === 0;
  $('#quota-points-empty').hidden = charges.length > 0;
}

function updateQuotaPreview() {
  const form = $('#quota-form');
  const raw = form.elements.daily_points.value.trim();
  const preview = $('#quota-daily-preview');
  if (!raw) {
    preview.textContent = '留空表示恢复实例默认值';
    return;
  }
  const n = Number(raw);
  if (!Number.isSafeInteger(n) || n < 1 || n > MAX_DAILY_POINTS) {
    preview.textContent = `请输入 1 到 ${number.format(MAX_DAILY_POINTS)} 的整数`;
    return;
  }
  preview.textContent = `每天 ${number.format(n)} 积分`;
}

$('#quota-form').elements.daily_points.addEventListener('input', updateQuotaPreview);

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
    resetGrantForm();
    form.elements.daily_points.value = detail.quota.daily_points_override ?? '';
    form.elements.note.value = detail.quota.note || '';
    $('#quota-account').textContent = `${accountLabel(detail)}（${detail.id}）`;
    $('#quota-usage-day').textContent = detail.usage?.day || '';
    $('#quota-identities').replaceChildren(...detail.identities.map((identity) =>
      el('li', {}, identity.identifier, el('span', { class: 'badge ' + (identity.verified ? 'ok' : 'muted') },
        identity.verified ? '已验证' : '未验证'))));
    const chatMicro = detail.usage?.chat_micro_yuan || 0;
    const embMicro = detail.usage?.embedding_micro_yuan || 0;
    const pdfMicro = detail.usage?.pdf_micro_yuan || 0;
    $('#quota-chat-used').textContent = `${chatMicro / POINT_UNITS} 分`;
    $('#quota-embedding-used').textContent = `${embMicro / POINT_UNITS} 分`;
    if ($('#quota-pdf-used')) {
      $('#quota-pdf-used').textContent = `${pdfMicro / POINT_UNITS} 分`;
    }
    $('#quota-daily-default').textContent = accountLimitText(detail.quota.default_daily_points);
    $('#quota-updated').textContent = detail.quota.updated_at ? '最近保存 ' + moment(detail.quota.updated_at) : '';
    updateQuotaPreview();
    renderAccountPoints(detail.points);
    $('#quota-reset').disabled = detail.quota.daily_points_override == null && !detail.quota.note;
    clearError('quota-error');
    markClean(form);
    $('#quota-dialog').showModal();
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
    const saved = await api('PUT', '/accounts/' + encodeURIComponent(accountQuotaAccount.id) + '/quota',
      { daily_points: daily, note });
    const index = state.accounts.findIndex((item) => item.id === saved.id);
    if (index >= 0) state.accounts[index] = saved;
    renderAccounts();
    $('#quota-dialog').close();
    toast('额度已保存，下一次模型请求生效。');
  }, 'quota-error');
});

async function submitGrantPoints() {
  if (!accountQuotaAccount || grantBusy) return;
  const account = accountQuotaAccount;
  const rawPoints = $('#grant-points').value.trim();
  const points = Number(rawPoints);
  if (!rawPoints || !Number.isSafeInteger(points) || points < 1 || points > MAX_DAILY_POINTS) {
    showError('quota-error', `增加积分必须是 1 到 ${number.format(MAX_DAILY_POINTS)} 的正整数。`);
    return;
  }
  const note = $('#grant-note').value.trim();
  if (!note || [...note].length > MAX_NOTE_LENGTH) {
    showError('quota-error', `请填写 1 到 ${MAX_NOTE_LENGTH} 字的发放原因或备注。`);
    return;
  }
  clearError('quota-error');
  grantBusy = true;
  const button = $('#grant-submit');
  button.disabled = true;
  const isLarge = points >= LARGE_GRANT_THRESHOLD;
  try {
    const confirmed = await askConfirm({
      title: isLarge ? `大额发放提醒：增加 ${number.format(points)} 积分？` : '确认增加购买额度？',
      message: `将向 ${accountLabel(account)} 增加 ${number.format(points)} 积分（备注：${note}）。`
        + (isLarge ? '本次数量较大，请再次核对位数。' : '')
        + '增加后立即生效，且只能增加不能撤销。',
      ok: isLarge ? '确认大额增加' : '确认增加',
      danger: isLarge,
    });
    if (!confirmed || accountQuotaAccount !== account) return;
    const requestID = resolveGrantRequestID(account.id, points, note);
    writePendingGrant({ user_id: account.id, points, note, request_id: requestID });
    // runSave 内部会在 button.disabled 为 true 时直接跳过，这里先恢复按钮可点状态，
    // 防重入仍由 grantBusy 守住。
    button.disabled = false;
    await runSave(button, async () => {
      try {
        const view = await api('POST', '/accounts/' + encodeURIComponent(account.id) + '/points/grants',
          { points, request_id: requestID, note });
        writePendingGrant(null);
        if (accountQuotaAccount !== account) return;
        account.points = view;
        renderAccountPoints(view);
        resetGrantForm();
        toast(`已增加 ${number.format(points)} 积分。`);
      } catch (err) {
        if ([400, 404, 409, 413, 422].includes(err.status)) {
          writePendingGrant(null);
          grantRequestID = null;
        }
        throw err;
      }
    }, 'quota-error');
  } finally {
    grantBusy = false;
    button.disabled = false;
  }
}

function invalidateGrantKey() {
  grantRequestID = null;
}

$('#grant-points').addEventListener('input', invalidateGrantKey);
$('#grant-note').addEventListener('input', invalidateGrantKey);
for (const sel of ['#grant-points', '#grant-note']) {
  $(sel).addEventListener('keydown', (event) => {
    if (event.key !== 'Enter') return;
    event.preventDefault();
    submitGrantPoints();
  });
}
$('#grant-submit').addEventListener('click', submitGrantPoints);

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
  const ok = await askConfirm({
    title: '恢复默认额度？',
    message: `${accountLabel(accountQuotaAccount)} 的额度覆盖与备注将被清除，回到实例默认值。`,
    ok: '恢复默认',
  });
  if (!ok) return;
  try {
    await api('DELETE', '/accounts/' + encodeURIComponent(accountQuotaAccount.id) + '/quota');
    $('#quota-dialog').close();
    toast('已恢复默认额度。');
    await loadAccounts();
  } catch (err) {
    showError('quota-error', err.message);
  }
});

function openAccountDelete(account) {
  accountDeleteAccount = account;
  const form = $('#account-delete-form');
  form.reset();
  $('#account-delete-summary').textContent = `即将注销 ${accountLabel(account)}（${account.id}）。`;
  $('#account-delete-hint').textContent = `请输入 ${accountLabel(account)} 或 ${account.id}`;
  clearError('account-delete-error');
  markClean(form);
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
    if (state.accounts.length === 1 && state.accountOffset > 0) {
      state.accountOffset = Math.max(0, state.accountOffset - state.accountLimit);
    }
    await loadAccounts();
  }, 'account-delete-error');
});

function openAccountSearch(userID) {
  clearTimeout(accountSearchTimer);
  state.accountQuery = userID;
  state.accountOffset = 0;
  $('#account-search').value = userID;
  syncSearchField($('#account-search'));
  loadAccounts();
}

$('#quota-key-usage').addEventListener('click', async () => {
  if (!accountQuotaAccount) return;
  const id = accountQuotaAccount.id;
  await requestClose('quota-dialog');
  if (!$('#quota-dialog').open && accountQuotaAccount?.id === id) openTab('key-usage', id);
});

function resetAccounts() {
  accountRequest?.abort();
  detailRequest?.abort();
  clearTimeout(accountSearchTimer);
  state.accounts = [];
  state.accountTotal = 0;
  state.accountOffset = 0;
  state.accountQuery = '';
  $('#account-search').value = '';
  syncSearchField($('#account-search'));
  accountQuotaAccount = null;
  accountDeleteAccount = null;
  grantBusy = false;
  writePendingGrant(null);
  resetGrantForm();
}

export { loadAccounts, resetAccounts, openAccountSearch };
