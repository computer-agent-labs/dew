#!/usr/bin/env node
// Prints a pass/fail table for one or more E2E results.json files and writes summary.md next to the first.
// Usage: node Tests/E2E/tools/report.mjs <results.json> [more.json…] [--md out.md] [--quiet]
import fs from 'node:fs';
import path from 'node:path';

const args = process.argv.slice(2);
const files = args.filter((a) => !a.startsWith('--') && args[args.indexOf(a) - 1] !== '--md');
const mdOut = args.includes('--md') ? args[args.indexOf('--md') + 1] : files[0] && path.join(path.dirname(files[0]), 'summary.md');
const quiet = args.includes('--quiet');

const runs = files.filter((f) => fs.existsSync(f)).map((f) => {
  const run = {file: f, ...JSON.parse(fs.readFileSync(f, 'utf8'))};
  // External assertions written by scripts/run-e2e.sh after the process exited (quit timing, crash reports).
  const ext = path.join(path.dirname(f), 'external-results.json');
  if (fs.existsSync(ext)) run.tests = run.tests.concat(JSON.parse(fs.readFileSync(ext, 'utf8')).tests || []);
  return run;
});
if (!runs.length) { console.error('no results.json found'); process.exit(2); }

const icon = {passed: 'PASS', failed: 'FAIL', skipped: 'SKIP', 'env-blocked': 'ENV ', error: 'ERR '};
const rows = [];
const counts = {};
for (const run of runs) {
  for (const t of run.tests) {
    counts[t.status] = (counts[t.status] || 0) + 1;
    const fixedSleepMs = typeof t.fixedSleepMs === 'number' && Number.isFinite(t.fixedSleepMs) && t.fixedSleepMs > 0 ? t.fixedSleepMs : 0;
    const fixedSleepCount = typeof t.fixedSleepCount === 'number' && Number.isFinite(t.fixedSleepCount) && t.fixedSleepCount > 0 ? Math.round(t.fixedSleepCount) : 0;
    rows.push({
      status: t.status,
      name: `${t.suite}/${t.name}`,
      ms: Math.round(t.durationMs),
      durationMs: typeof t.durationMs === 'number' && Number.isFinite(t.durationMs) && t.durationMs > 0 ? t.durationMs : 0,
      fixedSleepMs,
      fixedSleepCount,
      reason: t.reason || '',
      metrics: t.metrics || [],
      artifacts: t.artifacts || [],
    });
  }
}
const totalTestMs = rows.reduce((sum, r) => sum + r.durationMs, 0);
const totalSleepMs = rows.reduce((sum, r) => sum + r.fixedSleepMs, 0);
const totalSleepCalls = rows.reduce((sum, r) => sum + r.fixedSleepCount, 0);
const sleepOffenders = rows
  .filter((r) => r.fixedSleepMs > 0)
  .sort((a, b) => (b.fixedSleepMs - a.fixedSleepMs) || a.name.localeCompare(b.name));
const pct = (part, whole) => (whole > 0 ? `${(part / whole * 100).toFixed(1)}%` : '0.0%');
const width = Math.min(90, Math.max(20, ...rows.map((r) => r.name.length)));
const lines = [];
for (const run of runs) {
  lines.push(`# ${run.requested}${run.shard ? ` (shard ${run.shard})` : ''} — engine: ${run.environment.engine}${run.environment.engineIsMock ? ' (MOCK)' : ''}${run.environment.backdrop ? ` — backdrop: ${run.environment.backdrop}` : ''} — ${run.complete ? 'complete' : 'INCOMPLETE (crash/timeout?)'} — exit ${run.exitCode}`);
}
for (const r of rows) {
  const name = r.name.length > width ? r.name.slice(0, width - 1) + '…' : r.name.padEnd(width);
  lines.push(`${icon[r.status] || r.status}  ${name}  ${String(r.ms).padStart(7)}ms  ${r.reason.slice(0, 160)}`);
}
const total = rows.length;
lines.push('');
lines.push(`${total} tests: ${Object.entries(counts).map(([k, v]) => `${v} ${k}`).join(', ')}`);
if (sleepOffenders.length) {
  lines.push(`fixed sleeps: ${Math.round(totalSleepMs)}ms (${pct(totalSleepMs, totalTestMs)} of ${Math.round(totalTestMs)}ms test time, ${totalSleepCalls} call(s) in ${sleepOffenders.length} test(s))`);
}
const crashes = runs.flatMap((r) => r.crashReports || []);
if (crashes.length) lines.push(`CRASH REPORTS: ${crashes.join(', ')}`);
if (!quiet) console.log(lines.join('\n'));

// Markdown summary with metrics.
const md = [];
md.push(`# E2E results — ${new Date().toISOString()}`, '');
for (const run of runs) {
  md.push(`- **${run.requested}${run.shard ? ` (shard ${run.shard})` : ''}**: engine \`${run.environment.engine}\`${run.environment.engineIsMock ? ' (mock)' : ''}, macOS ${run.environment.macOS}, ${run.environment.hardware}, in-process GPU: ${run.environment.inProcessGPU}${run.environment.backdrop ? `, backdrop: ${run.environment.backdrop}` : ''}, ${run.complete ? 'complete' : '**incomplete**'}, exit ${run.exitCode}`);
}
md.push('', `**${total} tests:** ${Object.entries(counts).map(([k, v]) => `${v} ${k}`).join(', ')}`, '');
md.push('| Status | Test | ms | Notes |', '|---|---|---:|---|');
for (const r of rows) md.push(`| ${icon[r.status]} | ${r.name.replace(/\|/g, '\\|')} | ${r.ms} | ${r.reason.replace(/\|/g, '\\|').replace(/\n/g, ' ').slice(0, 200)} |`);
if (sleepOffenders.length) {
  const shown = sleepOffenders.slice(0, 20);
  const capNote = sleepOffenders.length > shown.length ? ` Showing top ${shown.length}.` : '';
  md.push(
    '',
    '## Fixed sleeps',
    '',
    `Total fixed sleep: **${Math.round(totalSleepMs)} ms** across ${totalSleepCalls} call(s) in ${sleepOffenders.length} test(s) (${pct(totalSleepMs, totalTestMs)} of ${Math.round(totalTestMs)} ms total test time).${capNote}`,
    '',
    '| Test | Sleep ms | Calls | Test ms | Share |',
    '|---|---:|---:|---:|---:|',
  );
  for (const r of shown) {
    md.push(`| ${r.name.replace(/\|/g, '\\|')} | ${Math.round(r.fixedSleepMs)} | ${r.fixedSleepCount} | ${r.ms} | ${pct(r.fixedSleepMs, r.durationMs)} |`);
  }
}
const metricRows = rows.flatMap((r) => r.metrics.map((m) => ({test: r.name, ...m})));
if (metricRows.length) {
  md.push('', '## Metrics', '', '| Test | Metric | Value | p50 | p95 | max | unit |', '|---|---|---:|---:|---:|---:|---|');
  const f = (v) => (v === undefined || v === null || Number.isNaN(v) ? '' : (Math.round(v * 100) / 100).toString());
  for (const m of metricRows) md.push(`| ${m.test.replace(/\|/g, '\\|')} | ${m.name} | ${f(m.value)} | ${f(m.p50)} | ${f(m.p95)} | ${f(m.max)} | ${m.unit} |`);
}
if (crashes.length) md.push('', `**Crash reports:** ${crashes.join(', ')}`);
if (mdOut) fs.writeFileSync(mdOut, md.join('\n') + '\n');
process.exit(counts.failed || counts.error ? 1 : counts['env-blocked'] ? 3 : 0);
