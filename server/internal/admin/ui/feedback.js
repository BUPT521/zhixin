import { $, api, el, moment, toast, copyText, copyChip, askConfirm, showError, clearError } from './shared.js';
import { pagedList } from './list.js';

let feedbackDetail = null;
let detailRequest;
const feedback = pagedList({
  id: 'feedback', path: 'feedback', label: '反馈', unit: '条', columns: 4,
  body: $('#feedback-rows'), row: feedbackRow, cancelDetail: () => detailRequest?.abort(),
});
const loadFeedback = feedback.load;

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

async function openFeedback(item) {
  detailRequest?.abort();
  const current = new AbortController();
  detailRequest = current;
  try {
    const detail = await api('GET', '/feedback/' + encodeURIComponent(item.id), null, current.signal);
    if (current.signal.aborted || detailRequest !== current || $('#tab-feedback').hidden) return;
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
    if (!current.signal.aborted && !$('#tab-feedback').hidden) toast(err.message, { error: true });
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
  if (feedbackDetail) copyText(feedbackDetail.id, `已复制反馈编号 ${feedbackDetail.id}`);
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
    message: '正文、联系方式和随附的诊断摘要将一并删除，无法恢复。',
    ok: '删除',
    danger: true,
  });
  if (!ok || feedbackDetail !== target) return;
  btn.disabled = true;
  try {
    await api('DELETE', '/feedback/' + encodeURIComponent(target.id));
    if ($('#app').hidden) return;
    if (feedbackDetail === target) $('#feedback-dialog').close();
    toast('反馈已删除。');
    await loadFeedback();
  } catch (err) {
    if (feedbackDetail === target) showError('feedback-error', err.message);
    else if (!$('#app').hidden) toast(err.message, { error: true });
  } finally {
    btn.disabled = false;
  }
});

function resetFeedback() {
  feedback.reset();
  clearFeedbackDetail();
  clearError('feedback-error');
}

export { loadFeedback, resetFeedback };
