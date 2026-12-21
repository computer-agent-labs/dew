#!/usr/bin/env node
// Aggregates alternating A/B perf results (<nameA>-run1..N, <nameB>-run1..N) into one JSON + Markdown summary.
// Per arm and metric: median, min-max, and B vs A delta across valid runs, plus per-run breakdown.
// Usage (from scripts/run-perf.sh):
//   node perf-ab-aggregate.mjs --work <dir> --out <path without extension> --name-a main --name-b pr --runs 3 ...
import fs from 'node:fs';
import path from 'node:path';
import {launchProblems, expectedRuns} from './perf-validation.mjs';

const argv = process.argv.slice(2);
const opt = (k, d = null) => {
  const i = argv.indexOf('--' + k);
  return i >= 0 && i + 1 < argv.length ? argv[i + 1] : d;
};

const work = opt('work');
const out = opt('out');
const nameA = opt('name-a', 'a');
const nameB = opt('name-b', 'b');
if (!work || !out || !nameA || !nameB || nameA === nameB) {
  console.error('usage: --work DIR --out PATH --name-a A --name-b B [--runs N] ...');
  process.exit(2);
}

const discoverNumbers = (arm) => {
  const prefix = `${arm}-run`;
  return fs.readdirSync(work)
    .filter((d) => d.startsWith(prefix) && /^\d+$/.test(d.slice(prefix.length)))
    .map((d) => Number(d.slice(prefix.length)))
    .sort((a, b) => a - b);
};

const discovered = Array.from(new Set([...discoverNumbers(nameA), ...discoverNumbers(nameB)])).sort((a, b) => a - b);
const roundNumbers = expectedRuns(opt('runs') ?? undefined, discovered);

const median = (arr) => {
  const s = arr.filter((x) => Number.isFinite(x)).sort((a, b) => a - b);
  if (!s.length) return null;
  const m = Math.floor(s.length / 2);
  return s.length % 2 === 1 ? s[m] : (s[m - 1] + s[m]) / 2;
};

const round = (v) => (v === null || v === undefined || !Number.isFinite(v) ? null : Math.round(v * 100) / 100);

const fmtNum = (v) => {
  if (v === null || v === undefined || !Number.isFinite(v)) return '–';
  if (Number.isInteger(v) && Math.abs(v) < 1e6) return String(v);
  if (Math.abs(v) >= 100) return v.toFixed(0);
  if (Math.abs(v) < 10) return v.toFixed(2);
  return v.toFixed(1);
};

const fmtSpread = (s) => {
  if (!s || s.median === null) return '–';
  return `${fmtNum(s.median)} (${fmtNum(s.min)}–${fmtNum(s.max)})`;
};

const fmtDelta = (deltaAbs, deltaPct) => {
  if (deltaAbs === null) return '–';
  const signAbs = deltaAbs > 0 ? '+' : '';
  if (deltaPct === null) {
    return deltaAbs === 0 ? '0' : `${signAbs}${fmtNum(deltaAbs)}`;
  }
  if (Math.abs(deltaPct) < 0.05 && Math.abs(deltaAbs) < 0.005) return '0%';
  const signPct = deltaPct > 0 ? '+' : '';
  return `${signPct}${deltaPct.toFixed(1)}% (${signAbs}${fmtNum(deltaAbs)})`;
};

const armData = {};
const allTests = [];
let firstEnv = null;
let anyValidRun = false;

for (const arm of [nameA, nameB]) {
  const runs = [];
  for (const n of roundNumbers) {
    const dir = `${arm}-run${n}`;
    const full = path.join(work, dir);
    const f = path.join(full, 'results.json');
    if (!fs.existsSync(f)) {
      runs.push({round: n, dir, missing: true, launchProblems: ['missing results']});
      continue;
    }
    let parsed;
    try {
      parsed = JSON.parse(fs.readFileSync(f, 'utf8'));
      if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) throw new Error('not an object');
    } catch {
      runs.push({round: n, dir, missing: false, complete: false, exitCode: null, launchProblems: ['invalid results.json']});
      continue;
    }
    const problems = launchProblems(parsed, full);
    if (!firstEnv && parsed.environment) firstEnv = parsed.environment;
    if (!problems.length) anyValidRun = true;
    runs.push({round: n, dir, ...parsed, launchProblems: problems});
  }
  armData[arm] = runs;
}

if (!firstEnv && !anyValidRun) {
  const hasAnyResults = [nameA, nameB].some((arm) => armData[arm].some((r) => !r.missing));
  if (!hasAnyResults) {
    console.error('no results');
    process.exit(2);
  }
}

// Collect metrics per arm and per run.
// metricMeta: name -> {unit, test, sampled, hasP99}
const metricMeta = new Map();
const perRunMetrics = {
  [nameA]: new Map(), // round -> Map(metricName -> {value} or {p50, p95, p99, min, max})
  [nameB]: new Map(),
};

for (const arm of [nameA, nameB]) {
  for (const r of armData[arm]) {
    const mMap = new Map();
    perRunMetrics[arm].set(r.round, mMap);
    if (r.missing) continue;
    for (const t of r.tests || []) {
      allTests.push({
        arm, run: r.dir, round: r.round, name: t.name, status: t.status,
        reason: t.reason || null, ms: Math.round(t.durationMs ?? 0),
      });
      if (r.launchProblems.length || t.status !== 'passed') continue;
      for (const m of t.metrics || []) {
        const sampled = m.p50 !== undefined && m.p50 !== null;
        let key = m.name;
        if (mMap.has(key)) {
          key = `${m.name} (${t.name || '?'})`;
          let dup = 2;
          while (mMap.has(key)) {
            key = `${m.name} (${t.name || '?'} #${dup++})`;
          }
        }
        if (!metricMeta.has(key)) {
          metricMeta.set(key, {unit: m.unit || '', test: t.name, sampled, hasP99: false});
        }
        const meta = metricMeta.get(key);
        if (sampled) {
          const entry = {
            p50: m.p50,
            p95: m.p95 ?? null,
            p99: m.p99 ?? null,
            min: m.min ?? null,
            max: m.max ?? null,
          };
          if (entry.p99 !== null) meta.hasP99 = true;
          mMap.set(key, entry);
        } else {
          mMap.set(key, {value: m.value ?? null});
        }
      }
    }
  }
}

const summarizeVals = (vals) => {
  const clean = vals.filter((x) => Number.isFinite(x));
  if (!clean.length) return {median: null, min: null, max: null, runs: 0, perRun: vals.map(round)};
  return {
    median: round(median(clean)),
    min: round(Math.min(...clean)),
    max: round(Math.max(...clean)),
    runs: clean.length,
    perRun: vals.map(round),
  };
};

const metricsSummary = {};
const sortedMetricNames = [...metricMeta.keys()].sort((a, b) => a.localeCompare(b));
for (const name of sortedMetricNames) {
  const meta = metricMeta.get(name);
  const statKeys = meta.sampled
    ? (meta.hasP99 ? ['p50', 'p95', 'p99', 'max'] : ['p50', 'p95', 'max'])
    : ['value'];
  const stats = {};
  for (const stat of statKeys) {
    const valsA = roundNumbers.map((n) => perRunMetrics[nameA].get(n)?.get(name)?.[stat] ?? null);
    const valsB = roundNumbers.map((n) => perRunMetrics[nameB].get(n)?.get(name)?.[stat] ?? null);
    if (valsA.every((x) => x === null) && valsB.every((x) => x === null)) continue;
    const sumA = summarizeVals(valsA);
    const sumB = summarizeVals(valsB);
    let deltaAbs = null;
    let deltaPct = null;
    if (sumA.median !== null && sumB.median !== null) {
      deltaAbs = round(sumB.median - sumA.median);
      deltaPct = sumA.median !== 0 ? round(((sumB.median - sumA.median) / sumA.median) * 100) : null;
    }
    stats[stat] = {a: sumA, b: sumB, deltaAbs, deltaPct};
  }
  metricsSummary[name] = {
    unit: meta.unit,
    test: meta.test,
    sampled: meta.sampled,
    stats,
  };
}

const armSummary = (arm, role, appPath, sha, mode, commit) => ({
  role,
  app: appPath || null,
  executableSHA: sha || null,
  compileMode: mode || 'unknown',
  commit: commit || null,
  runs: armData[arm].map((r) => ({
    round: r.round,
    dir: r.dir,
    missing: !!r.missing,
    complete: r.complete ?? false,
    exitCode: r.exitCode ?? null,
    launchProblems: r.launchProblems,
    summary: r.summary ?? null,
    crashReports: r.crashReports ?? [],
  })),
});

const env0 = firstEnv || {};
const result = {
  schema: 2,
  mode: 'ab',
  date: new Date().toISOString(),
  git: opt('git'),
  configuration: opt('config'),
  only: opt('only') || null,
  order: opt('order', 'ab'),
  roundCount: roundNumbers.length,
  armNames: [nameA, nameB],
  engine: env0.engine ?? null,
  engineIsMock: env0.engineIsMock ?? null,
  inProcessGPU: env0.inProcessGPU ?? null,
  hardware: env0.hardware ?? null,
  macOS: env0.macOS ?? null,
  loadAverageAtStart: opt('load'),
  pausedCEFBuildProcesses: Number(opt('paused', '0')),
  otherDewApps: (opt('other-apps', '') || '').split('\n').filter(Boolean),
  arms: {
    [nameA]: armSummary(nameA, 'A', opt('app-a'), opt('sha-a'), opt('mode-a'), opt('commit-a')),
    [nameB]: armSummary(nameB, 'B', opt('app-b'), opt('sha-b'), opt('mode-b'), opt('commit-b')),
  },
  metrics: metricsSummary,
  tests: allTests,
};

fs.writeFileSync(out + '.json', JSON.stringify(result, null, 1) + '\n');

const md = [];
md.push(`# Dew perf A/B: ${nameA} (A) vs ${nameB} (B), ${roundNumbers.length} round(s)${result.only ? `, only \`${result.only}\`` : ''}`, '');
md.push(`- date ${result.date}, git ${result.git ?? '?'}, ${result.configuration ?? '?'}, order \`${result.order}\``);
if (firstEnv) {
  md.push(`- engine \`${result.engine}\`${result.engineIsMock ? ' (mock)' : ''}, in-process GPU: ${result.inProcessGPU}, ${result.hardware}, macOS ${result.macOS}`);
}
md.push(`- load at start ${result.loadAverageAtStart ?? '?'}, paused CEF build processes: ${result.pausedCEFBuildProcesses}${result.otherDewApps.length ? `, **other Dew apps running: ${result.otherDewApps.length}**` : ''}`);

const appsFile = path.join(work, 'apps.txt');
if (fs.existsSync(appsFile)) {
  md.push('', '```', fs.readFileSync(appsFile, 'utf8').trim(), '```');
}

md.push('');
for (const arm of [nameA, nameB]) {
  const runs = armData[arm];
  const validCount = runs.filter((r) => !r.launchProblems.length).length;
  md.push(`- ${arm}: ${validCount}/${runs.length} valid run(s)`);
  for (const r of runs) {
    if (r.launchProblems.length) md.push(`  - INVALID ${r.dir}: ${r.launchProblems.join('; ')}`);
  }
}
const badTests = allTests.filter((t) => t.status !== 'passed');
if (badTests.length) {
  md.push(`- non-passing: ${badTests.map((t) => `${t.run}/${t.name} (${t.status}${t.reason ? ': ' + t.reason.slice(0, 80) : ''})`).join('; ')}`);
}

md.push('', 'Each cell: median across that arm\'s valid runs, `(min–max)`. Per-run numbers follow.', '');
md.push(`| metric | stat | unit | ${nameA} | ${nameB} | B vs A |`);
md.push('|---|---|---|---:|---:|---:|');
for (const name of sortedMetricNames) {
  const m = metricsSummary[name];
  for (const [stat, entry] of Object.entries(m.stats)) {
    md.push(`| ${name} | ${stat} | ${m.unit} | ${fmtSpread(entry.a)} | ${fmtSpread(entry.b)} | ${fmtDelta(entry.deltaAbs, entry.deltaPct)} |`);
  }
}

md.push('', '## Per run');
for (const arm of [nameA, nameB]) {
  for (const r of armData[arm]) {
    const statuses = (r.tests || []).map((t) => t.status);
    const label = r.launchProblems.length
      ? `INVALID: ${r.launchProblems.join('; ')}`
      : statuses.join(', ');
    md.push('', `### ${arm}-${r.round}${label ? ` (${label})` : ''}`);
    const mMap = perRunMetrics[arm].get(r.round);
    for (const name of sortedMetricNames) {
      const x = mMap?.get(name);
      if (!x) continue;
      const unit = metricMeta.get(name)?.unit || '';
      const suffix = unit ? ` ${unit}` : '';
      if ('p50' in x) {
        const parts = [`p50 ${fmtNum(x.p50)}`];
        if (x.p95 !== null) parts.push(`p95 ${fmtNum(x.p95)}`);
        if (x.p99 !== null) parts.push(`p99 ${fmtNum(x.p99)}`);
        if (x.max !== null) parts.push(`max ${fmtNum(x.max)}`);
        md.push(`- ${name}: ${parts.join(', ')}${suffix}`);
      } else {
        md.push(`- ${name}: ${fmtNum(x.value)}${suffix}`);
      }
    }
  }
}

fs.writeFileSync(out + '.md', md.join('\n') + '\n');
console.log(md.join('\n'));
const anyProblem = [nameA, nameB].some((arm) => armData[arm].some((r) => r.launchProblems.length));
process.exit(anyProblem ? 1 : 0);
