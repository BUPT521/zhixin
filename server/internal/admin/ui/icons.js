const SVG_NS = 'http://www.w3.org/2000/svg';

const ICON_PATHS = {
  overview: [
    ['rect', { x: 3, y: 3, width: 7, height: 10, rx: 1.5 }],
    ['rect', { x: 14, y: 3, width: 7, height: 6, rx: 1.5 }],
    ['rect', { x: 3, y: 17, width: 7, height: 4, rx: 1.5 }],
    ['rect', { x: 14, y: 13, width: 7, height: 8, rx: 1.5 }],
  ],
  server: [
    ['path', { d: 'M4 4h16l2 8v5a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2v-5zm-2 8h20M6 15.5h.01M10 15.5h.01' }],
  ],
  coins: [
    ['ellipse', { cx: 9, cy: 6, rx: 6, ry: 3 }],
    ['path', { d: 'M3 6v5c0 1.3 2.6 2.6 5 2.9M3 11v5c0 1.3 2.5 2.6 5 2.9M15 6v2' }],
    ['circle', { cx: 16, cy: 16, r: 5 }],
  ],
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
  palette: [
    ['path', { d: 'M12 21a9 9 0 1 1 9-9c0 2.5-1.7 3.5-3.3 3.5h-1.8a1.5 1.5 0 0 0-1.5 1.5c0 1.4.8 1.9.8 2.6A1.4 1.4 0 0 1 12 21Z' }],
    ['circle', { cx: '7.5', cy: '10.5', r: '1' }],
    ['circle', { cx: '11.5', cy: '7.5', r: '1' }],
    ['circle', { cx: '16.5', cy: '10', r: '1' }],
  ],
  copy: [
    ['rect', { x: '9', y: '9', width: '11', height: '11', rx: '2' }],
    ['path', { d: 'M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1' }],
  ],
  check: [
    ['path', { d: 'M5 13l4 4L19 7' }],
  ],
  search: [
    ['circle', { cx: '11', cy: '11', r: '7.5' }],
    ['path', { d: 'm20.5 20.5-4-4' }],
  ],
  x: [
    ['path', { d: 'M18 6 6 18M6 6l12 12' }],
  ],
  plus: [
    ['path', { d: 'M12 5v14M5 12h14' }],
  ],
  refresh: [
    ['path', { d: 'M21 12a9 9 0 1 1-2.64-6.36' }],
    ['path', { d: 'M21 3v5h-5' }],
  ],
  play: [
    ['polygon', { points: '6 4 20 12 6 20 6 4' }],
  ],
  pencil: [
    ['path', { d: 'M17 3a2.85 2.85 0 1 1 4 4L7.5 20.5 2 22l1.5-5.5Z' }],
  ],
  trash: [
    ['path', { d: 'M3 6h18M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2' }],
    ['path', { d: 'M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6' }],
  ],
  logout: [
    ['path', { d: 'M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4' }],
    ['path', { d: 'M16 17l5-5-5-5M21 12H9' }],
  ],
  eye: [
    ['path', { d: 'M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7-10-7-10-7Z' }],
    ['circle', { cx: '12', cy: '12', r: '3' }],
  ],
  eyeOff: [
    ['path', { d: 'M9.88 9.88a3 3 0 1 0 4.24 4.24' }],
    ['path', { d: 'M10.73 5.08A10.4 10.4 0 0 1 12 5c6.5 0 10 7 10 7a13.2 13.2 0 0 1-1.67 2.68' }],
    ['path', { d: 'M6.61 6.61A13.5 13.5 0 0 0 2 12s3.5 7 10 7a9.7 9.7 0 0 0 5.39-1.61' }],
    ['path', { d: 'M2 2l20 20' }],
  ],
  keyRound: [
    ['circle', { cx: '7.5', cy: '15.5', r: '4.5' }],
    ['path', { d: 'm21 2-9.6 9.6M15.5 7.5l3 3L22 7l-3-3' }],
  ],
  chevronLeft: [
    ['path', { d: 'm15 18-6-6 6-6' }],
  ],
  chevronRight: [
    ['path', { d: 'm9 18 6-6-6-6' }],
  ],
  chevronDown: [
    ['path', { d: 'm6 9 6 6 6-6' }],
  ],
  ellipsis: [
    ['circle', { cx: '5', cy: '12', r: '1.2' }],
    ['circle', { cx: '12', cy: '12', r: '1.2' }],
    ['circle', { cx: '19', cy: '12', r: '1.2' }],
  ],
  alertCircle: [
    ['circle', { cx: '12', cy: '12', r: '9.5' }],
    ['path', { d: 'M12 8v4.5M12 16h.01' }],
  ],
  info: [
    ['circle', { cx: '12', cy: '12', r: '9.5' }],
    ['path', { d: 'M12 16v-4.5M12 8h.01' }],
  ],
  checkCircle: [
    ['circle', { cx: '12', cy: '12', r: '9.5' }],
    ['path', { d: 'm8.5 12.2 2.5 2.5 4.5-5' }],
  ],
  sliders: [
    ['path', { d: 'M4 21v-7M4 10V3M12 21v-9M12 8V3M20 21v-5M20 12V3' }],
    ['path', { d: 'M2 14h4M10 8h4M18 16h4' }],
  ],
  shieldCheck: [
    ['path', { d: 'M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10Z' }],
    ['path', { d: 'm9 12 2 2 4-4' }],
  ],
  arrowRight: [
    ['path', { d: 'M5 12h14M13 6l6 6-6 6' }],
  ],
  sparkles: [
    ['path', { d: 'M12 3l1.7 4.3L18 9l-4.3 1.7L12 15l-1.7-4.3L6 9l4.3-1.7Z' }],
    ['path', { d: 'M19 15l.9 2.1L22 18l-2.1.9L19 21l-.9-2.1L16 18l2.1-.9Z' }],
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

function zhixinMark(size = 24) {
  const mark = new Image(size, size);
  mark.alt = '';
  mark.src = '/admin/mark.png';
  return mark;
}

export { svgEl, svgIcon, zhixinMark };
