// 真机界面性能采样：连 Flutter VM service，读 timeline 里引擎的帧事件
// 帧耗时用 Dart 线程 "Frame" 区间（UI/build）与 raster 线程 "PipelineItem" 区间（光栅）
// 用法：node perf.mjs probe | <场景名> [秒数] | where <文字> | report <timeline.json>
import { execFileSync } from 'node:child_process';
import { mkdirSync, writeFileSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const VM = process.env.VM || 'http://127.0.0.1:53028/wglgisP-WQs=/';
const WS = VM.replace(/^http/, 'ws').replace(/\/+$/, '') + '/ws';
const ADB_SERIAL = process.env.ADB_SERIAL || process.env.ANDROID_SERIAL;
const ADB = ADB_SERIAL ? ['-s', ADB_SERIAL] : [];
const HERE = dirname(fileURLToPath(import.meta.url));
mkdirSync('.tmp', { recursive: true });
const BUDGET = 8.33;

let ws;
let nextId = 1;
const pending = new Map();

function rpc(method, params = {}) {
  const id = String(nextId++);
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      pending.delete(id);
      reject(new Error(`rpc timeout: ${method}`));
    }, 30000);
    pending.set(id, {
      resolve: (v) => { clearTimeout(timer); resolve(v); },
      reject: (e) => { clearTimeout(timer); reject(e); },
    });
    ws.send(JSON.stringify({ jsonrpc: '2.0', id, method, params }));
  });
}

async function connect() {
  ws = new WebSocket(WS);
  await new Promise((res, rej) => {
    ws.addEventListener('open', res);
    ws.addEventListener('error', () => rej(new Error('ws error')));
  });
  ws.addEventListener('message', (ev) => {
    const msg = JSON.parse(ev.data);
    if (msg.id && pending.has(String(msg.id))) {
      const p = pending.get(String(msg.id));
      pending.delete(String(msg.id));
      if (msg.error) p.reject(new Error(JSON.stringify(msg.error)));
      else p.resolve(msg.result);
    }
  });
}

function adb(args) {
  try {
    execFileSync('adb', [...ADB, ...args], { stdio: 'ignore', timeout: 30000 });
  } catch {
    // 手势被打断不影响采样
  }
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const tap = (x, y) => adb(['shell', 'input', 'tap', String(x), String(y)]);
const swipe = (x1, y1, x2, y2, ms = 400) =>
  adb(['shell', 'input', 'swipe', String(x1), String(y1), String(x2), String(y2), String(ms)]);

async function startRecord() {
  await rpc('setVMTimelineFlags', { recordedStreams: ['Dart', 'Embedder', 'GC', 'API'] });
  await rpc('clearVMTimeline');
}

async function stopRecord() {
  return rpc('getVMTimeline');
}

function pct(sorted, p) {
  if (!sorted.length) return 0;
  const i = Math.min(sorted.length - 1, Math.max(0, Math.ceil((p / 100) * sorted.length) - 1));
  return sorted[i];
}

// 把 b/e 配对成区间。同一 (tid,name,id) 上后进先出。
function intervals(events, name) {
  const stacks = new Map();
  const out = [];
  for (const e of events) {
    if (e.name !== name) continue;
    const key = e.id != null ? `${name}|${e.id}` : `${name}|${e.tid}`;
    const ph = String(e.ph || '').toLowerCase();
    if (ph === 'b') {
      const st = stacks.get(key) || [];
      st.push(e);
      stacks.set(key, st);
    } else if (ph === 'e' || ph === 'f') {
      const st = stacks.get(key);
      if (!st || !st.length) continue;
      const b = st.pop();
      out.push({ start: b.ts, dur: (e.ts - b.ts) / 1000, tid: b.tid });
    }
  }
  return out;
}

function summarize(name, list) {
  const d = list.map((x) => x.dur).sort((a, b) => a - b);
  const avg = d.reduce((a, b) => a + b, 0) / (d.length || 1);
  return {
    n: d.length,
    avg: +avg.toFixed(2),
    p50: +pct(d, 50).toFixed(2),
    p90: +pct(d, 90).toFixed(2),
    p95: +pct(d, 95).toFixed(2),
    p99: +pct(d, 99).toFixed(2),
    max: +Math.max(0, ...d).toFixed(2),
    over: d.filter((x) => x > BUDGET).length,
  };
}

function rasterBreakdown(trace) {
  const names = new Map();
  for (const e of trace) {
    if (e.name === 'thread_name' && e.args && e.args.name) names.set(e.tid, e.args.name);
  }
  const rasterTids = new Set([...names.entries()].filter(([, n]) => /raster/i.test(n)).map(([tid]) => tid));
  const stacks = new Map();
  const agg = new Map();
  for (const e of trace) {
    if (!rasterTids.has(e.tid)) continue;
    if (String(e.ph || '').toLowerCase() === 'b') {
      const st = stacks.get(e.tid) || [];
      st.push(e);
      stacks.set(e.tid, st);
    } else if (['e', 'f'].includes(String(e.ph || '').toLowerCase())) {
      const st = stacks.get(e.tid);
      if (!st || !st.length) continue;
      const b = st.pop();
      const dur = (e.ts - b.ts) / 1000;
      const a = agg.get(b.name) || { n: 0, total: 0, max: 0 };
      a.n++; a.total += dur; a.max = Math.max(a.max, dur);
      agg.set(b.name, a);
    }
  }
  return [...agg.entries()].sort((x, y) => y[1].total - x[1].total).slice(0, 14)
    .map(([name, v]) => ({ name, n: v.n, total: +v.total.toFixed(1), avg: +(v.total / v.n).toFixed(2), max: +v.max.toFixed(2) }));
}

function analyze(trace) {
  // 每帧的 UI 与 raster 区间：UI 取 Dart 线程 Frame，raster 取 raster 线程的 GPU 绘制段
  const build = intervals(trace, 'Frame');
  let raster = intervals(trace, 'GPURasterizer::Draw');
  if (!raster.length) raster = intervals(trace, 'Rasterizer::DrawToSurfaces');
  const n = Math.min(build.length, raster.length);
  build.sort((a, b) => a.start - b.start);
  raster.sort((a, b) => a.start - b.start);
  // 按时间就近配对：每个 raster 区间找时间上最接近且未用过的 build
  const used = new Set();
  const frames = [];
  for (const r of raster) {
    let best = -1;
    let bestD = Infinity;
    for (let i = 0; i < build.length; i++) {
      if (used.has(i)) continue;
      const d = Math.abs(build[i].start - r.start);
      if (d < bestD) { bestD = d; best = i; }
    }
    if (best >= 0) { used.add(best); frames.push({ build: build[best].dur, raster: r.dur, start: build[best].start }); }
  }
  const janky = frames.filter((f) => f.build > BUDGET || f.raster > BUDGET);
  const b = summarize('build', frames.map((f) => ({ dur: f.build })));
  const r = summarize('raster', frames.map((f) => ({ dur: f.raster })));
  // 全部线程按 B/E 配对，汇总各段耗时（嵌套段各自计数）
  const agg = new Map();
  const stacksAll = new Map();
  for (const e of trace) {
    if (String(e.ph || '').toLowerCase() === 'b') {
      const st = stacksAll.get(e.tid) || [];
      st.push(e);
      stacksAll.set(e.tid, st);
    } else if (['e', 'f'].includes(String(e.ph || '').toLowerCase())) {
      const st = stacksAll.get(e.tid);
      if (!st || !st.length) continue;
      const beg = st.pop();
      const key = `${beg.name}|${beg.cat || ''}`;
      const a = agg.get(key) || { n: 0, total: 0, max: 0 };
      a.n++; a.total += (e.ts - beg.ts) / 1000; a.max = Math.max(a.max, (e.ts - beg.ts) / 1000);
      agg.set(key, a);
    }
  }
  const hot = [...agg.entries()].sort((x, y) => y[1].total - x[1].total).slice(0, 18)
    .map(([k, v]) => ({ name: k, n: v.n, total: +v.total.toFixed(1), avg: +(v.total / v.n).toFixed(2), max: +v.max.toFixed(2) }));
  // 帧间隔（按 build 起点）
  const starts = frames.map((f) => f.start).sort((x, y) => x - y);
  const gaps = [];
  for (let i = 1; i < starts.length; i++) gaps.push((starts[i] - starts[i - 1]) / 1000);
  const gp = gaps.sort((x, y) => x - y);
  return {
    frames: frames.length,
    seconds: +((starts[starts.length - 1] - starts[0]) / 1e6).toFixed(2),
    fps: +((frames.length / Math.max(0.001, (starts[starts.length - 1] - starts[0]) / 1e6))).toFixed(1),
    gap: { p50: +pct(gp, 50).toFixed(2), p95: +pct(gp, 95).toFixed(2), max: +Math.max(0, ...gp).toFixed(2) },
    build: b,
    raster: r,
    jankyRate: +((janky.length / (frames.length || 1)) * 100).toFixed(1),
    worst: frames.slice().sort((x, y) => (y.build + y.raster) - (x.build + x.raster)).slice(0, 8)
      .map((f) => ({ build: +f.build.toFixed(2), raster: +f.raster.toFixed(2) })),
    hotspots: hot,
    rasterTop: rasterBreakdown(trace),
  };
}

async function uiDump() {
  adb(['shell', 'uiautomator', 'dump', '/sdcard/ui.xml']);
  try {
    execFileSync('adb', [...ADB, 'pull', '/sdcard/ui.xml', '.tmp/ui-live.xml'], { stdio: 'ignore' });
  } catch {
    // dump 失败时按找不到处理
  }
}

function findText(label) {
  for (let attempt = 0; attempt < 2; attempt++) {
    uiDump();
    try {
      const out = execFileSync('python', [join(HERE, 'find_text.py'), label, '.tmp/ui-live.xml'], { stdio: ['ignore', 'pipe', 'ignore'] })
        .toString().trim();
      if (!out || out === 'none') continue;
      const [x, y] = out.split(/\s+/).map(Number);
      if (Number.isFinite(x)) return [x, y];
    } catch {
      // 再试一次
    }
  }
  return null;
}

function isForeground() {
  try {
    const out = execFileSync('adb', [...ADB, 'shell', 'dumpsys', 'window'], { encoding: 'utf8', timeout: 8000 });
    return out.includes('com.zhixin.app/com.zhixin.app.MainActivity');
  } catch {
    return false;
  }
}

async function ensureForeground() {
  if (isForeground()) return;
  adb(['shell', 'am', 'start', '-n', 'com.zhixin.app/.MainActivity']);
  await sleep(1600);
}

async function tapText(label) {
  const p = findText(label);
  if (!p) return false;
  tap(p[0], p[1]);
  await sleep(700);
  return true;
}

async function ensureHome() {
  for (let i = 0; i < 3; i++) {
    if (await tapText('现在')) return;
    adb(['shell', 'am', 'start', '-n', 'com.zhixin.app/.MainActivity']);
    await sleep(1600);
  }
  adb(['shell', 'input', 'keyevent', '4']);
  await sleep(700);
  await tapText('现在');
}

// 逐级返回，直到看见底栏再点“现在”，避免在底栏根页按返回退出应用
async function resetHome() {
  await ensureForeground();
  for (let i = 0; i < 5; i++) {
    const p = findText('现在');
    if (p) {
      tap(p[0], p[1]);
      await sleep(700);
      return;
    }
    adb(['shell', 'input', 'keyevent', '4']);
    await sleep(650);
  }
  adb(['shell', 'am', 'start', '-n', 'com.zhixin.app/.MainActivity']);
  await sleep(1600);
  await tapText('现在');
}

async function openRecords() {
  await resetHome();
  await tapText('记录');
  await sleep(500);
  await tapText('学习记录');
  await sleep(800);
}

async function openPlan() {
  await resetHome();
  await tapText('安排');
  await sleep(1100);
}

async function openMine() {
  await resetHome();
  await tapText('我的');
  await sleep(900);
}

async function openMineScrolled() {
  await openMine();
  swipe(636, 2200, 636, 1200, 350);
  await sleep(700);
}

async function openSettings() {
  await openMine();
  for (let i = 0; i < 4; i++) {
    const p = findText('设置');
    if (p) { tap(p[0], p[1]); await sleep(1500); return; }
    swipe(636, 2100, 636, 900, 350);
    await sleep(600);
  }
}

async function openSettingsBottom() {
  await openSettings();
  for (let i = 0; i < 3; i++) {
    swipe(636, 2100, 636, 1000, 350);
    await sleep(600);
  }
}

const scenarios = {
  // 底栏切换：现在 → 记录 → 安排 → 我的 → 现在
  tabs: {
    run: async () => {
      for (const label of ['记录', '安排', '我的', '现在']) { await tapText(label); await sleep(500); }
    },
  },
  // 首页上下拖动
  home: {
    prepare: ensureHome,
    run: async () => {
      for (let i = 0; i < 4; i++) { swipe(636, 1800, 636, 700, 300); await sleep(200); }
      for (let i = 0; i < 4; i++) { swipe(636, 700, 636, 1800, 300); await sleep(200); }
    },
  },
  // 记录列表滚动
  records: {
    prepare: openRecords,
    run: async () => {
      for (let i = 0; i < 5; i++) { swipe(636, 1900, 636, 700, 280); await sleep(160); }
      for (let i = 0; i < 3; i++) { swipe(636, 700, 636, 1900, 280); await sleep(160); }
    },
  },
  // 打开一条讨论，滚动长消息
  discussion: {
    prepare: async () => {
      await openRecords();
      await tapText('背包问题');
      await sleep(1800);
    },
    run: async () => {
      for (let i = 0; i < 5; i++) { swipe(636, 900, 636, 2100, 320); await sleep(200); }
      for (let i = 0; i < 4; i++) { swipe(636, 2100, 636, 900, 320); await sleep(200); }
    },
  },
  // 材料列表滚动
  materials: {
    prepare: async () => {
      await openRecords();
      await tapText('材料');
      await sleep(900);
    },
    run: async () => {
      for (let i = 0; i < 6; i++) { swipe(636, 2000, 636, 800, 300); await sleep(160); }
      for (let i = 0; i < 3; i++) { swipe(636, 800, 636, 2000, 300); await sleep(160); }
    },
  },
  // 材料详情：滚动正文
  materialdetail: {
    prepare: async () => {
      await openRecords();
      await tapText('材料');
      await sleep(900);
      await tapText('特征值');
      await sleep(1600);
    },
    run: async () => {
      for (let i = 0; i < 6; i++) { swipe(636, 2100, 636, 800, 300); await sleep(160); }
      for (let i = 0; i < 3; i++) { swipe(636, 800, 636, 2100, 300); await sleep(160); }
    },
  },
  // 安排页滚动
  plan: {
    prepare: openPlan,
    run: async () => {
      for (let i = 0; i < 5; i++) { swipe(636, 1900, 636, 800, 300); await sleep(180); }
      for (let i = 0; i < 3; i++) { swipe(636, 800, 636, 1900, 300); await sleep(180); }
    },
  },
  // 我的 → 设置，滚动设置页
  settings: {
    prepare: openSettings,
    run: async () => {
      for (let i = 0; i < 5; i++) { swipe(636, 2000, 636, 800, 260); await sleep(150); }
      for (let i = 0; i < 3; i++) { swipe(636, 800, 636, 2000, 260); await sleep(150); }
    },
  },
  // 我的 → 学习记忆列表
  memory: {
    prepare: async () => {
      await openMine();
      await tapText('学习记忆');
      await sleep(1500);
    },
    run: async () => {
      for (let i = 0; i < 4; i++) { swipe(636, 2000, 636, 800, 300); await sleep(180); }
    },
  },
  // 安排页分段滑块：慢速拖动“事项 ↔ 目标”
  segment: {
    prepare: openPlan,
    run: async () => {
      const p = findText('事项');
      const q = findText('目标');
      if (p && q) {
        swipe(p[0], p[1], q[0], q[1], 900); await sleep(600);
        swipe(q[0], q[1], p[0], p[1], 900); await sleep(600);
      }
      await tapText('目标'); await sleep(600);
      await tapText('事项'); await sleep(600);
    },
  },
  // 记录页推入讨论页（路由过渡）
  pushdetail: {
    prepare: openRecords,
    run: async () => {
      await tapText('背包问题'); await sleep(1600);
      adb(['shell', 'input', 'keyevent', '4']); await sleep(900);
      await tapText('背包问题'); await sleep(1400);
    },
  },
  // 记录卡片长按菜单
  longpress: {
    prepare: openRecords,
    run: async () => {
      const p = findText('背包问题');
      if (p) { adb(['shell', 'input', 'swipe', String(p[0]), String(p[1]), String(p[0]), String(p[1]), '900']); }
      await sleep(1400);
      adb(['shell', 'input', 'keyevent', '4']); await sleep(800);
    },
  },
  // 记录筛选菜单（玻璃浮层）
  filter: {
    prepare: openRecords,
    run: async () => {
      await tapText('筛选学习记录'); await sleep(1300);
      adb(['shell', 'input', 'keyevent', '4']); await sleep(900);
    },
  },
  // 只测推入：记录 → 讨论
  pushonly: {
    prepare: openRecords,
    run: async () => {
      await tapText('背包问题'); await sleep(1400);
    },
  },
  // 只测退出：讨论 → 记录（推入在 prepare 里完成）
  poponly: {
    prepare: async () => {
      await openRecords();
      await tapText('背包问题');
      await sleep(1800);
    },
    run: async () => {
      adb(['shell', 'input', 'keyevent', '4']); await sleep(1200);
    },
  },
  // 只测长按菜单打开
  menuopen: {
    prepare: openRecords,
    run: async () => {
      const p = findText('背包问题');
      if (p) { adb(['shell', 'input', 'swipe', String(p[0]), String(p[1]), String(p[0]), String(p[1]), '900']); }
      await sleep(1300);
    },
  },
  // 二级页面打开：登录页
  login: {
    prepare: openMine,
    run: async () => { await tapText('登录'); await sleep(1600); },
  },
  // 二级页面打开：关于
  about: {
    prepare: openMineScrolled,
    run: async () => { await tapText('关于'); await sleep(1300); },
  },
  // 二级页面打开：对话与学习风格面板
  persona: {
    prepare: openMine,
    run: async () => { await tapText('对话与学习风格'); await sleep(1400); },
  },
  // 二级页面打开：反馈
  feedback: {
    prepare: openMine,
    run: async () => { await tapText('反馈'); await sleep(1400); },
  },
  // 二级页面打开：语义索引设置（先进入开发者模式）
  embedding: {
    prepare: async () => {
      await openSettingsBottom();
      await tapText('开发者模式'); await sleep(1400);
    },
    run: async () => { await tapText('语义索引'); await sleep(1500); },
  },
  // 二级页面打开：开发者模式（模型与密钥）
  devmode: {
    prepare: openSettingsBottom,
    run: async () => { await tapText('开发者模式'); await sleep(1600); },
  },
  // 二级页面打开：用户须知（长文档）
  legal: {
    prepare: openSettingsBottom,
    run: async () => { await tapText('用户须知'); await sleep(1500); },
  },
  // 二级页面打开：学习页
  study: {
    prepare: resetHome,
    run: async () => { await tapText('开始学习'); await sleep(2200); },
  },
};


async function main() {
  const cmd = process.argv[2] || 'probe';
  if (cmd === 'where') {
    const p = findText(process.argv[3]);
    console.log(p ? p.join(' ') : 'none');
    return;
  }
  if (cmd === 'report') {
    const t = JSON.parse(readFileSync(process.argv[3], 'utf8'));
    console.log(JSON.stringify(analyze(t.traceEvents), null, 2));
    return;
  }
  await connect();
  const vm = await rpc('getVM');
  if (cmd === 'probe') {
    console.log(JSON.stringify({ isolates: vm.isolates.map((i) => i.name) }, null, 2));
    ws.close();
    return;
  }
  const fn = scenarios[cmd];
  if (!fn) throw new Error('unknown scenario ' + cmd);
  const seconds = Number(process.argv[3] || 9);
  await ensureForeground();
  if (fn.prepare) await fn.prepare();
  await startRecord();
  const t0 = Date.now();
  await fn.run();
  const remain = seconds * 1000 - (Date.now() - t0);
  if (remain > 0) await sleep(remain);
  const t = await stopRecord();
  writeFileSync(`.tmp/timeline-${cmd}.json`, JSON.stringify(t));
  console.log(JSON.stringify(analyze(t.traceEvents), null, 2));
  ws.close();
}

main().catch((e) => { console.error(e && e.message || e); process.exit(1); });
