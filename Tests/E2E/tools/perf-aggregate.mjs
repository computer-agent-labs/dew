#!/usr/bin/env node
// Aggregates the perf suite's results.json of several launches (run1…runN) into one JSON + markdown summary.
// Per metric: single values → median / p95 / min / max across runs; sampled metrics → median of the per-run p50,
// p95 of the pooled per-run p95 values (conservative), plus min/max. Usage (from scripts/run-perf.sh):
//   node perf-aggregate.mjs --work <dir with run*/results.json> --out <path without extension> [--config Release] …
import fs from 'node:fs';
import path from 'node:path';
import {launchProblems, expectedRuns} from './perf-validation.mjs';

const argv = process.argv.slice(2);
const opt = (k, d) => { const i = argv.indexOf('--' + k); return i >= 0 ? argv[i + 1] : d; };
const work = opt('work');
const out = opt('out');
if (!work || !out) { console.error('usage: --work DIR --out PATH'); process.exit(2); }

const runDirs = fs.readdirSync(work).filter((d) => /^run\d+$/.test(d)).sort((a, b) => Number(a.slice(3)) - Number(b.slice(3)));
const expectedDirs = expectedRuns(opt('runs'), runDirs.map(d => Number(d.slice(3)))).map(n => `run${n}`);
const runs = [];
for (const d of expectedDirs) {
  const f = path.join(work, d, 'results.json');
  if (!fs.existsSync(f)) { runs.push({dir: d, missing: true}); continue; }
  runs.push({dir: d, ...JSON.parse(fs.readFileSync(f, 'utf8'))});
}
for (const r of runs) r.launchProblems = launchProblems(r, path.join(work, r.dir));
const ok = runs.filter((r) => !r.missing);
if (!ok.length) { console.error('no results'); process.exit(2); }

const pct = (arr, p) => {
  const s = arr.filter((x) => Number.isFinite(x)).sort((a, b) => a - b);
  if (!s.length) return null;
  return s[Math.max(0, Math.min(s.length - 1, Math.ceil(p * s.length) - 1))];
};
const round = (v) => (v === null || v === undefined || !Number.isFinite(v) ? null : Math.round(v * 100) / 100);

const metrics = new Map();   // name → {unit, test, values: [], p95s: [], maxes: [], sampled}
const tests = [];
for (const r of ok) {
  for (const t of r.tests) {
    tests.push({run: r.dir, name: t.name, status: t.status, reason: t.reason || null, ms: Math.round(t.durationMs)});
    if (r.launchProblems.length || t.status !== 'passed') continue;
    for (const m of t.metrics || []) {
      if (!metrics.has(m.name)) metrics.set(m.name, {unit: m.unit, test: t.name, values: [], p95s: [], maxes: [], mins: [], sampled: m.p50 !== undefined && m.p50 !== null});
      const e = metrics.get(m.name);
      e.values.push(m.p50 ?? m.value);
      if (m.p95 !== undefined && m.p95 !== null) e.p95s.push(m.p95);
      if (m.max !== undefined && m.max !== null) e.maxes.push(m.max);
      if (m.min !== undefined && m.min !== null) e.mins.push(m.min);
    }
  }
}

const summary = {};
for (const [name, e] of [...metrics.entries()].sort((a, b) => a[0].localeCompare(b[0]))) {
  summary[name] = {
    unit: e.unit, test: e.test, runs: e.values.length, sampled: e.sampled,
    median: round(pct(e.values, 0.5)),
    p95: round(e.sampled ? pct(e.p95s, 0.95) : pct(e.values, 0.95)),
    min: round(Math.min(...(e.sampled && e.mins.length ? e.mins : e.values))),
    max: round(Math.max(...(e.sampled && e.maxes.length ? e.maxes : e.values))),
    perRun: e.values.map(round),
  };
}

const env0 = ok[0].environment;
const result = {
  schema: 1, date: new Date().toISOString(), git: opt('git', null), configuration: opt('config', null),
  engine: env0.engine, engineIsMock: env0.engineIsMock, inProcessGPU: env0.inProcessGPU, hardware: env0.hardware, macOS: env0.macOS,
  loadAverageAtStart: opt('load', null), pausedCEFBuildProcesses: Number(opt('paused', '0')),
  otherDewApps: (opt('other-apps', '') || '').split('\n').filter(Boolean),
  runs: runs.map((r) => ({dir: r.dir, missing: !!r.missing, complete: r.complete ?? false, exitCode: r.exitCode ?? null,
    launchProblems: r.launchProblems, summary: r.summary ?? null, crashReports: r.crashReports ?? []})),
  metrics: summary, tests,
};
fs.writeFileSync(out + '.json', JSON.stringify(result, null, 1));

const md = [];
md.push(`# Dew perf — ${result.date}`, '');
md.push(`- git ${result.git}, ${result.configuration}, engine \`${result.engine}\`${result.engineIsMock ? ' (mock)' : ''}, in-process GPU: ${result.inProcessGPU}`);
md.push(`- ${result.hardware}, macOS ${result.macOS}, load at start ${result.loadAverageAtStart}, paused CEF build processes: ${result.pausedCEFBuildProcesses}`);
md.push(`- runs: ${runs.length} (${runs.filter((r) => !r.missing && r.complete).length} complete)${result.otherDewApps.length ? `, **other Dew apps running: ${result.otherDewApps.length}**` : ''}`);
const bad = tests.filter((t) => t.status !== 'passed');
for (const r of runs) if (r.launchProblems.length) md.push(`- INVALID ${r.dir}: ${r.launchProblems.join('; ')}`);
if (bad.length) md.push(`- non-passing: ${bad.map((t) => `${t.run}/${t.name} (${t.status}${t.reason ? ': ' + t.reason.slice(0, 80) : ''})`).join('; ')}`);
md.push('', '| Metric | median | p95 | min | max | unit | runs |', '|---|---:|---:|---:|---:|---|---:|');
for (const [name, s] of Object.entries(summary)) {
  md.push(`| ${name}${s.sampled ? ' *' : ''} | ${s.median ?? ''} | ${s.p95 ?? ''} | ${s.min ?? ''} | ${s.max ?? ''} | ${s.unit} | ${s.runs} |`);
}
md.push('', '`*` sampled metric: median = median of per-run p50; p95 = p95 of per-run p95; min/max over all samples.');
fs.writeFileSync(out + '.md', md.join('\n') + '\n');
console.log(md.join('\n'));
process.exit(runs.some(r => r.launchProblems.length) ? 1 : 0);
