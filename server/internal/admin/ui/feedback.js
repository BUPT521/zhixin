import { $, api, el, number, moment, toast, copyText, copyChip, askConfirm, showError, clearError, setBanner, clearBanner, syncSearchField } from './shared.js';

const state = { feedback: [], feedbackTotal: 0, feedbackLimit: 20, feedbackOffset: 0, feedbackQuery: '' };
let feedbackRequest;
let feedbackDetail = null;
let detailRequest;
let feedbackSearchTimer;

function feedbackRow(item) {
  const meta = [item.app_version, item.platform].filter(Boolean).join(' · ');
  return el('tr', {},
    el('td', { 'data-label': '提交时间' },
      el('div', { class: 'nowrap' }, moment(item.created_at) || '—'),
      meta ? el('div', { class: 'feedback-meta' }, meta) : null,
      item.has_diagnostics ? el('span', { class: 'tag feedback-diagnostics-tag' }, '含诊断摘要') : null,
    ),
    el('td', { 'data-label': '反馈正文', class: 'feedback-body' },
      el('div', { class: 'feedback-content' }, item.content),
    ),
    el('td', { 'data-label': '联系邮箱' },
      item.contact ? copyChip(item.contact) : el('span', { class: 'sub' }, '未填写'),
    ),
    el('td', { class: 'ops', 'data-label': '操作' }, el('div', { class: 'row-actions' },
      el('button', {
        type: 'button',
        class: 'ghost sm',
        'aria-label': `查看反馈 ${item.id}`,
        onclick: () => openFeedback(item),
      }, '查看'),
    )),
  );
}

function renderFeedback() {
  const body = $('#feedback-rows');
  body.replaceChildren();
  const total = state.feedbackTotal;
  const shown = state.feedback.length;
  $('#feedback-summary').textContent = state.feedbackQuery
    ? `搜索“${state.feedbackQuery}”，匹配 ${number.format(total)} 条反馈`
    : `共 ${number.format(total)} 条反馈`;
  $('#feedback-filter-count').textContent = shown ? `当前显示 ${number.format(shown)} 条` : '';
  const start = shown ? state.feedbackOffset + 1 : 0;
  const end = state.feedbackOffset + shown;
  $('#feedback-page').textContent = total
    ? `第 ${number.format(start)}–${number.format(end)} 条，共 ${number.format(total)} 条`
    : '';
  $('#feedback-prev').disabled = state.feedbackOffset === 0;
  $('#feedback-next').disabled = end >= total;
  if (!shown) {
    body.append(el('tr', {}, el('td', { class: 'empty', colspan: '4' },
      state.feedbackQuery ? '没有匹配的反馈。' : '还没有反馈。')));
    return;
  }
  for (const item of state.feedback) body.append(feedbackRow(item));
}

async function loadFeedback() {
  feedbackRequest?.abort();
  detailRequest?.abort();
  const controller = new AbortController();
  feedbackRequest = controller;
  const status = $('#feedback-status');
  $('#feedback-rows').replaceChildren();
  $('#feedback-summary').textContent = '';
  $('#feedback-filter-count').textContent = '';
  $('#feedback-page').textContent = '';
  $('#feedback-prev').disabled = true;
  $('#feedback-next').disabled = true;
  setBanner(status, '正在读取反馈…');
  const params = new URLSearchParams({
    limit: String(state.feedbackLimit),
    offset: String(state.feedbackOffset),
  });
  if (state.feedbackQuery) params.set('query', state.feedbackQuery);
  try {
    const data = await api('GET', '/feedback?' + params, null, controller.signal);
    if (feedbackRequest !== controller) return;
    state.feedback = data.data || [];
    state.feedbackTotal = data.total || 0;
    if (!state.feedback.length && state.feedbackOffset > 0 && state.feedbackOffset >= state.feedbackTotal) {
      state.feedbackOffset = Math.max(0, Math.ceil(state.feedbackTotal / state.feedbackLimit) - 1) * state.feedbackLimit;
      return loadFeedback();
    }
    renderFeedback();
    clearBanner(status);
  } catch (err) {
    if (controller.signal.aborted || feedbackRequest !== controller) return;
    state.feedback = [];
    state.feedbackTotal = 0;
    renderFeedback();
    setBanner(status, err.message, { tone: 'error' });
  } finally {
    if (feedbackRequest === controller) feedbackRequest = null;
  }
}

function setFeedbackQuery(value) {
  const query = value.trim();
  if (query === state.feedbackQuery) return;
  state.feedbackQuery = query;
  state.feedbackOffset = 0;
  loadFeedback();
}

$('#feedback-search').addEventListener('input', (event) => {
  clearTimeout(feedbackSearchTimer);
  feedbackSearchTimer = setTimeout(() => setFeedbackQuery(event.target.value), 250);
});
$('#feedback-search').addEventListener('keydown', (event) => {
  if (event.key !== 'Enter') return;
  event.preventDefault();
  clearTimeout(feedbackSearchTimer);
  setFeedbackQuery(event.target.value);
});
$('#refresh-feedback').addEventListener('click', () => loadFeedback());
$('#feedback-prev').addEventListener('click', () => {
  if (state.feedbackOffset === 0) return;
  state.feedbackOffset = Math.max(0, state.feedbackOffset - state.feedbackLimit);
  loadFeedback();
});
$('#feedback-next').addEventListener('click', () => {
  if (state.feedbackOffset + state.feedback.length >= state.feedbackTotal) return;
  state.feedbackOffset += state.feedbackLimit;
  loadFeedback();
});

async function openFeedback(item) {
  detailRequest?.abort();
  const current = new AbortController();
  detailRequest = current;
  try {
    const detail = await api('GET', '/feedback/' + encodeURIComponent(item.id), null, current.signal);
    if (current.signal.aborted || detailRequest !== current) return;
    feedbackDetail = detail;
    $('#feedback-created').textContent = moment(detail.created_at) || '—';
    $('#feedback-version').textContent = detail.app_version || '—';
    $('#feedback-platform').textContent = detail.platform || '—';
    $('#feedback-contact').textContent = detail.contact || '（没有填写）';
    $('#feedback-id').textContent = detail.id;
    $('#feedback-content').textContent = detail.content;
    const diagnostics = detail.diagnostics || '';
    $('#feedback-diagnostics').textContent = diagnostics;
    $('#feedback-diagnostics').hidden = !diagnostics;
    $('#feedback-copy-diag').hidden = !diagnostics;
    $('#feedback-no-diagnostics').hidden = Boolean(diagnostics);
    clearError('feedback-error');
    $('#feedback-dialog').showModal();
  } catch (err) {
    if (!current.signal.aborted) setBanner($('#feedback-status'), err.message, { tone: 'error' });
  } finally {
    if (detailRequest === current) detailRequest = null;
  }
}

function clearFeedbackDetail() {
  feedbackDetail = null;
  for (const field of ['created', 'version', 'platform', 'contact', 'id', 'content', 'diagnostics']) {
    $('#feedback-' + field).textContent = '';
  }
}

$('#feedback-dialog').addEventListener('close', () => {
  if (!$('#feedback-dialog').open) clearFeedbackDetail();
});
$('#feedback-copy-content').addEventListener('click', () => {
  if (feedbackDetail) copyText(feedbackDetail.content, '已复制反馈正文');
});

$('#feedback-copy-id').addEventListener('click', () => {
  if (feedbackDetail) copyText(feedbackDetail.id, '已复制反馈编号');
});
$('#feedback-copy-diag').addEventListener('click', () => {
  if (feedbackDetail?.diagnostics) copyText(feedbackDetail.diagnostics, '已复制诊断摘要');
});

$('#feedback-delete').addEventListener('click', async () => {
  if (!feedbackDetail) return;
  const btn = $('#feedback-delete');
  if (btn.disabled) return;
  const target = feedbackDetail;
  const ok = await askConfirm({
    title: '删除这条反馈？',
    message: '正文与诊断摘要将一起删除，无法恢复。保留期到期的反馈本来会由每日清理删除。',
    ok: '删除',
    danger: true,
  });
  if (!ok || feedbackDetail !== target) return;
  btn.disabled = true;
  try {
    await api('DELETE', '/feedback/' + encodeURIComponent(target.id));
    if ($('#app').hidden) return;
    if (feedbackDetail === target) $('#feedback-dialog').close();
    toast('反馈已删除');
    await loadFeedback();
  } catch (err) {
    if (feedbackDetail === target) showError('feedback-error', err.message);
    else if (!$('#app').hidden) setBanner($('#feedback-status'), err.message, { tone: 'error' });
  } finally {
    btn.disabled = false;
  }
});

function resetFeedback() {
  feedbackRequest?.abort();
  feedbackRequest = null;
  detailRequest?.abort();
  clearTimeout(feedbackSearchTimer);
  state.feedback = [];
  state.feedbackTotal = 0;
  state.feedbackOffset = 0;
  state.feedbackQuery = '';
  $('#feedback-search').value = '';
  syncSearchField($('#feedback-search'));
  clearFeedbackDetail();
  renderFeedback();
  clearBanner($('#feedback-status'));
}

export { loadFeedback, resetFeedback };
