const SVG_NS = 'http://www.w3.org/2000/svg';

const ICON_PATHS = {
  routes: [
    ['circle', { cx: '6', cy: '6', r: '2.5' }],
    ['circle', { cx: '18', cy: '8', r: '2.5' }],
    ['circle', { cx: '18', cy: '17', r: '2.5' }],
    ['path', { d: 'M8.5 6.4h3a3 3 0 0 1 3 3v.6M14.5 10v4a3 3 0 0 0 1 .17M8.5 6.4H15.5' }],
  ],
  sources: [
    ['rect', { x: '3', y: '4', width: '18', height: '6', rx: '2' }],
    ['rect', { x: '3', y: '14', width: '18', height: '6', rx: '2' }],
    ['path', { d: 'M7 7h.01M7 17h.01M11 7h6M11 17h6' }],
  ],
  usage: [
    ['path', { d: 'M4 19V5M4 19h16' }],
    ['path', { d: 'M8 16v-4M12 16V8M16 16v-6M20 16v-9' }],
  ],
  accounts: [
    ['circle', { cx: '12', cy: '8', r: '3.5' }],
    ['path', { d: 'M5 19.5c.8-3.4 3.5-5 7-5s6.2 1.6 7 5' }],
  ],
  keys: [
    ['circle', { cx: '8', cy: '14', r: '3.5' }],
    ['path', { d: 'M11.2 12.2L20 5l-1 4M15.5 8.5l2 2' }],
  ],
  retention: [
    ['circle', { cx: '12', cy: '12', r: '8' }],
    ['path', { d: 'M12 8v4l3 2' }],
  ],
  feedback: [
    ['path', { d: 'M4 5.5A2.5 2.5 0 0 1 6.5 3h11A2.5 2.5 0 0 1 20 5.5v8A2.5 2.5 0 0 1 17.5 16H10l-4.5 4v-4H6.5A2.5 2.5 0 0 1 4 13.5z' }],
    ['path', { d: 'M8 8h8M8 11.5h5' }],
  ],
  sun: [
    ['circle', { cx: '12', cy: '12', r: '4' }],
    ['path', { d: 'M12 2v2M12 20v2M4.93 4.93l1.41 1.41M17.66 17.66l1.41 1.41M2 12h2M20 12h2M4.93 19.07l1.41-1.41M17.66 6.34l1.41-1.41' }],
  ],
  moon: [
    ['path', { d: 'M20 14.5A8 8 0 1 1 9.5 4a6.5 6.5 0 0 0 10.5 10.5z' }],
  ],
  monitor: [
    ['rect', { x: '3', y: '4', width: '18', height: '12', rx: '2' }],
    ['path', { d: 'M8 20h8M12 16v4' }],
  ],
  copy: [
    ['rect', { x: '9', y: '9', width: '11', height: '11', rx: '2' }],
    ['path', { d: 'M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1' }],
  ],
  check: [
    ['path', { d: 'M5 13l4 4L19 7' }],
  ],
};

function svgEl(tag, attrs = {}, ...children) {
  const node = document.createElementNS(SVG_NS, tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (v != null && v !== false) node.setAttribute(k, String(v));
  }
  for (const child of children.flat()) {
    if (child != null && child !== false) node.append(child);
  }
  return node;
}

function svgIcon(name, size = 18) {
  const specs = ICON_PATHS[name] || [];
  return svgEl('svg', {
    viewBox: '0 0 24 24',
    width: size,
    height: size,
    fill: 'none',
    stroke: 'currentColor',
    'stroke-width': '1.8',
    'stroke-linecap': 'round',
    'stroke-linejoin': 'round',
    'aria-hidden': 'true',
  }, specs.map(([tag, attrs]) => svgEl(tag, attrs)));
}

export { svgEl, svgIcon };
