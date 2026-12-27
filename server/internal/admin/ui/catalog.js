import { $, state, api, clock, setBanner, clearBanner } from './shared.js';

function sameProviderConfig(before, after) {
  return before && after && before.updated_at === after.updated_at &&
    before.base_url === after.base_url && before.protocol === after.protocol;
}

// 模型会整体替换路由，保存和删除都应使用打开编辑器时的版本。
function catalogPath(collection, id, entry) {
  if (!entry.updated_at) throw new Error('未读到配置版本，请刷新目录后重试。');
  return '/' + collection + '/' + encodeURIComponent(id) + '?' + new URLSearchParams({ expected_at: entry.updated_at });
}

let catalogRequest;

function applyCatalog({ providers, models }) {
  if (!Array.isArray(providers) || !Array.isArray(models)) {
    throw new Error('未收到完整的模型与来源清单。');
  }
  for (const id of state.upstreamNames.keys()) {
    const before = state.providers.find((item) => item.id === id);
    const after = providers.find((item) => item.id === id);
    if (!sameProviderConfig(before, after)) state.upstreamNames.delete(id);
  }
  state.providers = providers;
  state.models = models;
  state.catalogAt = new Date();
  state.catalogError = '';
}

function syncCatalogStatus() {
  state.catalogBusy = Boolean(catalogRequest);
  for (const tab of ['models', 'providers']) {
    const status = tab + '-status';
    const panel = $('#tab-' + tab);
    const loading = Boolean(catalogRequest);
    const ready = Boolean(state.catalogAt);
    $('#refresh-' + tab).disabled = loading;
    $('#' + (tab === 'models' ? 'add-model' : 'add-provider')).disabled = loading || !ready || Boolean(state.catalogError);
    for (const part of panel.querySelectorAll('.kpi-grid, .toolbar, .model-cards')) {
      part.hidden = !ready;
      part.inert = loading || Boolean(state.catalogError);
    }
    if (loading) setBanner(status, '正在读取模型和来源…');
    else if (state.catalogError) {
      const previous = ready ? '上次读取于 ' + clock(state.catalogAt) + '，刷新成功后可继续操作。' : '';
      setBanner(status, [state.catalogError, previous].filter(Boolean).join(' '), { tone: 'error' });
    } else clearBanner(status);
  }
  document.dispatchEvent(new CustomEvent('admin:catalog-updated'));
}

async function loadCatalog() {
  catalogRequest?.abort();
  const request = catalogRequest = new AbortController();
  syncCatalogStatus();
  try {
    const catalog = await api('GET', '/catalog', null, request.signal);
    if (!request.signal.aborted) applyCatalog(catalog);
  } catch (err) {
    if (!request.signal.aborted) state.catalogError = '模型目录读取失败。' + err.message;
  } finally {
    if (catalogRequest === request) {
      catalogRequest = null;
      syncCatalogStatus();
    }
  }
}

function resetCatalog() {
  catalogRequest?.abort();
  catalogRequest = null;
  state.catalogAt = null;
  state.catalogError = '';
  state.models = [];
  state.providers = [];
  state.upstreamNames.clear();
  syncCatalogStatus();
}

export { loadCatalog, resetCatalog, catalogPath, sameProviderConfig };
