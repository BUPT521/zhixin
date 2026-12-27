import { $, api, el, number, clearBanner, setBanner, syncSearchField } from './shared.js';

// 账号与反馈使用相同的偏移分页。列表被替换时，同时撤销从旧行发起的详情请求。
export function pagedList({ id, path, label, unit, columns, body, row, cancelDetail }) {
  const control = part => $('#' + id + '-' + part);
  const search = control('search');
  const status = control('status');
  const prev = control('prev');
  const next = control('next');
  const limit = 20;
  let offset = 0;
  let query = '';
  let request;
  let timer;

  function clear() {
    cancelDetail();
    clearTimeout(timer);
    request?.abort();
    request = null;
    body.replaceChildren();
    control('summary').textContent = '';
    control('pager').hidden = true;
    control('page').textContent = '';
    prev.disabled = next.disabled = true;
    clearBanner(status);
  }

  function render(items, total) {
    const count = number.format(total) + ' ' + unit;
    control('summary').textContent = (query ? '搜索“' + query + '”，匹配 ' : '共 ') + count + label;
    if (!items.length) {
      const text = (query ? '没有匹配的' : '还没有') + label + '。';
      body.append(el('tr', {}, el('td', { class: 'empty', colspan: columns }, text)));
      return;
    }
    const end = offset + items.length;
    control('pager').hidden = total <= limit;
    control('page').textContent = '第 ' + number.format(offset + 1) + '–' + number.format(end) + ' ' + unit + '，共 ' + count;
    prev.disabled = offset === 0;
    next.disabled = end >= total;
    body.replaceChildren(...items.map(row));
  }

  async function load() {
    clear();
    const input = search.value.trim();
    if (input !== query) {
      query = input;
      offset = 0;
    }
    const current = request = new AbortController();
    setBanner(status, '正在读取' + label + '…');
    try {
      const params = new URLSearchParams({ limit, offset });
      if (query) params.set('query', query);
      const result = await api('GET', '/' + path + '?' + params, null, current.signal);
      if (current.signal.aborted) return;
      const { data, total } = result;
      if (!Array.isArray(data) || !Number.isInteger(total) || total < 0) throw new Error('未收到完整的' + label + '列表。');
      // 末页可能已被其他会话删除，保留搜索词，回到仍有记录的最后一页。
      if (!data.length && offset > 0 && offset >= total) {
        offset = Math.max(0, Math.ceil(total / limit) - 1) * limit;
        if (total > 0) return load();
      }
      render(data, total);
      clearBanner(status);
    } catch (err) {
      if (!current.signal.aborted) setBanner(status, err.message + ' 可刷新重试。', { tone: 'error' });
    } finally {
      if (request === current) request = null;
    }
  }

  function schedule(event) {
    clear();
    if (!event.isComposing) timer = setTimeout(load, 250);
  }
  search.addEventListener('compositionstart', clear);
  search.addEventListener('compositionend', schedule);
  search.addEventListener('input', schedule);
  search.addEventListener('keydown', event => {
    if (event.key !== 'Enter' || event.isComposing) return;
    event.preventDefault();
    load();
  });
  $('#refresh-' + path).addEventListener('click', load);
  prev.addEventListener('click', () => {
    if (prev.disabled) return;
    offset = Math.max(0, offset - limit);
    load();
  });
  next.addEventListener('click', () => {
    if (next.disabled) return;
    offset += limit;
    load();
  });

  function reset() {
    clear();
    offset = 0;
    query = search.value = '';
    syncSearchField(search);
  }

  function find(value) {
    search.value = value;
    syncSearchField(search);
    offset = 0;
    return load();
  }

  return { load, reset, find };
}
