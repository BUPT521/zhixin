import { $, api, askConfirm, el, number, toast, setBanner, clearBanner } from './shared.js';

const state = {
  issues: [],
  selected: new Set(),
  batch: null,
  nextCursor: '',
  total: 0,
  request: null,
  issue: null,
  detailRequest: null,
  events: [],
  eventsNextCursor: '',
  eventsTotal: 0,
  eventsRequest: null,
  selectedEventId: '',
  eventRequest: null,
};

function fullTime(value) {
  const date = new Date(value);
  if (!value || Number.isNaN(date.getTime())) return '—';
  return date.toLocaleString('zh-CN', {
    year: 'numeric', month: '2-digit', day: '2-digit',
    hour: '2-digit', minute: '2-digit', second: '2-digit',
  });
}

function issueState(issue) {
  if (issue.resolved) return '已解决';
  if (issue.muted) return '已静默';
  return '未解决';
}

// 上报中的问题和事件会移到前一页。保留原来的顺序，已有记录只更新内容。
function mergePage(existing, incoming) {
  const rows = new Map(existing.map(row => [row.id, row]));
  for (const row of incoming || []) rows.set(row.id, row);
  return [...rows.values()];
}

function targets(resolved) {
  return state.issues.filter(issue => state.selected.has(issue.id) && !!issue.resolved !== resolved);
}

function updateSelection() {
  const count = state.selected.size;
  const all = $('#errors-all');
  all.checked = count > 0 && count === state.issues.length;
  all.indeterminate = count > 0 && !all.checked;
  $('#errors-count').textContent = `已选 ${count} / ${state.issues.length}`;
  $('#errors-resolve').disabled = !!state.request || !targets(true).length;
  $('#errors-reopen').disabled = !!state.request || !targets(false).length;
}

$('#errors-all').addEventListener('change', event => {
  const checked = event.target.checked;
  state.selected = new Set(checked ? state.issues.map(issue => issue.id) : []);
  for (const box of document.querySelectorAll('#errors-rows input')) box.checked = checked;
  updateSelection();
});

function setBatch(controller) {
  state.batch = controller;
  $('#tab-errors .panel-head').inert = !!controller;
  $('#errors-report').inert = !!controller;
}

async function updateSelected(resolved) {
  if (state.batch || state.request) return;
  const issues = targets(resolved);
  if (!issues.length) return;
  const action = resolved ? '标记为已解决' : '重新打开';
  const batch = new AbortController();
  setBatch(batch);
  const failed = [];
  let reason = '';
  try {
    if (!await askConfirm({
      title: '批量更新问题状态',
      message: `已选 ${state.selected.size} 个问题，其中 ${issues.length} 个将${action}。更改会同步到 GlitchTip。`,
      ok: action,
    }) || batch.signal.aborted) return;
    clearBanner('errors-result');
    for (const [index, issue] of issues.entries()) {
      setBanner('errors-status-banner', `正在更新问题 ${index + 1} / ${issues.length}…`);
      try {
        await updateStatus(issue.id, resolved, batch.signal);
      } catch (err) {
        failed.push('#' + issue.id);
        reason ||= err.message;
      }
      if (batch.signal.aborted) return;
    }
  } finally {
    if (state.batch === batch) setBatch(null);
  }
  const summary = `已更新 ${issues.length - failed.length} 个问题。`;
  loadErrors(false);
  if (failed.length) {
    setBanner('errors-result', summary + `${failed.length} 个更新失败（${failed.join('、')}）。${reason}`, { tone: 'error' });
  } else {
    setBanner('errors-result', summary);
  }
}

$('#errors-resolve').addEventListener('click', () => updateSelected(true));
$('#errors-reopen').addEventListener('click', () => updateSelected(false));

function updateStatus(id, resolved, signal) {
  const status = resolved ? 'resolved' : 'unresolved';
  return api('PUT', '/errors/issues/' + encodeURIComponent(id), { status }, signal);
}

function issueRow(issue) {
  const tags = el('div', { class: 'error-status-tags' },
    el('span', { class: 'tag' }, issueState(issue)));
  return el('tr', {},
    el('td', { 'data-label': '选择' },
      el('label', { class: 'check' }, el('input', {
        type: 'checkbox', 'aria-label': `选择问题 ${issue.id}`, checked: state.selected.has(issue.id),
        onchange: event => {
          if (event.target.checked) state.selected.add(issue.id);
          else state.selected.delete(issue.id);
          updateSelection();
        },
      }))),
    el('td', { 'data-label': '类型与摘要', class: 'error-issue-cell' },
      el('button', {
        type: 'button',
        class: 'link error-issue-link',
        onclick: () => openIssue(issue),
      }, issue.summary || '（无摘要）'),
      el('div', { class: 'feedback-meta' }, `${issue.type || '未知类型'} · #${issue.id}`),
    ),
    el('td', { class: 'numeric', 'data-label': '事件数' }, number.format(issue.event_count)),
    el('td', { class: 'nowrap', 'data-label': '首次出现' }, fullTime(issue.first_seen)),
    el('td', { class: 'nowrap', 'data-label': '最近出现' }, fullTime(issue.last_seen)),
    el('td', { 'data-label': '状态' }, tags),
    el('td', { class: 'ops', 'data-label': '操作' },
      el('div', { class: 'row-actions' },
        el('button', {
          type: 'button',
          class: 'ghost sm',
          'aria-label': `查看错误问题 ${issue.id}`,
          onclick: () => openIssue(issue),
        }, '查看'),
      ),
    ),
  );
}

function renderErrors() {
  const body = $('#errors-rows');
  body.replaceChildren();
  const shown = state.issues.length;
  const total = state.total || shown;
  $('#errors-summary').textContent = shown
    ? `共 ${number.format(total)} 个问题，按最近出现时间倒序`
    : '';
  if (!shown) {
    body.append(el('tr', {}, el('td', { class: 'empty', colspan: '7' }, '没有符合条件的错误问题。')));
  } else {
    for (const issue of state.issues) body.append(issueRow(issue));
  }
  $('#errors-batch').hidden = !shown;
  $('#errors-more').hidden = !state.nextCursor;
  $('#errors-report').hidden = false;
  $('#errors-unconfigured').hidden = true;
}

async function loadErrors(append = false) {
  if (state.batch || (append && !state.nextCursor)) return;
  state.request?.abort();
  const current = new AbortController();
  state.request = current;
  updateSelection();
  const status = $('#errors-status-banner');
  if (!append) {
    clearBanner('errors-result');
    state.selected.clear();
    state.issues = [];
    state.nextCursor = '';
    state.total = 0;
    $('#errors-report').hidden = true;
    $('#errors-unconfigured').hidden = true;
    setBanner(status, '正在读取错误问题…');
  }
  const params = new URLSearchParams({
    status: $('#errors-status').value,
    limit: '25',
  });
  if (append) params.set('cursor', state.nextCursor);
  try {
    const data = await api('GET', '/errors/issues?' + params, null, current.signal);
    if (state.request !== current) return;
    state.issues = mergePage(state.issues, data.issues);
    state.nextCursor = data.next_cursor || '';
    state.total = data.total || 0;
    renderErrors();
    clearBanner(status);
  } catch (err) {
    if (err.name === 'AbortError' || state.request !== current) return;
    if (err.status === 503 && err.data?.code === 'errors_not_configured') {
      state.issues = [];
      state.nextCursor = '';
      $('#errors-report').hidden = true;
      $('#errors-unconfigured').hidden = false;
      clearBanner(status);
      return;
    }
    setBanner(status, '读取错误问题失败：' + err.message, { tone: 'error' });
  } finally {
    if (state.request === current) {
      state.request = null;
      updateSelection();
    }
  }
}

function updateIssueFacts(issue) {
  $('#error-issue-title').textContent = issue.summary || issue.type || '错误问题';
  $('#error-issue-type').textContent = issue.type || '—';
  $('#error-issue-id').textContent = issue.id;
  $('#error-issue-count').textContent = number.format(issue.event_count);
  $('#error-issue-first').textContent = fullTime(issue.first_seen);
  $('#error-issue-last').textContent = fullTime(issue.last_seen);
  $('#error-issue-state').textContent = issueState(issue);
  $('#error-toggle-status').textContent = issue.resolved ? '重新打开' : '标记已解决';
  $('#error-external-link').href = 'https://zhixin.chensiyuan.work/errors/zhixin/issues/' + encodeURIComponent(issue.id);
}

$('#error-toggle-status').addEventListener('click', async () => {
  const button = $('#error-toggle-status');
  const issue = state.issue;
  if (!issue || button.disabled) return;
  button.disabled = true;
  state.detailRequest?.abort();
  state.detailRequest = null;
  try {
    const updated = await updateStatus(issue.id, !issue.resolved);
    if ($('#app').hidden) return;
    if (state.issue === issue) {
      state.issue = updated;
      updateIssueFacts(updated);
      clearBanner('error-detail-banner');
    }
    toast(updated.resolved ? '问题已标记为已解决。' : '问题已重新打开。');
    await loadErrors(false);
  } catch (err) {
    if (err.name !== 'AbortError' && !$('#app').hidden) toast('更新问题状态失败：' + err.message, { error: true });
  } finally {
    button.disabled = false;
  }
});

async function loadIssueDetail(id) {
  state.detailRequest?.abort();
  const current = new AbortController();
  state.detailRequest = current;
  try {
    const detail = await api('GET', '/errors/issues/' + encodeURIComponent(id), null, current.signal);
    if (state.detailRequest !== current || state.issue?.id !== id) return;
    state.issue = detail;
    updateIssueFacts(detail);
  } catch (err) {
    if (err.name === 'AbortError' || state.detailRequest !== current) return;
    setBanner('error-detail-banner', '读取问题详情失败：' + err.message, { tone: 'error' });
  } finally {
    if (state.detailRequest === current) state.detailRequest = null;
  }
}

function renderEvents() {
  const list = $('#error-event-list');
  list.replaceChildren();
  if (!state.events.length) {
    list.append(el('p', { class: 'empty' }, '这个问题还没有事件。'));
  } else {
    for (const event of state.events) {
      const active = event.id === state.selectedEventId;
      list.append(el('button', {
        type: 'button',
        class: 'error-event-row' + (active ? ' is-active' : ''),
        'data-event-id': event.id,
        'aria-pressed': String(active),
        onclick: () => selectEvent(event),
      },
      el('span', { class: 'error-event-summary' }, event.summary || event.type || '（无摘要）'),
      el('span', { class: 'sub error-event-meta' },
        `${fullTime(event.created_at)} · ${event.platform || '未知平台'} · ${event.event_id}`)));
    }
  }
  const total = state.eventsTotal || state.events.length;
  $('#error-events-summary').textContent = total
    ? `共 ${number.format(total)} 条事件，最新在前`
    : '';
  $('#error-events-more').hidden = !state.eventsNextCursor;
  $('#error-events-more').textContent = '加载更多事件';
}

async function loadEvents(append = false) {
  if (!state.issue || (append && !state.eventsNextCursor)) return;
  state.eventsRequest?.abort();
  const current = new AbortController();
  state.eventsRequest = current;
  const id = state.issue.id;
  const more = $('#error-events-more');
  more.disabled = true;
  clearBanner('error-events-banner');
  if (!append) {
    state.events = [];
    state.eventsNextCursor = '';
    state.eventsTotal = 0;
    state.selectedEventId = '';
    $('#error-event-list').replaceChildren();
    more.hidden = true;
    $('#error-event-detail').replaceChildren(el('p', { class: 'sub' }, '正在读取事件…'));
  }
  const params = new URLSearchParams({ limit: '20' });
  if (append) params.set('cursor', state.eventsNextCursor);
  try {
    const data = await api('GET', `/errors/issues/${encodeURIComponent(id)}/events?${params}`, null, current.signal);
    if (state.eventsRequest !== current || state.issue?.id !== id) return;
    state.events = mergePage(state.events, data.events);
    state.eventsNextCursor = data.next_cursor || '';
    state.eventsTotal = data.total || 0;
    renderEvents();
    if (!append && state.events.length) selectEvent(state.events[0]);
    else if (!state.events.length) {
      $('#error-event-detail').replaceChildren(el('p', { class: 'empty' }, '这个问题还没有可查看的事件。'));
    }
  } catch (err) {
    if (err.name === 'AbortError' || state.eventsRequest !== current) return;
    setBanner('error-events-banner', '读取事件列表失败：' + err.message, { tone: 'error' });
    if (!append) $('#error-event-detail').replaceChildren();
    more.textContent = append ? '重试加载更多事件' : '重新读取事件';
    more.hidden = false;
  } finally {
    if (state.eventsRequest === current) {
      more.disabled = false;
      state.eventsRequest = null;
    }
  }
}

async function selectEvent(event) {
  if (!state.issue) return;
  state.selectedEventId = event.id;
  for (const row of $('#error-event-list').children) {
    const active = row.dataset.eventId === event.id;
    row.classList.toggle('is-active', active);
    row.setAttribute('aria-pressed', String(active));
  }
  state.eventRequest?.abort();
  const current = new AbortController();
  state.eventRequest = current;
  const issueId = state.issue.id;
  $('#error-event-detail').replaceChildren(el('p', { class: 'sub' }, '正在读取堆栈…'));
  try {
    const detail = await api('GET',
      `/errors/issues/${encodeURIComponent(issueId)}/events/${encodeURIComponent(event.id)}`,
      null, current.signal);
    if (state.eventRequest !== current || state.issue?.id !== issueId) return;
    renderEventDetail(detail);
  } catch (err) {
    if (err.name === 'AbortError' || state.eventRequest !== current) return;
    $('#error-event-detail').replaceChildren(
      el('p', { class: 'form-error inline-notice is-error', role: 'alert' }, '读取堆栈失败：' + err.message),
    );
  } finally {
    if (state.eventRequest === current) state.eventRequest = null;
  }
}

function renderEventDetail(detail) {
  const box = $('#error-event-detail');
  box.replaceChildren();
  const header = el('div', { class: 'error-event-head' },
    el('p', { class: 'error-event-title' }, detail.summary || detail.type || '错误事件'),
    el('p', { class: 'hint small-hint' },
      `${detail.type || '未知类型'} · ${detail.platform || '未知平台'} · ${fullTime(detail.created_at)}`),
  );
  box.append(header);
  if (!detail.frames?.length) {
    box.append(el('p', { class: 'empty' }, '该事件没有可展示的堆栈帧。'));
    return;
  }
  const frames = el('div', { class: 'stack-frames', role: 'group', 'aria-label': '堆栈帧' });
  const ordered = [...detail.frames].reverse();
  ordered.forEach((frame, index) => {
    const fn = frame.function || '（匿名函数）';
    const where = [
      frame.filename || '(未知文件)',
      frame.line ? ':' + frame.line : '',
      frame.column ? ':' + frame.column : '',
    ].join('');
    const extra = [frame.package, frame.module].filter(Boolean).join(' · ');
    frames.append(el('div', { class: 'stack-frame' + (frame.in_app ? ' is-app' : '') },
      el('div', { class: 'stack-frame-head' },
        el('span', { class: 'stack-frame-index' }, `#${ordered.length - index}`),
        el('span', { class: 'stack-frame-function' }, fn),
        el('span', { class: 'stack-frame-location' }, where),
      ),
      extra ? el('div', { class: 'sub stack-frame-extra' }, extra) : null,
    ));
  });
  const appFrames = frames.querySelectorAll('.is-app').length;
  if (appFrames && appFrames < ordered.length) {
    const filter = el('button', { type: 'button', class: 'ghost sm', 'aria-pressed': 'false',
      onclick: () => {
        const onlyApp = filter.getAttribute('aria-pressed') !== 'true';
        filter.setAttribute('aria-pressed', String(onlyApp));
        for (const frame of frames.querySelectorAll('.stack-frame:not(.is-app)')) frame.hidden = onlyApp;
        filter.textContent = onlyApp ? '显示全部堆栈帧' : '只看应用帧（' + appFrames + '）';
      },
    }, '只看应用帧（' + appFrames + '）');
    box.append(filter);
  }
  box.append(frames);
}

async function openIssue(issue) {
  state.issue = issue;
  state.events = [];
  state.eventsNextCursor = '';
  state.eventsTotal = 0;
  state.selectedEventId = '';
  updateIssueFacts(issue);
  clearBanner('error-detail-banner');
  $('#error-event-list').replaceChildren();
  $('#error-event-detail').replaceChildren(el('p', { class: 'sub' }, '选择一条事件查看堆栈。'));
  $('#error-events-summary').textContent = '';
  $('#error-events-more').hidden = true;
  $('#error-detail-dialog').showModal();
  loadIssueDetail(issue.id);
  await loadEvents(false);
}

$('#errors-status').addEventListener('change', () => loadErrors(false));
$('#refresh-errors').addEventListener('click', () => loadErrors(false));
$('#errors-more').addEventListener('click', () => loadErrors(true));
$('#error-events-more').addEventListener('click', () => loadEvents(!!state.eventsNextCursor));

function clearIssue() {
  state.detailRequest?.abort();
  state.eventsRequest?.abort();
  state.eventRequest?.abort();
  state.detailRequest = state.eventsRequest = state.eventRequest = null;
  state.issue = null;
  state.events = [];
  state.eventsNextCursor = '';
  state.eventsTotal = 0;
  state.selectedEventId = '';
  $('#error-event-list').replaceChildren();
  $('#error-event-detail').replaceChildren();
  for (const name of ['title', 'type', 'id', 'count', 'first', 'last', 'state']) {
    $('#error-issue-' + name).replaceChildren();
  }
  $('#error-external-link').removeAttribute('href');
  $('#error-events-summary').textContent = '';
  clearBanner('error-events-banner');
}

$('#error-detail-dialog').addEventListener('close', () => {
  if (!$('#error-detail-dialog').open) clearIssue();
});

function resetErrors() {
  state.batch?.abort();
  setBatch(null);
  state.selected.clear();
  clearBanner('errors-result');
  state.request?.abort();
  state.request = null;
  state.issues = [];
  state.nextCursor = '';
  state.total = 0;
  clearIssue();
  $('#errors-rows').replaceChildren();
  $('#errors-summary').textContent = '';
  $('#errors-report').hidden = true;
  $('#errors-unconfigured').hidden = true;
  clearBanner('errors-status-banner');
  clearBanner('error-detail-banner');
  $('#error-detail-dialog').close();
}

export { loadErrors, resetErrors };
