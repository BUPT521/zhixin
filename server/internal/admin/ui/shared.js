import { svgEl, svgIcon, zhixinMark } from './icons.js';

const $ = (sel) => document.querySelector(sel);

const state = {
  token: '',
  providers: [],
  models: [],
  upstreamNames: new Map(),
  catalogAt: null,
  catalogError: '',
  catalogBusy: false,
};

// 退出后，即使在同一标签页重新使用相同令牌，旧请求也不能写回新会话。
let session = new AbortController();

function endSession() {
  state.token = '';
  clearToast();
  session.abort();
  session = new AbortController();
}

const number = new Intl.NumberFormat('zh-CN');
const compactNumber = new Intl.NumberFormat('zh-CN', { notation: 'compact', maximumFractionDigits: 1 });
const percent = new Intl.NumberFormat('zh-CN', { style: 'percent', maximumFractionDigits: 1 });
const kindName = { chat: '聊天', embedding: '嵌入' };
const kindList = Object.keys(kindName);

function openTab(name, params) {
  document.dispatchEvent(new CustomEvent('admin:navigate', { detail: { name, params } }));
}

function el(tag, attrs = {}, ...children) {
  const node = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (k === 'class') node.className = v;
    else if (k.startsWith('on')) node.addEventListener(k.slice(2), v);
    else if (v === true) node.setAttribute(k, '');
    else if (v !== false && v != null) node.setAttribute(k, v);
  }
  for (const c of children.flat()) {
    if (c == null || c === false) continue;
    node.append(c instanceof Node ? c : document.createTextNode(String(c)));
  }
  return node;
}

function toast(msg, { error = false } = {}) {
  const t = $('#toast');
  t.replaceChildren(
    el('span', { class: 'toast-icon', 'aria-hidden': 'true' }, svgIcon(error ? 'alertCircle' : 'checkCircle', 16)),
    el('span', {}, msg),
  );
  t.classList.toggle('is-error', error);
  t.hidden = false;
  clearTimeout(toast.timer);
  toast.timer = setTimeout(clearToast, error ? 3600 : 2600);
}

function clearToast() {
  clearTimeout(toast.timer);
  $('#toast').hidden = true;
  $('#toast').replaceChildren();
}

async function copyText(text, label = '已复制') {
  const { signal } = session;
  try {
    await navigator.clipboard.writeText(text);
    if (signal.aborted) return false;
    toast(label);
    return true;
  } catch {
    if (!signal.aborted) toast('浏览器禁止剪贴板写入，请手动复制。', { error: true });
    return false;
  }
}

function copyChip(value, display = value) {
  const iconWrap = el('span', { class: 'inline-copy' }, svgIcon('copy', 12));
  const btn = el('button', {
    type: 'button',
    class: 'copy-chip mono',
    title: `复制 ${value}`,
    'aria-label': `复制 ${value}`,
    onclick: async (event) => {
      event.stopPropagation();
      const ok = await copyText(value, `已复制 ${value}`);
      if (!ok) return;
      iconWrap.replaceChildren(svgIcon('check', 12));
      setTimeout(() => iconWrap.replaceChildren(svgIcon('copy', 12)), 1400);
    },
  }, display, iconWrap);
  return btn;
}

async function api(method, path, body, cancel) {
  return (await apiResult(method, path, body, cancel)).data;
}

// 设置页在修改前要核对版本，只有成功读取并接受的快照可以成为下一次保存的依据。
async function apiResult(method, path, body, cancel, etag) {
  const token = state.token;
  const signal = cancel ? AbortSignal.any([session.signal, cancel]) : session.signal;
  let res;
  try {
    res = await fetch('/admin/v1' + path, {
      method, signal, redirect: 'error',
      headers: {
        Authorization: 'Bearer ' + token,
        ...(body ? { 'Content-Type': 'application/json' } : {}),
        ...(etag ? { 'If-Match': etag } : {}),
      },
      body: body ? JSON.stringify(body) : undefined,
    });
  } catch {
    signal.throwIfAborted();
    throw new Error(method === 'GET'
      ? '无法连接服务，请检查网络后重试。'
      : '连接中断，未能确认操作结果。请先刷新核对。');
  }
  signal.throwIfAborted();
  if (res.status === 204) return { data: null };
  const data = await res.json().catch(() => null);
  signal.throwIfAborted();
  if (!res.ok) {
    const unauthorized = res.status === 401;
    const message = unauthorized ? '管理令牌不正确或已失效。' : problemText(data || {}, res.status);
    if (unauthorized && token === state.token && !$('#app').hidden) {
      document.dispatchEvent(new CustomEvent('admin:unauthorized', { detail: message }));
    }
    const err = new Error(message);
    err.status = res.status;
    err.data = data || {};
    throw err;
  }
  if (data == null) throw new Error('未收到有效的响应，请刷新核对。');
  return { data, etag: res.headers.get('ETag') };
}

function problemText(p, status) {
  const fallback = {
    429: '请求过于频繁，请稍后重试',
    500: (p.extra?.catalog_committed === true && p.detail) || '服务处理请求时出错，请稍后重试',
    502: (p.code === 'upstream_failed' && p.detail) || '上游服务暂时没有响应',
    503: '服务暂时不可用',
    504: '等待服务响应超时',
  };
  const parts = [fallback[status] || p.detail || p.title || ('HTTP ' + status)];
  if (p.extra && Array.isArray(p.extra.models) && p.extra.models.length) {
    parts.push('相关模型：' + p.extra.models.join('、'));
  }
  if (p.request_id) parts.push('请求编号 ' + p.request_id);
  if (parts.length > 1) parts[0] = String(parts[0]).replace(/。$/, '');
  return parts.join('。');
}

function moment(value) {
  const date = new Date(value);
  if (!value || Number.isNaN(date.getTime())) return '';
  return date.toLocaleString('zh-CN', { month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit' });
}

function clock(value) {
  const date = new Date(value);
  if (!value || Number.isNaN(date.getTime())) return '';
  return date.toLocaleTimeString('zh-CN', { hour: '2-digit', minute: '2-digit' });
}

function routeShare(value) {
  return value > 0 && value < 0.001 ? '<0.1%' : percent.format(value);
}

function formatMicroYuanPerMillion(microYuan) {
  if (microYuan == null) return '';
  return (microYuan / 1_000_000).toFixed(6).replace(/\.?0+$/, '');
}

function formatCostYuan(microYuan) {
  const n = Number(microYuan || 0);
  if (!n) return '¥0.00';
  return '¥' + (n / 1_000_000).toFixed(6).replace(/(\.\d{2})0+$/, '$1');
}

function kpiCard({ label, value, subs = [], tone = '', onClick = null }) {
  const cls = 'kpi-card' + (onClick ? ' is-interactive' : '');
  const heading = onClick
    ? el('button', {
      type: 'button', class: 'kpi-trigger', onclick: onClick,
      'aria-label': [label, value, ...subs].filter(Boolean).join('，'),
    }, label)
    : label;
  return el('div', { class: cls },
    el('dt', {}, heading),
    el('dd', { class: 'kpi-value' + (tone ? ' tone-' + tone : '') }, value),
    subs.filter(Boolean).map((sub) => el('dd', { class: 'kpi-sub' }, sub)),
  );
}

function emptyCard({ icon = 'info', title, desc = '', action = null } = {}) {
  return el('div', { class: 'empty-card' },
    el('div', { class: 'leading-icon lg', 'aria-hidden': 'true' }, svgIcon(icon, 22)),
    title ? el('strong', {}, title) : null,
    desc ? el('p', { class: 'hint' }, desc) : null,
    action || null,
  );
}

// 共用 SVG 柱状图：支持堆叠（如聊天+嵌入）与并排分组（如匿名安装+登录账号），带网格线、
// 悬停提示与点击选中日期。
const charts = new WeakMap();
const chartObserver = new ResizeObserver(entries => {
  for (const { target } of entries) {
    if (!target.isConnected) {
      chartObserver.unobserve(target);
      continue;
    }
    // 图表高度随宽度变化。在下一帧按容器的实际宽度绘制，避免在本轮测量时改变尺寸。
    requestAnimationFrame(() => {
      const chart = charts.get(target);
      const width = target.clientWidth;
      if (!chart || !width || width === chart.width) return;
      chart.width = width;
      drawBars(target, width, chart.options);
    });
  }
});

function renderBarChart(container, options) {
  const width = container.clientWidth;
  charts.set(container, { width, options });
  chartObserver.observe(container);
  drawBars(container, width || 560, options);
}

function drawBars(container, measuredWidth, {
  days,
  series,
  stacked = true,
  selectedDay = null,
  onSelect = null,
  formatValue = (v) => compactNumber.format(v),
  label = '每日趋势图',
  tooltipText = (day) => day.label,
}) {
  const focusedDay = container.querySelector('.chart-day-col:focus')?.dataset.day;
  container.replaceChildren();
  if (!days.length) return;

  // 断点切换时容器可能短暂窄于坐标轴。保留首尾日期的绘图空间，SVG 随容器缩放。
  const width = Math.max(160, measuredWidth);
  const height = width < 480 ? 176 : 212;
  const pad = { top: 14, right: 18, bottom: 28, left: 38 };
  const plotW = width - pad.left - pad.right;
  const plotH = height - pad.top - pad.bottom;

  const totals = days.map((d) => stacked
    ? series.reduce((sum, s) => sum + (d[s.key] || 0), 0)
    : Math.max(...series.map((s) => d[s.key] || 0), 0));
  const peak = Math.max(...totals, 1);
  const step = 10 ** Math.floor(Math.log10(peak / 4));
  const ceiling = Math.max(4, 4 * step * Math.ceil(peak / (4 * step)));

  const tooltip = el('div', { class: 'chart-tooltip', hidden: true });
  const svg = svgEl('svg', {
    class: 'svg-chart',
    viewBox: `0 0 ${width} ${height}`,
    role: 'group',
    'aria-label': label,
  });

  // 水平网格线与 Y 轴刻度
  for (const frac of [0, 0.5, 1]) {
    const y = pad.top + plotH * (1 - frac);
    svg.append(svgEl('line', { class: 'chart-grid-line', x1: pad.left, y1: y, x2: width - pad.right, y2: y }));
    const label = svgEl('text', {
      class: 'chart-axis-text',
      x: pad.left - 8,
      y: y + 4,
      'text-anchor': 'end',
    });
    label.textContent = formatValue(ceiling * frac);
    svg.append(label);
  }

  const colW = plotW / days.length;
  const inset = Math.min(1, colW * 0.1);
  const labelStep = Math.ceil(46 / colW);
  const intervals = Math.max(1, Math.floor((days.length - 1) / labelStep));
  const labels = new Set([0]);
  for (let i = 1; i <= intervals; i++) labels.add(Math.round(i * (days.length - 1) / intervals));
  const tabIndex = Math.max(0, days.findIndex(day => day.day === (focusedDay ?? selectedDay)));

  days.forEach((d, idx) => {
    const x0 = pad.left + idx * colW;
    const isPressed = selectedDay === d.day;
    const g = svgEl('g', {
      class: 'chart-day-col' + (isPressed ? ' is-selected' : ''),
      'data-day': d.day,
      tabindex: idx === tabIndex ? '0' : '-1',
      'aria-label': tooltipText(d),
      ...(onSelect ? { role: 'button', 'aria-pressed': String(isPressed) } : { role: 'img' }),
    });

    g.append(svgEl('rect', {
      class: 'chart-bar-bg',
      x: x0 + inset,
      y: pad.top,
      width: colW - 2 * inset,
      height: plotH,
      rx: 6,
    }));

    if (stacked) {
      const barW = Math.min(34, colW * 0.58);
      const bx = x0 + (colW - barW) / 2;
      let cursorY = pad.top + plotH;
      for (const s of series) {
        const val = d[s.key] || 0;
        if (val <= 0) continue;
        const barH = (val / ceiling) * plotH;
        cursorY -= barH;
        g.append(svgEl('rect', {
          class: s.className,
          x: bx,
          y: cursorY,
          width: barW,
          height: barH,
          rx: 4,
        }));
      }
    } else {
      const gap = Math.min(2, colW * 0.08);
      const barW = Math.min(16, colW * 0.72 / series.length);
      const totalBarW = series.length * barW + (series.length - 1) * gap;
      let bx = x0 + (colW - totalBarW) / 2;
      for (const s of series) {
        const val = d[s.key] || 0;
        if (val > 0) {
          const barH = Math.max(2, (val / ceiling) * plotH);
          g.append(svgEl('rect', {
            class: s.className,
            x: bx,
            y: pad.top + plotH - barH,
            width: barW,
            height: barH,
            rx: 4,
          }));
        }
        bx += barW + gap;
      }
    }

    if (labels.has(idx)) {
      const xt = svgEl('text', {
        class: 'chart-axis-text',
        x: x0 + colW / 2,
        y: height - 8,
        'text-anchor': 'middle',
      });
      xt.textContent = d.day.slice(5);
      svg.append(xt);
    }

    const hit = svgEl('rect', {
      class: 'chart-bar-hit',
      x: x0,
      y: pad.top,
      width: colW,
      height: plotH + 20,
    });
    g.append(hit);

    const showTip = () => {
      tooltip.textContent = tooltipText(d);
      tooltip.hidden = false;
    };
    const hideTip = () => { tooltip.hidden = true; };
    g.addEventListener('keydown', event => {
      const target = { ArrowLeft: idx - 1, ArrowRight: idx + 1, Home: 0, End: days.length - 1 }[event.key];
      if (target == null) return;
      event.preventDefault();
      const next = svg.querySelectorAll('.chart-day-col')[target];
      if (!next) return;
      g.setAttribute('tabindex', '-1');
      next.setAttribute('tabindex', '0');
      next.focus();
    });
    g.addEventListener('mouseenter', showTip);
    g.addEventListener('mouseleave', hideTip);
    g.addEventListener('focus', showTip);
    g.addEventListener('blur', hideTip);
    if (onSelect) {
      g.addEventListener('click', () => onSelect(selectedDay === d.day ? null : d.day));
      g.addEventListener('keydown', (event) => {
        if (event.key === 'Enter' || event.key === ' ') {
          event.preventDefault();
          onSelect(selectedDay === d.day ? null : d.day);
        }
      });
    }
    svg.append(g);
  });

  container.append(svg, tooltip);
  if (focusedDay) svg.querySelector('[tabindex="0"]').focus({ preventScroll: true });
}

// ---- ZhixinSegmented（与 select 双向同步的滑动胶囊） ----
const segmentedMap = new WeakMap();

function positionSegmentedThumb(group) {
  const thumb = group?.querySelector('.segmented-thumb');
  const active = group?.querySelector('.segmented-item[aria-checked="true"]');
  if (!thumb || !active || !active.offsetWidth) {
    if (thumb) thumb.hidden = true;
    return;
  }
  thumb.hidden = false;
  thumb.style.width = `${active.offsetWidth}px`;
  thumb.style.transform = `translateX(${active.offsetLeft}px)`;
}

function syncSegmented(selectOrGroup) {
  if (!selectOrGroup) return;
  const select = selectOrGroup instanceof HTMLSelectElement ? selectOrGroup : null;
  const group = select ? segmentedMap.get(select) : selectOrGroup;
  if (!group) return;
  const current = select ? select.value : null;
  const items = [...group.querySelectorAll('.segmented-item')];
  items.forEach((btn) => {
    const val = btn.dataset.value ?? btn.dataset.themeValue;
    const checked = current != null ? val === current : btn.getAttribute('aria-checked') === 'true';
    if (current != null) {
      btn.setAttribute('aria-checked', String(checked));
      btn.tabIndex = checked ? 0 : -1;
    }
  });
  positionSegmentedThumb(group);
}

const segmentedObserver = new ResizeObserver((entries) => {
  for (const entry of entries) positionSegmentedThumb(entry.target);
});

function initSegmented() {
  document.querySelectorAll('select[data-segmented]').forEach((select) => {
    if (segmentedMap.has(select)) return;
    const isFull = select.dataset.segmented === 'full';
    const thumb = el('span', { class: 'segmented-thumb', 'aria-hidden': 'true' });
    const group = el('div', {
      class: 'segmented' + (isFull ? ' is-full' : ''),
      role: 'radiogroup',
    }, thumb);
    const labelledBy = select.getAttribute('aria-labelledby');
    if (labelledBy) group.setAttribute('aria-labelledby', labelledBy);
    else group.setAttribute('aria-label', select.getAttribute('aria-label') || '选项');

    const options = [...select.options];
    options.forEach((opt, idx) => {
      const selected = opt.value === select.value;
      const btn = el('button', {
        type: 'button',
        role: 'radio',
        class: 'segmented-item',
        'data-value': opt.value,
        'aria-checked': String(selected),
        tabindex: selected ? '0' : '-1',
        onclick: () => {
          if (select.value === opt.value) return;
          select.value = opt.value;
          syncSegmented(select);
          select.dispatchEvent(new Event('change', { bubbles: true }));
        },
        onkeydown: (e) => {
          const prev = (idx + options.length - 1) % options.length;
          const next = (idx + 1) % options.length;
          const target = { ArrowLeft: prev, ArrowRight: next, Home: 0, End: options.length - 1 }[e.key];
          if (target === undefined) return;
          e.preventDefault();
          const buttons = group.querySelectorAll('.segmented-item');
          buttons[target]?.focus();
          buttons[target]?.click();
        },
      }, opt.textContent);
      group.append(btn);
    });

    select.hidden = true;
    select.tabIndex = -1;
    select.insertAdjacentElement('afterend', group);
    segmentedMap.set(select, group);
    select.addEventListener('change', () => syncSegmented(select));
    segmentedObserver.observe(group);
    syncSegmented(select);
  });
}

// ---- SearchField 清空交互 ----
function syncSearchField(input) {
  const wrap = input?.closest?.('.search-field');
  const clearBtn = wrap?.querySelector('.search-clear');
  if (!clearBtn) return;
  clearBtn.hidden = !input.value;
}

function initSearchFields() {
  document.querySelectorAll('.search-field').forEach((wrap) => {
    const input = wrap.querySelector('input');
    const clearBtn = wrap.querySelector('.search-clear');
    if (!input || !clearBtn) return;
    clearBtn.replaceChildren(svgIcon('x', 14));
    syncSearchField(input);
    input.addEventListener('input', () => syncSearchField(input));
    clearBtn.addEventListener('click', () => {
      input.value = '';
      syncSearchField(input);
      input.dispatchEvent(new Event('input', { bubbles: true }));
      input.focus();
    });
  });
}

// ---- 弹窗与抽屉管理 ----
// 表单可能包含凭据，原值只保留在当前窗口的内存中。
const snapshots = new WeakMap();

function snapshotForm(form) {
  return JSON.stringify([...new FormData(form)]);
}

function markClean(form) {
  snapshots.set(form, snapshotForm(form));
}

function isDirty(form) {
  return snapshots.has(form) && snapshots.get(form) !== snapshotForm(form);
}

function dialogDirty() {
  return [...document.querySelectorAll('dialog[open] form')].some(isDirty);
}

async function requestClose(id) {
  const dialog = document.getElementById(id);
  if (!dialog.open) return;
  const form = dialog.querySelector('form');
  if (form?.inert) return;
  if (form && isDirty(form)) {
    const discard = await askConfirm({
      title: '放弃未保存的修改？',
      message: '这个窗口里填写的内容还没有保存，关闭之后不会保留。',
      ok: '放弃修改',
      danger: true,
    });
    if (!discard) return;
  }
  dialog.close();
}

document.querySelectorAll('[data-close]').forEach((button) => {
  button.addEventListener('click', () => requestClose(button.dataset.close));
});
document.querySelectorAll('dialog').forEach((dialog) => {
  if (dialog.id === 'confirm-dialog') return;
  dialog.addEventListener('close', () => {
    if (dialog.open) return;
    for (const form of dialog.querySelectorAll('form')) snapshots.delete(form);
  });
  dialog.addEventListener('click', (event) => {
    if (event.target === dialog) requestClose(dialog.id);
  });
});

// Escape 不交给浏览器的关闭请求：表单弹窗使用 closedby="none" 防止绕过未保存确认。
document.addEventListener('keydown', (event) => {
  if (event.key !== 'Escape') return;
  const top = [...document.querySelectorAll('dialog[open]')].at(-1);
  if (!top || top.id === 'confirm-dialog') return;
  if (event.target instanceof HTMLSelectElement) return;
  if (event.target instanceof HTMLInputElement && event.target.list) return;
  event.preventDefault();
  event.stopPropagation();
  requestClose(top.id);
}, true);

let confirmState = null;
function askConfirm({ title, message, ok = '确定', danger = false }) {
  if (confirmState) settleConfirm(false);
  $('#confirm-title').textContent = title;
  $('#confirm-message').textContent = message;
  const accept = $('#confirm-ok');
  accept.textContent = ok;
  accept.classList.toggle('danger-solid', danger);
  accept.classList.toggle('primary', !danger);
  $('#confirm-dialog').showModal();
  return new Promise((resolve) => { confirmState = { resolve }; });
}

function settleConfirm(value) {
  const dialog = $('#confirm-dialog');
  if (dialog.open) dialog.close();
  $('#confirm-title').textContent = '';
  $('#confirm-message').textContent = '';
  const current = confirmState;
  confirmState = null;
  current?.resolve(value);
}

$('#confirm-cancel').addEventListener('click', () => settleConfirm(false));
$('#confirm-ok').addEventListener('click', () => settleConfirm(true));
$('#confirm-dialog').addEventListener('cancel', (event) => {
  event.preventDefault();
  settleConfirm(false);
});
$('#confirm-dialog').addEventListener('click', (event) => {
  if (event.target === $('#confirm-dialog')) settleConfirm(false);
});

function showError(id, message, focus) {
  const box = document.getElementById(id);
  box.classList.add('inline-notice', 'is-error');
  box.replaceChildren(
    el('span', { class: 'notice-icon', 'aria-hidden': 'true' }, svgIcon('alertCircle', 16)),
    el('span', {}, message),
  );
  box.hidden = false;
  box.scrollIntoView({ block: 'nearest' });
  if (focus) focus.focus();
}

function clearError(id) {
  const box = document.getElementById(id);
  box.replaceChildren();
  box.hidden = true;
}

function setBanner(id, message, { tone = 'info' } = {}) {
  const box = typeof id === 'string' ? document.getElementById(id) : id;
  if (!box) return;
  const icon = tone === 'error' || tone === 'warn' ? 'alertCircle' : 'info';
  box.classList.toggle('is-error', tone === 'error');
  box.classList.toggle('is-warn', tone === 'warn');
  box.replaceChildren(
    el('span', { class: 'notice-icon', 'aria-hidden': 'true' }, svgIcon(icon, 16)),
    el('span', {}, message),
  );
  box.hidden = false;
}

function clearBanner(id) {
  const box = typeof id === 'string' ? document.getElementById(id) : id;
  if (!box) return;
  box.classList.remove('is-error', 'is-warn');
  box.replaceChildren();
  box.hidden = true;
}

async function runSave(button, action, errorID) {
  const form = button.form;
  if (button.disabled || form?.inert) return;
  const label = button.textContent;
  button.disabled = true;
  if (form) form.inert = true;
  button.textContent = '提交中…';
  clearError(errorID);
  try {
    await action();
  } catch (err) {
    if (err.name !== 'AbortError' && state.token) showError(errorID, err.message);
  } finally {
    button.disabled = false;
    button.textContent = label;
    if (form) form.inert = false;
  }
}

export {
  $, state, endSession, el, svgEl, svgIcon, zhixinMark, api, apiResult, toast, copyText, copyChip,
  number, compactNumber, percent, kindName, kindList, moment, clock,
  routeShare, formatMicroYuanPerMillion, formatCostYuan, kpiCard, emptyCard, renderBarChart,
  initSegmented, syncSegmented, positionSegmentedThumb, initSearchFields, syncSearchField,
  openTab, markClean, isDirty, dialogDirty, requestClose, askConfirm, settleConfirm,
  showError, clearError, setBanner, clearBanner, runSave,
};
