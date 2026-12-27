// 只模拟列表使用的 DOM，搜索、翻页与渲染都走后台自己的事件处理器。
class Element extends EventTarget {
  dataset = {};
  value = '';
  classList = { toggle() {}, remove() {} };
  setAttribute(name, value) {
    if (name === 'data-event-id') this.dataset.eventId = value;
    if (name === 'aria-label') elements.set(value, this);
  }
  children = [];
  replaceChildren(...nodes) { this.children = nodes; }
  append(...nodes) { this.children.push(...nodes); }
  showModal() { this.open = true; }
}

const elements = new Map();
function select(selector) {
  if (!elements.has(selector)) elements.set(selector, new Element());
  return elements.get(selector);
}
globalThis.Node = Element;
globalThis.ResizeObserver = class {};
globalThis.sessionStorage = { getItem: () => null };
globalThis.document = Object.assign(new EventTarget(), {
  querySelector: select,
  getElementById: id => select('#' + id),
  querySelectorAll: () => [],
  createElement: () => new Element(),
  createElementNS: () => new Element(),
  createTextNode: String,
});

export { elements, select };
