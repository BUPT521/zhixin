import { readFileSync, readdirSync } from 'node:fs';

const order = ['tabs', 'home', 'records', 'discussion', 'materials', 'materialdetail', 'plan', 'settings', 'memory', 'segment', 'pushdetail', 'longpress', 'filter'];
const rows = [];
for (const f of readdirSync('.tmp')) {
  const m = /^res-([a-z0-9]+)\.json$/.exec(f);
  if (!m) continue;
  let r;
  try { r = JSON.parse(readFileSync('.tmp/' + f, 'utf8')); } catch { continue; }
  if (!r || !r.build || !r.raster) continue;
  rows.push([m[1], r]);
}
const pad = (v, n = 6) => String(v).padStart(n);
console.log(['scene'.padEnd(14), 'frames', 'fps', 'build@50', '@95', '@99', 'max', 'raster@50', '@95', '@99', 'max', 'jank%', 'overR'].map((h) => h.padStart(8)).join(' '));
const seen = new Set();
for (const name of order) {
  const row = rows.find(([n]) => n === name && !seen.has(n));
  if (!row) continue;
  seen.add(name);
  const [n, r] = row;
  console.log([
    n.padEnd(14),
    pad(r.frames, 6), pad(r.fps, 5),
    pad(r.build.p50, 7), pad(r.build.p95, 5), pad(r.build.p99, 5), pad(r.build.max, 5),
    pad(r.raster.p50, 8), pad(r.raster.p95, 4), pad(r.raster.p99, 4), pad(r.raster.max, 5),
    pad(r.jankyRate, 5), pad(r.raster.over, 5),
  ].join(' '));
}
