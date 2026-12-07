// 比较两轮重复采样的中位数：每个场景采了多次（<场景>-<序号>.json），按场景取中位数后再对比。
// 用法：node app/tool/perf/medians.mjs <前目录> <后目录>
import { readFileSync, readdirSync } from 'node:fs';

const [beforeDir, afterDir] = process.argv.slice(2);
if (!beforeDir || !afterDir) {
  console.error('用法：node app/tool/perf/medians.mjs <前目录> <后目录>');
  process.exit(1);
}

const median = (values) => {
  const sorted = values.filter((v) => Number.isFinite(v)).sort((a, b) => a - b);
  if (!sorted.length) return NaN;
  const mid = Math.floor(sorted.length / 2);
  return sorted.length % 2 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2;
};
const jank = (r) => (r.frames ? ((r.build.over + r.raster.over) / r.frames) * 100 : NaN);

function collect(dir) {
  const groups = new Map();
  for (const file of readdirSync(dir)) {
    const match = /^(.+)-(\d+)\.json$/.exec(file);
    if (!match) continue;
    let data;
    try { data = JSON.parse(readFileSync(`${dir}/${file}`, 'utf8')); } catch { continue; }
    if (!data || !data.raster) continue;
    if (!groups.has(match[1])) groups.set(match[1], []);
    groups.get(match[1]).push(data);
  }
  const summary = new Map();
  for (const [name, samples] of groups) {
    summary.set(name, {
      n: samples.length,
      frames: median(samples.map((s) => s.frames)),
      buildP95: median(samples.map((s) => s.build.p95)),
      buildMax: median(samples.map((s) => s.build.max)),
      buildOver: median(samples.map((s) => s.build.over)),
      rasterP50: median(samples.map((s) => s.raster.p50)),
      rasterP95: median(samples.map((s) => s.raster.p95)),
      rasterMax: median(samples.map((s) => s.raster.max)),
      rasterOver: median(samples.map((s) => s.raster.over)),
      jank: median(samples.map(jank)),
    });
  }
  return summary;
}

const before = collect(beforeDir);
const after = collect(afterDir);
const order = ['pushonly', 'poponly', 'menuopen', 'longpress', 'login', 'persona', 'legal', 'study', 'tabs', 'home'];
const names = [...new Set([...before.keys(), ...after.keys()])].sort((a, b) => {
  const ia = order.indexOf(a);
  const ib = order.indexOf(b);
  return (ia < 0 ? 99 : ia) - (ib < 0 ? 99 : ib) || a.localeCompare(b);
});

// 表格里写“改动后的值（差值）”；绝对值相同时差值为 0。
const pair = (a, b, fmt = (v) => v.toFixed(2)) =>
  !Number.isFinite(a) || !Number.isFinite(b) ? '—' : `${fmt(b)}（${b - a >= 0 ? '+' : ''}${(b - a).toFixed(2)}）`;

console.log('| 场景 | 次数 | 帧数 | UI P95 | UI 最大 | 光栅 P50 | 光栅 P95 | 光栅最大 | 光栅超预算 | 掉帧率 |');
console.log('|---|---|---|---|---|---|---|---|---|---|');
for (const name of names) {
  const a = before.get(name);
  const b = after.get(name);
  if (!a || !b) continue;
  console.log(
    `| ${name} | ${a.n}→${b.n} | ${a.frames}→${b.frames} | ${pair(a.buildP95, b.buildP95)} | ${pair(a.buildMax, b.buildMax)} | ${pair(a.rasterP50, b.rasterP50)} | ${pair(a.rasterP95, b.rasterP95)} | ${pair(a.rasterMax, b.rasterMax)} | ${a.rasterOver}→${b.rasterOver} | ${a.jank.toFixed(1)}%→${b.jank.toFixed(1)}% |`,
  );
}
