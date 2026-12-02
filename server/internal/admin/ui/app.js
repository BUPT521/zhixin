import { $, state, svgIcon, clearError, showError, settleConfirm } from './shared.js';
import { loadCatalog, closeProbe, focusAttentionModels, modelNeedsAttention } from './catalog.js';
import { loadUsage, resetUsage } from './usage.js';
import { loadKeyUsage, resetKeyUsage, openKeyUsage } from './key-usage.js';
import { loadAccounts, resetAccounts, openAccountSearch } from './accounts.js';
import { loadRetention, resetRetention } from './retention.js';
import { loadFeedback, resetFeedback } from './feedback.js';

// ---- 外观主题 ----
const THEME_KEY = 'zhixin-admin-theme';
const THEME_MODES = ['auto', 'light', 'dark'];
const THEME_META = {
  auto: { label: '跟随系统', icon: 'monitor' },
  light: { label: '浅色', icon: 'sun' },
  dark: { label: '深色', icon: 'moon' },
};

function applyTheme(mode) {
  const safe = THEME_MODES.includes(mode) ? mode : 'auto';
  if (safe === 'auto') delete document.documentElement.dataset.theme;
  else document.documentElement.dataset.theme = safe;
  localStorage.setItem(THEME_KEY, safe);
  const btn = $('#theme-toggle');
  const meta = THEME_META[safe];
  btn.replaceChildren(svgIcon(meta.icon, 15), document.createTextNode(meta.label));
  btn.dataset.mode = safe;
}

applyTheme(localStorage.getItem(THEME_KEY) || 'auto');
$('#theme-toggle').addEventListener('click', () => {
  const current = $('#theme-toggle').dataset.mode || 'auto';
  const next = THEME_MODES[(THEME_MODES.indexOf(current) + 1) % THEME_MODES.length];
  applyTheme(next);
});

// ---- 导航图标注入 ----
document.querySelectorAll('.tab-icon[data-icon]').forEach((node) => {
  node.replaceChildren(svgIcon(node.dataset.icon, 18));
});

// ---- 令牌显隐与登录 ----
const tokenInput = $('#token');
const tokenToggle = $('#token-toggle');
tokenToggle.addEventListener('click', () => {
  const show = tokenInput.type === 'password';
  tokenInput.type = show ? 'text' : 'password';
  tokenToggle.textContent = show ? '隐藏' : '显示';
});

$('#login').addEventListener('submit', async (e) => {
  e.preventDefault();
  await signIn(tokenInput.value.trim());
});
$('#logout').addEventListener('click', () => logout());

async function signIn(token) {
  const button = $('#login-submit');
  if (button.disabled) return;
  button.disabled = true;
  button.textContent = '连接中…';
  clearError('login-error');
  state.token = token;
  try {
    await loadCatalog();
    sessionStorage.setItem('zhixin-admin-token', token);
    tokenInput.value = '';
    tokenInput.type = 'password';
    tokenToggle.textContent = '显示';
    showApp(true);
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
  state.token = '';
  sessionStorage.removeItem('zhixin-admin-token');
  resetUsage();
  resetKeyUsage();
  resetRetention();
  resetAccounts();
  resetFeedback();
  state.providers = [];
  state.models = [];
  state.upstreamNames.clear();
  updateGlobalHealth();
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
}

// ---- 顶部状态胶囊与侧边栏角标 ----
function updateGlobalHealth() {
  const pill = $('#header-health');
  const modelBadge = $('#nav-models-badge');
  const providerBadge = $('#nav-providers-badge');
  if (!state.token) {
    pill.hidden = true;
    modelBadge.hidden = true;
    providerBadge.hidden = true;
    return;
  }
  const totalModels = state.models.length;
  const availableModels = state.models.filter((m) => m.available).length;
  const attentionModels = state.models.filter(modelNeedsAttention).length;
  const badProviders = state.providers.filter((p) => p.enabled && p.health?.state && p.health.state !== 'ok').length;

  modelBadge.textContent = String(attentionModels);
  modelBadge.hidden = attentionModels === 0;
  providerBadge.textContent = String(badProviders);
  providerBadge.hidden = badProviders === 0;

  const issues = attentionModels + badProviders;
  pill.hidden = false;
  pill.classList.toggle('is-warn', issues > 0);
  pill.classList.toggle('is-ok', issues === 0);
  if (issues > 0) {
    pill.textContent = `${issues} 项需关注`;
    pill.title = '查看需要注意的模型或来源';
  } else {
    pill.textContent = totalModels ? `模型 ${availableModels}/${totalModels} 可用` : '尚未配置模型';
    pill.title = '前往模型调度';
  }
}

$('#header-health').addEventListener('click', () => {
  if (!state.token) return;
  const attentionModels = state.models.filter(modelNeedsAttention).length;
  if (attentionModels > 0) {
    selectTab($('#nav-models'));
    focusAttentionModels();
  } else if (state.providers.some((p) => p.enabled && p.health?.state && p.health.state !== 'ok')) {
    selectTab($('#nav-providers'));
  } else {
    selectTab($('#nav-models'));
  }
});

document.addEventListener('admin:catalog-updated', updateGlobalHealth);

// ---- 标签页与 Hash 路由 ----
const tabs = [...document.querySelectorAll('[role=tab]')];
const loaders = {
  usage: loadUsage,
  'key-usage': (userID) => (userID ? openKeyUsage(userID) : loadKeyUsage()),
  accounts: (userID) => (userID ? openAccountSearch(userID) : loadAccounts()),
  retention: loadRetention,
  feedback: loadFeedback,
};

function tabFromHash() {
  const name = location.hash.replace(/^#/, '');
  return tabs.find((item) => item.dataset.tab === name) || null;
}

const mobileTabs = matchMedia('(max-width: 760px)');
function updateTabOrientation() {
  $('.tabs').setAttribute('aria-orientation', mobileTabs.matches ? 'horizontal' : 'vertical');
}
mobileTabs.addEventListener('change', updateTabOrientation);
updateTabOrientation();

function selectTab(tab, params, { updateHash = true } = {}) {
  const changed = tab.getAttribute('aria-selected') !== 'true';
  closeProbe();
  for (const item of tabs) {
    const selected = item === tab;
    item.setAttribute('aria-selected', String(selected));
    item.tabIndex = selected ? 0 : -1;
    document.getElementById(item.getAttribute('aria-controls')).hidden = !selected;
  }
  if (updateHash && state.token && location.hash !== '#' + tab.dataset.tab) {
    history.replaceState(null, '', '#' + tab.dataset.tab);
  }
  if (changed) {
    window.scrollTo(0, 0);
    if (mobileTabs.matches) tab.scrollIntoView({ inline: 'nearest', block: 'nearest' });
  }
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
      ArrowUp: mobileTabs.matches ? undefined : previous,
      ArrowDown: mobileTabs.matches ? undefined : following,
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

if (state.token) signIn(state.token);
