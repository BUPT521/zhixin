import {
  $, state, api, endSession, el, svgIcon, zhixinMark, clearError, showError, settleConfirm,
  initSegmented, initSearchFields, positionSegmentedThumb,
} from './shared.js';
import { loadCatalog, resetCatalog, closeProbe, focusAttentionModels, modelNeedsAttention, providerNeedsAttention, resetProviderFilters } from './catalog.js';
import { loadStatistics, resetStatistics } from './statistics.js';
import { loadKeyUsage, resetKeyUsage, openKeyUsage } from './key-usage.js';
import { loadAccounts, resetAccounts, openAccountSearch } from './accounts.js';
import { loadRetention, resetRetention } from './retention.js';
import { loadFeedback, resetFeedback } from './feedback.js';
import { loadSettings, resetSettings } from './settings.js';
import { loadErrors, resetErrors } from './errors.js';

// ---- 静态矢量图标与品牌标识注入 ----
document.querySelectorAll('.brand-mark[data-mark]').forEach((node) => {
  node.replaceChildren(zhixinMark(Number(node.dataset.mark) || 24));
});
document.querySelectorAll('[data-icon]').forEach((node) => {
  const size = node.classList.contains('search-icon') ? 16
    : node.classList.contains('input-leading') ? 17
      : node.classList.contains('bottom-bar-icon') ? 19 : 18;
  node.replaceChildren(svgIcon(node.dataset.icon, size));
});
document.querySelectorAll('dialog .icon-button[data-close]').forEach((btn) => {
  btn.replaceChildren(svgIcon('x', 18));
});

initSegmented();
initSearchFields();

// ---- 滚动羽化顶部（ZhixinHeader） ----
function updateHeaderFeather() {
  const progress = Math.min(1, Math.max(0, window.scrollY / 16));
  document.documentElement.style.setProperty('--header-feather', progress.toFixed(3));
}
window.addEventListener('scroll', updateHeaderFeather, { passive: true });
updateHeaderFeather();

// ---- 外观模式与 6 套 APP 强调色 ----
const THEME_KEY = 'zhixin-admin-theme';
const ACCENT_KEY = 'zhixin-admin-accent';
const THEME_MODES = ['auto', 'light', 'dark'];
const THEME_META = {
  auto: { label: '自动', icon: 'monitor' },
  light: { label: '浅色', icon: 'sun' },
  dark: { label: '深色', icon: 'moon' },
};
const ACCENT_META = {
  blue: '品牌蓝',
  moss: '苔绿',
  violet: '暮紫',
  rose: '玫红',
  orange: '琥珀橙',
  graphite: '石墨黑',
};

const appearanceTrigger = $('#appearance-trigger');
const appearancePopover = $('#appearance-popover');
const themeGroup = $('#theme-segmented');
const accentSwatches = [...document.querySelectorAll('[data-accent-value]')];
const themeButtons = [...document.querySelectorAll('[data-theme-value]')];

function updateAppearanceTrigger() {
  const mode = localStorage.getItem(THEME_KEY) || 'auto';
  const safeMode = THEME_MODES.includes(mode) ? mode : 'auto';
  const meta = THEME_META[safeMode];
  appearanceTrigger.replaceChildren(
    svgIcon(meta.icon, 15),
    document.createTextNode(meta.label),
    el('span', { class: 'appearance-swatch-dot', 'aria-hidden': 'true' }),
  );
  appearanceTrigger.dataset.mode = safeMode;
}

function applyTheme(mode) {
  const safe = THEME_MODES.includes(mode) ? mode : 'auto';
  if (safe === 'auto') delete document.documentElement.dataset.theme;
  else document.documentElement.dataset.theme = safe;
  localStorage.setItem(THEME_KEY, safe);

  themeButtons.forEach((btn) => {
    const active = btn.dataset.themeValue === safe;
    btn.setAttribute('aria-checked', String(active));
    btn.tabIndex = active ? 0 : -1;
  });
  positionSegmentedThumb(themeGroup);
  updateAppearanceTrigger();
}

function applyAccent(accent) {
  const safe = Object.hasOwn(ACCENT_META, accent) ? accent : 'blue';
  document.documentElement.dataset.accent = safe;
  localStorage.setItem(ACCENT_KEY, safe);
  $('#accent-name').textContent = ACCENT_META[safe];
  accentSwatches.forEach((btn) => {
    const active = btn.dataset.accentValue === safe;
    btn.setAttribute('aria-checked', String(active));
    btn.tabIndex = active ? 0 : -1;
  });
  updateAppearanceTrigger();
}

function setAppearanceOpen(open) {
  appearancePopover.hidden = !open;
  appearanceTrigger.setAttribute('aria-expanded', String(open));
  if (open) requestAnimationFrame(() => positionSegmentedThumb(themeGroup));
}

applyAccent(localStorage.getItem(ACCENT_KEY) || 'blue');
applyTheme(localStorage.getItem(THEME_KEY) || 'auto');

appearanceTrigger.addEventListener('click', (event) => {
  event.stopPropagation();
  setAppearanceOpen(appearancePopover.hidden);
});

themeButtons.forEach((btn, idx) => {
  btn.addEventListener('click', () => applyTheme(btn.dataset.themeValue));
  btn.addEventListener('keydown', (e) => {
    const prev = (idx + themeButtons.length - 1) % themeButtons.length;
    const next = (idx + 1) % themeButtons.length;
    const target = { ArrowLeft: prev, ArrowRight: next, Home: 0, End: themeButtons.length - 1 }[e.key];
    if (target === undefined) return;
    e.preventDefault();
    themeButtons[target].focus();
    applyTheme(themeButtons[target].dataset.themeValue);
  });
});

accentSwatches.forEach((btn, idx) => {
  btn.addEventListener('click', () => applyAccent(btn.dataset.accentValue));
  btn.addEventListener('keydown', (e) => {
    const prev = (idx + accentSwatches.length - 1) % accentSwatches.length;
    const next = (idx + 1) % accentSwatches.length;
    const target = { ArrowLeft: prev, ArrowRight: next, Home: 0, End: accentSwatches.length - 1 }[e.key];
    if (target === undefined) return;
    e.preventDefault();
    accentSwatches[target].focus();
    applyAccent(accentSwatches[target].dataset.accentValue);
  });
});

document.addEventListener('click', (event) => {
  if (!appearancePopover.hidden && !event.target.closest('.appearance-wrap')) {
    setAppearanceOpen(false);
  }
});

document.addEventListener('keydown', (event) => {
  if (event.key === 'Escape' && !appearancePopover.hidden) {
    event.preventDefault();
    setAppearanceOpen(false);
    appearanceTrigger.focus();
  }
});

// ---- 令牌显隐与登录 ----
const tokenInput = $('#token');
const tokenToggle = $('#token-toggle');

function syncTokenToggle(visible) {
  tokenToggle.replaceChildren(svgIcon(visible ? 'eyeOff' : 'eye', 17));
  tokenToggle.setAttribute('aria-label', visible ? '隐藏令牌' : '显示令牌');
  tokenToggle.title = visible ? '隐藏令牌' : '显示令牌';
}

syncTokenToggle(false);
tokenToggle.addEventListener('click', () => {
  const show = tokenInput.type === 'password';
  tokenInput.type = show ? 'text' : 'password';
  syncTokenToggle(show);
});

$('#login').addEventListener('submit', async (e) => {
  e.preventDefault();
  await signIn(tokenInput.value.trim());
});
$('#logout').addEventListener('click', () => logout());

async function signIn(token) {
  const button = $('#login-submit');
  if (button.disabled) return;
  if (!token) return showError('login-error', '请输入管理令牌。', tokenInput);
  button.disabled = true;
  button.textContent = '连接中…';
  clearError('login-error');
  state.token = token;
  try {
    if (await api('GET', '/session') !== null) throw new Error('未能确认令牌，请核对服务地址。');
    sessionStorage.setItem('zhixin-admin-token', token);
    tokenInput.value = '';
    tokenInput.type = 'password';
    syncTokenToggle(false);
    showApp(true);
    loadCatalog();
    const initial = tabFromHash() || tabs[0];
    selectTab(initial, undefined, { updateHash: false });
    initial.focus({ preventScroll: true });
  } catch (err) {
    logout(err.message);
  } finally {
    button.disabled = false;
    button.textContent = '进入后台';
  }
}

function logout(msg) {
  const wasSignedIn = !$('#app').hidden;
  endSession();
  sessionStorage.removeItem('zhixin-admin-token');
  resetStatistics();
  resetKeyUsage();
  resetRetention();
  resetAccounts();
  resetFeedback();
  resetSettings();
  resetErrors();
  resetCatalog();
  settleConfirm(false);
  for (const dialog of document.querySelectorAll('dialog[open]')) dialog.close();
  selectTab(tabs[0], undefined, { updateHash: false });
  showApp(false);
  if (msg) showError('login-error', msg);
  else clearError('login-error');
  if (msg || wasSignedIn) tokenInput.focus();
}

function showApp(on) {
  $('#app').hidden = !on;
  $('#session').hidden = !on;
  $('#header-health').hidden = !on;
  $('#sign-in').hidden = on;
  if (on) requestAnimationFrame(positionMobilePill);
}

// ---- 顶部状态胶囊、侧边栏角标与移动端提示圆点 ----
function updateGlobalHealth() {
  const pill = $('#header-health');
  const modelBadge = $('#nav-models-badge');
  const providerBadge = $('#nav-providers-badge');
  const mobileModelsDot = $('#mobile-models-dot');
  const mobileMoreDot = $('#mobile-more-dot');

  if (!state.token) {
    pill.hidden = true;
    modelBadge.hidden = true;
    providerBadge.hidden = true;
    mobileModelsDot.hidden = true;
    mobileMoreDot.hidden = true;
    return;
  }

  if (state.catalogError || !state.catalogAt) {
    pill.hidden = !state.catalogError;
    pill.classList.remove('is-ok');
    pill.classList.add('is-warn');
    pill.textContent = '模型状态未知';
    pill.title = '前往模型调度重新读取';
    modelBadge.hidden = providerBadge.hidden = mobileModelsDot.hidden = mobileMoreDot.hidden = true;
    return;
  }

  const totalModels = state.models.length;
  const availableModels = state.models.filter((m) => m.available).length;
  const attentionModels = state.models.filter(modelNeedsAttention).length;
  const badProviders = state.providers.filter(providerNeedsAttention).length;

  modelBadge.textContent = String(attentionModels);
  modelBadge.hidden = attentionModels === 0;
  providerBadge.textContent = String(badProviders);
  providerBadge.hidden = badProviders === 0;
  mobileModelsDot.hidden = attentionModels === 0;
  mobileMoreDot.hidden = badProviders === 0;

  const issues = attentionModels + badProviders;
  pill.hidden = false;
  pill.classList.toggle('is-warn', issues > 0);
  pill.classList.toggle('is-ok', issues === 0);
  const label = issues > 0
    ? `${issues} 项需关注`
    : (totalModels ? `模型 ${availableModels}/${totalModels} 可用` : '尚未配置模型');
  pill.replaceChildren(
    el('span', { class: 'health-dot', 'aria-hidden': 'true' }),
    document.createTextNode(label),
  );
  pill.title = issues > 0 ? '查看需要注意的模型或来源' : '前往模型调度';
  renderMobileSheet();
}

$('#header-health').addEventListener('click', () => {
  if (!state.token) return;
  if (state.catalogError) {
    selectTab($('#nav-models'));
    loadCatalog();
    return;
  }
  const attentionModels = state.models.filter(modelNeedsAttention).length;
  if (attentionModels > 0) {
    selectTab($('#nav-models'));
    focusAttentionModels();
  } else if (state.providers.some(providerNeedsAttention)) {
    selectTab($('#nav-providers'));
    resetProviderFilters('attention');
  } else {
    selectTab($('#nav-models'));
  }
});

document.addEventListener('admin:catalog-updated', updateGlobalHealth);

// ---- 标签页与 Hash 路由（桌面侧栏 + 移动端胶囊底栏 + Sheet） ----
const tabs = [...document.querySelectorAll('.tabs [role=tab]')];
const loaders = {
  statistics: loadStatistics,
  'key-usage': (userID) => (userID ? openKeyUsage(userID) : loadKeyUsage()),
  accounts: (userID) => (userID ? openAccountSearch(userID) : loadAccounts()),
  retention: loadRetention,
  errors: loadErrors,
  feedback: loadFeedback,
  settings: loadSettings,
};

const mobileBar = $('#mobile-bottom-bar');
const mobileButtons = [...mobileBar.querySelectorAll('.bottom-bar-btn')];
const mobilePill = mobileBar.querySelector('.bottom-bar-pill');
const mobileMoreBtn = $('#mobile-more-btn');
const mobileSheet = $('#mobile-nav-sheet');
const mobileSheetList = $('#mobile-sheet-list');
const mobileDirectTabs = new Set(['models', 'accounts']);

const SHEET_GROUPS = [
  {
    title: '模型服务',
    items: [
      { id: 'models', label: '模型调度', icon: 'routes' },
      { id: 'providers', label: '上游来源', icon: 'sources' },
    ],
  },
  {
    title: '运营管理',
    items: [
      { id: 'accounts', label: '账号管理', icon: 'accounts' },
      { id: 'statistics', label: '模型统计', icon: 'retention' },
      { id: 'key-usage', label: '密钥用量', icon: 'keys' },
      { id: 'retention', label: '留存', icon: 'retention' },
      { id: 'errors', label: '错误上报', icon: 'alertCircle' },
      { id: 'feedback', label: '应用反馈', icon: 'feedback' },
      { id: 'settings', label: '服务设置', icon: 'shieldCheck' },
    ],
  },
];

function positionMobilePill() {
  const active = mobileBar.querySelector('.bottom-bar-btn.is-active');
  if (!active || !active.offsetWidth) {
    mobilePill.hidden = true;
    return;
  }
  mobilePill.hidden = false;
  mobilePill.style.width = `${active.offsetWidth}px`;
  mobilePill.style.transform = `translateX(${active.offsetLeft}px)`;
}

new ResizeObserver(positionMobilePill).observe(mobileBar);

function syncMobileBar(tabName) {
  const slot = mobileDirectTabs.has(tabName) ? tabName : null;
  mobileButtons.forEach((btn) => {
    const active = slot ? btn.dataset.mobileTab === slot : btn === mobileMoreBtn;
    btn.classList.toggle('is-active', active);
    btn.setAttribute('aria-current', active ? 'page' : 'false');
  });
  positionMobilePill();
}

function renderMobileSheet() {
  const currentTab = tabs.find((item) => item.getAttribute('aria-selected') === 'true')?.dataset.tab || 'models';
  const attentionModels = state.models.filter(modelNeedsAttention).length;
  const badProviders = state.providers.filter(providerNeedsAttention).length;
  const counts = { models: attentionModels, providers: badProviders };

  mobileSheetList.replaceChildren(...SHEET_GROUPS.map((group) =>
    el('div', {},
      el('div', { class: 'sheet-group-label' }, group.title),
      el('div', { class: 'sheet-group-card' },
        group.items.map((item) => {
          const active = currentTab === item.id;
          const count = counts[item.id] || 0;
          return el('button', {
            type: 'button',
            class: 'sheet-item' + (active ? ' is-active' : ''),
            onclick: () => {
              mobileSheet.close();
              const target = $('#nav-' + item.id);
              if (target) selectTab(target);
            },
          },
          el('span', { class: 'tab-icon', 'aria-hidden': 'true' }, svgIcon(item.icon, 18)),
          el('span', { class: 'sheet-item-title' }, item.label),
          count > 0 ? el('span', { class: 'nav-count' }, String(count)) : null);
        }),
      ),
    ),
  ));
}

mobileButtons.forEach((btn) => {
  if (btn === mobileMoreBtn) {
    btn.addEventListener('click', () => {
      renderMobileSheet();
      mobileSheet.showModal();
    });
  } else {
    btn.addEventListener('click', () => {
      const target = $('#nav-' + btn.dataset.mobileTab);
      if (target) selectTab(target);
    });
  }
});

function tabFromHash() {
  const name = location.hash.replace(/^#/, '');
  return tabs.find((item) => item.dataset.tab === name) || null;
}

function selectTab(tab, params, { updateHash = true } = {}) {
  const changed = tab.getAttribute('aria-selected') !== 'true';
  closeProbe();
  for (const item of tabs) {
    const selected = item === tab;
    item.setAttribute('aria-selected', String(selected));
    item.tabIndex = selected ? 0 : -1;
    document.getElementById(item.getAttribute('aria-controls')).hidden = !selected;
  }
  syncMobileBar(tab.dataset.tab);
  if (updateHash && state.token && location.hash !== '#' + tab.dataset.tab) {
    history.replaceState(null, '', '#' + tab.dataset.tab);
  }
  if (changed) window.scrollTo(0, 0);
  if (state.token) loaders[tab.dataset.tab]?.(params);
}

tabs.forEach((tab, index) => {
  tab.addEventListener('click', () => selectTab(tab));
  tab.addEventListener('keydown', (e) => {
    const previous = (index + tabs.length - 1) % tabs.length;
    const following = (index + 1) % tabs.length;
    const next = {
      ArrowLeft: previous,
      ArrowRight: following,
      Home: 0,
      End: tabs.length - 1,
      ArrowUp: previous,
      ArrowDown: following,
    }[e.key];
    if (next === undefined) return;
    e.preventDefault();
    tabs[next].focus();
    selectTab(tabs[next]);
  });
});

window.addEventListener('hashchange', () => {
  if (!state.token) return;
  const tab = tabFromHash();
  if (tab) selectTab(tab, undefined, { updateHash: false });
});

document.addEventListener('admin:navigate', ({ detail }) => {
  if (!state.token) return;
  const tab = $('#nav-' + detail.name);
  if (!tab) return;
  selectTab(tab, detail.params);
  tab.focus({ preventScroll: true });
});
document.addEventListener('admin:unauthorized', (event) => logout(event.detail));

renderMobileSheet();
const savedToken = sessionStorage.getItem('zhixin-admin-token');
if (savedToken) signIn(savedToken);
