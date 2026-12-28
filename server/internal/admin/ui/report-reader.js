import { api, clearBanner, setBanner } from './shared.js';

// 请求路径包含已提交的筛选条件。只有同一范围可以沿用上次读数。
export function reportReader({ label, status, refresh, clear, render }) {
  let current;
  let displayed;

  function reset() {
    current?.abort();
    current = null;
    displayed = null;
    refresh.disabled = false;
    clear();
    clearBanner(status);
  }

  async function load(path) {
    current?.abort();
    const request = current = new AbortController();
    const keep = displayed === path;
    refresh.disabled = true;
    if (!keep) {
      displayed = null;
      clear();
      setBanner(status, '正在读取' + label + '…');
    }
    try {
      const data = await api('GET', path, null, request.signal);
      if (request.signal.aborted) return;
      render(data);
      displayed = path;
      clearBanner(status);
    } catch (err) {
      if (request.signal.aborted) return;
      const hint = keep ? '刷新失败，仍显示上次读取的' + label + '。' : '未能读取' + label + '。';
      setBanner(status, hint + err.message, { tone: 'error' });
    } finally {
      if (current === request) {
        current = null;
        refresh.disabled = false;
      }
    }
  }

  return { load, reset };
}
