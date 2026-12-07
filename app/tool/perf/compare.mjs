// 对比两轮界面性能采样结果（perf.mjs 输出的 JSON），按场景打印前后数值与差值。
// 用法：node app/tool/perf/compare.mjs <前目录> <后目录> [场景名...]
import { readFileSync, existsSync } from 'node:fs';

const beforeDir = process.argv[2];
const afterDir = process.argv[3];
const scenarios = process.argv.slice(4);
if (!beforeDir || !afterDir) {
  console.error('用法：node app/tool/perf/compare.mjs <前目录> <后目录> [场景名...]');
  process.exit(1);
}

const order = scenarios.length
  ? scenarios
  : ['tabs', 'home', 'records', 'discussion', 'materials', 'materialdetail', 'plan', 'settings', 'memory', 'segment', 'pushdetail', 'longpress', 'filter', 'menuopen', 'pushonly', 'poponly', 'login', 'dataversion', 'about', 'persona', 'plugins', 'feedback', 'embedding', 'legal', 'study'];

const load = (dir, name) => {
  const path = `${dir}/${name}.json`;
  if (!existsSync(path)) return null;
  try { return JSON.parse(readFileSync(path, 'utf8')); } catch { return null; }
};
const num = (v) => (typeof v === 'number' ? v : NaN);
const cell = (a, b) => {
  if (!Number.isFinite(a) || !Number.isFinite(b)) return '—';
  const diff = b - a;
  const sign = diff > 0 ? '+' : '';
  return `${b.toFixed(2)} (${sign}${diff.toFixed(2)})`;
};
const pct = (v) => (Number.isFinite(v) ? `${v.toFixed(1)}%` : '—');
const jank = (r) => {
  const j = r.frames ? ((r.build.over + r.raster.over) / r.frames) * 100 : NaN;
  return Number.isFinite(j) ? j : NaN;
};

console.log('| 场景 | 帧数 | UI 最大 | 光栅 P50 | 光栅 P95 | 光栅最大 | UI 超预算 | 光栅超预算 | 掉帧率 |');
console.log('|---|---|---|---|---|---|---|---|---|');
for (const name of order) {
  const a = load(beforeDir, name);
  const b = load(afterDir, name);
  if (!a || !b) continue;
  console.log(`| ${name} | ${a.frames}→${b.frames} | ${cell(a.build.max, b.build.max)} | ${cell(a.raster.p50, b.raster.p50)} | ${cell(a.raster.p95, b.raster.p95)} | ${cell(a.raster.max, b.raster.max)} | ${a.build.over}→${b.build.over} | ${a.raster.over}→${b.raster.over} | ${pct(jank(a))}→${pct(jank(b))} |`);
}

// 合计：只统计两轮都采到的场景，回答“这一轮整体有没有变好”。
const rows = order.map((name) => [load(beforeDir, name), load(afterDir, name)]).filter(([a, b]) => a && b);
if (rows.length) {
  const avgRasterP95Before = rows.reduce((s, [a]) => s + a.raster.p95, 0) / rows.length;
  const avgRasterP95After = rows.reduce((s, [, b]) => s + b.raster.p95, 0) / rows.length;
  const overBefore = rows.reduce((s, [a]) => s + a.raster.over, 0);
  const overAfter = rows.reduce((s, [, b]) => s + b.raster.over, 0);
  console.log(`\n| 合计（${rows.length} 个场景） | 光栅 P95 均值 | ${avgRasterP95Before.toFixed(2)}→${avgRasterP95After.toFixed(2)} | 光栅超预算帧 | ${overBefore}→${overAfter} |\n`);
}
