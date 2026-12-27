import { $, state, api, clock, toast, setBanner, clearBanner } from './shared.js';

function sameProviderConfig(before, after) {
  return before && after && before.updated_at === after.updated_at &&
    before.base_url === after.base_url && before.protocol === after.protocol;
}

// 修改、删除和测试使用页面读取的版本，避免在未核对新配置时发起请求。
function catalogPath(collection, id, entry, suffix = '', params) {
  const checkRoutes = collection === 'models' && suffix === '/test';
  const version = checkRoutes ? entry.route_version : entry.updated_at;
  if (!version) throw new Error('未读到配置版本，请刷新目录后重试。');
  const query = new URLSearchParams(params);
  query.set(checkRoutes ? 'expected_route_version' : 'expected_at', version);
  return '/' + collection + '/' + encodeURIComponent(id) + suffix + '?' + query;
}

function providerProbePath(provider, embedding) {
  const query = { expected_protocol: provider.protocol };
  if (provider.protocol === 'dashscope') {
    if (!embedding?.route_version) throw new Error('未读到嵌入路由版本，请刷新目录后重试。');
    query.expected_route_version = embedding.route_version;
  }
  return catalogPath('providers', provider.id, provider, '/test', query);
}

// 只有服务端明确确认了数据库提交，才关闭编辑器并让调用方重新读取目录。
async function writeCatalog(method, path, body, success) {
  try {
    await api(method, path, body);
  } catch (err) {
    if (err.status !== 500 || err.data?.extra?.catalog_committed !== true) throw err;
    toast(err.message, { error: true });
    return;
  }
  toast(success);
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

export { loadCatalog, resetCatalog, catalogPath, providerProbePath, sameProviderConfig, writeCatalog };
