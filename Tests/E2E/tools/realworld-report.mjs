#!/usr/bin/env node
// Summarises `scripts/run-perf.sh --realworld` (perf-rw-seed → perf-realworld → perf-realworld-web launches per run)
// into <out>.json + <out>.md: profile, launch, sidebar, workspace switching, command bar, footprint per process class,
// heavy web apps (per-site load/FCP/LCP table + the URLs used), switching, scrolling, CPU, churn, suspension.
// Across runs: single values → median (min/max); sampled metrics → median of per-run p50, max of per-run p95.
//   node realworld-report.mjs --work <dir with run<N>-{seed,scale,web}/results.json> --out <path without extension> …
//   --phases scale,web   the launches that were run (default seed,scale,web); a listed phase without results = missing
//   --profile-mode         a real profile (run-perf.sh --profile): profile shape from the scale launch's counts,
//                        workspaces named by size ("profile-largest (N pages)"), never titles / URLs (the app wrote none)
//   --functional         background-mode logic check: marked as such, timings not meaningful
import fs from 'node:fs';
import path from 'node:path';
import {launchProblems, expectedRuns} from './perf-validation.mjs';

const argv = process.argv.slice(2);
const opt = (k, d) => { const i = argv.indexOf('--' + k); return i >= 0 ? argv[i + 1] : d; };
const work = opt('work');
const out = opt('out');
if (!work || !out) { console.error('usage: --work DIR --out PATH'); process.exit(2); }

const flag = (k) => argv.includes('--' + k);
const PROFILE_MODE = flag('profile-mode');
const FUNCTIONAL = flag('functional');
const PHASES = (opt('phases', 'seed,scale,web') || '').split(',').filter((p) => ['seed', 'scale', 'web'].includes(p));
const runIds = [...new Set(fs.readdirSync(work).map((d) => /^run(\d+)-(seed|scale|web)$/.exec(d)).filter(Boolean).map((m) => Number(m[1])))].sort((a, b) => a - b);
const findFile = (dir, name) => {
  if (!fs.existsSync(dir)) return null;
  for (const e of fs.readdirSync(dir, {withFileTypes: true})) {
    const p = path.join(dir, e.name);
    if (e.isFile() && e.name === name) return p;
    if (e.isDirectory()) { const f = findFile(p, name); if (f) return f; }
  }
  return null;
};

const runs = [];
for (const r of expectedRuns(opt('runs'), runIds)) {
  const run = {run: r, phases: {}, sites: null};
  for (const ph of PHASES) {
    const dir = path.join(work, `run${r}-${ph}`);
    const f = path.join(dir, 'results.json');
    if (!fs.existsSync(f)) { run.phases[ph] = {missing: true, killed: fs.existsSync(path.join(dir, 'killed'))}; continue; }
    run.phases[ph] = JSON.parse(fs.readFileSync(f, 'utf8'));
    run.phases[ph].launchProblems = launchProblems(run.phases[ph], dir);
  }
  const sitesFile = findFile(path.join(work, `run${r}-web`), 'realworld-sites.json');
  if (sitesFile) run.sites = JSON.parse(fs.readFileSync(sitesFile, 'utf8')).sites;
  runs.push(run);
}
if (!runs.length) { console.error('no realworld runs in ' + work); process.exit(2); }

const round = (v, d = 1) => (v === null || v === undefined || !Number.isFinite(v) ? null : Math.round(v * 10 ** d) / 10 ** d);
const median = (a) => { const s = a.filter(Number.isFinite).sort((x, y) => x - y); return s.length ? s[Math.floor((s.length - 1) / 2)] : null; };

const metrics = new Map();
const tests = [];
let env0 = null;
for (const run of runs) {
  for (const ph of PHASES) {
    const res = run.phases[ph];
    if (!res || res.missing) { tests.push({run: run.run, phase: ph, name: '(launch)', status: res?.killed ? 'timeout' : 'missing'}); continue; }
    env0 = env0 || res.environment;
    if (res.launchProblems.length) tests.push({run: run.run, phase: ph, name: '(launch integrity)', status: 'failed', reason: res.launchProblems.join('; ')});
    for (const t of res.tests || []) {
      tests.push({run: run.run, phase: ph, name: t.name, status: t.status, reason: t.reason || null, ms: Math.round(t.durationMs),
        failed: (t.assertions || []).filter((a) => !a.passed).map((a) => a.description + (a.detail ? ` — ${a.detail}` : '')).slice(0, 5)});
      if (res.launchProblems.length || t.status !== 'passed') continue;
      for (const m of t.metrics || []) {
        if (!metrics.has(m.name)) metrics.set(m.name, {unit: m.unit, phase: ph, sampled: m.p50 !== undefined && m.p50 !== null, v: [], p95: [], max: []});
        const e = metrics.get(m.name);
        e.v.push(m.p50 ?? m.value);
        if (m.p95 !== undefined && m.p95 !== null) e.p95.push(m.p95);
        if (m.max !== undefined && m.max !== null) e.max.push(m.max);
      }
    }
  }
}
const summary = {};
for (const [name, e] of [...metrics.entries()].sort((a, b) => a[0].localeCompare(b[0]))) {
  summary[name] = {unit: e.unit, phase: e.phase, sampled: e.sampled, runs: e.v.length, median: round(median(e.v), 2),
    p95: e.sampled ? round(Math.max(...e.p95), 2) : null, max: e.sampled && e.max.length ? round(Math.max(...e.max), 2) : round(Math.max(...e.v), 2),
    min: round(Math.min(...e.v), 2)};
}
const M = (n) => summary[n];
const val = (n, d = 0) => { const m = M(n); return m ? (round(m.median, d) ?? '') : '—'; };
const p50p95 = (n, d = 0) => { const m = M(n); return m ? `${round(m.median, d)} / ${round(m.p95, d)}` : '—'; };

const result = {
  schema: 1, kind: 'realworld', date: new Date().toISOString(), git: opt('git', null), configuration: opt('config', null),
  engine: env0?.engine, engineIsMock: env0?.engineIsMock, inProcessGPU: env0?.inProcessGPU, hardware: env0?.hardware, macOS: env0?.macOS,
  loadAverageAtStart: opt('load', null), pausedCEFBuildProcesses: Number(opt('paused', '0')),
  otherDewApps: (opt('other-apps', '') || '').split('\n').filter(Boolean),
  profileData: opt('profile-data', 'not used'),
  realProfileMode: PROFILE_MODE, functional: FUNCTIONAL, phases: PHASES,
  heavyApps: runs[0].sites?.map((s) => ({name: s.name, url: s.url})) ?? [],
  runs: runs.map((r) => ({run: r.run, sites: r.sites, phases: Object.fromEntries(PHASES.map((ph) => {
    const p = r.phases[ph];
    return [ph, p?.missing ? {missing: true, killed: p.killed} : {launchProblems: p?.launchProblems, complete: p?.complete ?? false, exitCode: p?.exitCode ?? null, summary: p?.summary ?? null, crashReports: p?.crashReports ?? []}];
  }))})),
  metrics: summary, tests,
};
if (PROFILE_MODE) {
  result.profileShape = Object.fromEntries(['workspaces', 'special_workspaces', 'archived_workspaces', 'pages', 'archived_pages', 'pages_total',
    'subpages', 'locked', 'side', 'history_items', 'history_visits', 'ws_size_rank1', 'ws_size_rank2', 'ws_size_rank3',
    'ws_size_rank4', 'ws_size_rank5', 'persisted_pages', 'launch.restored_pages', 'switch_workspaces', 'commandbar.history_entries']
    .filter((k) => summary['rw.' + k]).map((k) => [k, summary['rw.' + k].median]));
}
fs.writeFileSync(out + '.json', JSON.stringify(result, null, 1));

// ---- markdown ----
const md = [];
md.push(`# Dew real-world performance${PROFILE_MODE ? ' — real profile' : ''} — ${result.date}`, '');
if (FUNCTIONAL) md.push('> **FUNCTIONAL RUN** (background mode, hidden desktop): checks that the run works end to end. Timings are **not meaningful**.', '');
if (PROFILE_MODE) md.push('> A real profile, measured on a private copy per run (deleted afterwards). Counts, sizes and timings only: no titles, URLs or history text; workspaces are named by size.', '');
md.push(`- git ${result.git}, ${result.configuration}, engine \`${result.engine}\`${result.engineIsMock ? ' (MOCK)' : ''}, in-process GPU: ${result.inProcessGPU}`);
md.push(`- ${result.hardware}, macOS ${result.macOS}, load at start ${result.loadAverageAtStart}, paused CEF build processes: ${result.pausedCEFBuildProcesses}`);
md.push(`- runs: ${runs.length}; other Dew apps running: ${result.otherDewApps.length ? result.otherDewApps.length + ' (listed in the JSON)' : 'none'}`);
md.push(`- profile data (C): ${result.profileData}`);
md.push('', '## Tests', '', '| run | phase | test | status | ms | notes |', '|---:|---|---|---|---:|---|');
for (const t of tests) md.push(`| ${t.run} | ${t.phase} | ${t.name} | ${t.status} | ${t.ms ?? ''} | ${[t.reason, ...(t.failed || [])].filter(Boolean).join('; ').replace(/\|/g, '/').slice(0, 200)} |`);

md.push('', '## A. Scale profile', '');
if (PROFILE_MODE) {
  const ranks = [1, 2, 3, 4, 5].map((i) => val(`rw.ws_size_rank${i}`)).filter((v) => v !== '—').join(' / ');
  md.push(`Real profile: ${val('rw.workspaces')} active workspaces (+${val('rw.special_workspaces')} special) and ${val('rw.archived_workspaces')} archived; ` +
    `${val('rw.pages')} pages in active workspaces, ${val('rw.archived_pages')} archived; ${val('rw.pages_total')} total including special workspaces (${val('rw.subpages')} sub-pages, ${val('rw.locked')} locked, ` +
    `${val('rw.side')} side); history ${val('rw.history_items')} items / ${val('rw.history_visits')} visits; ` +
    `largest active workspaces ${ranks} pages; restored at launch ${val('rw.launch.restored_pages')} of ${val('rw.persisted_pages')} persisted.`, '');
} else {
  md.push(`Profile: ${val('rw.workspaces')} workspaces, ${val('rw.pages')} pages (${val('rw.subpages')} sub-pages, ${val('rw.locked')} locked, ${val('rw.side')} side); ${val('rw.persisted_pages')} persisted; restored at launch: ${val('rw.launch.restored_pages')}.`, '');
}
const ws150Label = PROFILE_MODE ? `profile-~150 (${val('rw.ws150.pages')} pages)` : '150-page workspace';
const wsLargestLabel = PROFILE_MODE ? `profile-largest (${val('rw.wsLargest.pages')} pages)` : `largest workspace (${val('rw.wsLargest.pages')} pages)`;
const commandBarLabel = PROFILE_MODE
  ? `command bar keystroke → results (${val('rw.commandbar.open_pages')} open pages + ${val('rw.commandbar.history_entries')} history entries) p50 / p95`
  : 'command bar keystroke → results (1,131 pages + 10k history) p50 / p95';
md.push('| Measurement | value (ms unless noted) |', '|---|---:|');
const rows = [
  ['open → process start', val('rw.launch.open_to_process_start')],
  ['process start → AppState ready', val('rw.launch.process_to_appStateReady')],
  ['process start → window key', val('rw.launch.process_to_firstWindowKey')],
  ['process start → first page displayed', val('rw.launch.process_to_firstPageDisplayed')],
  ['process start → first contentful paint (restored page, network)', val('rw.launch.process_to_first_contentful_paint')],
  ['open → first contentful paint', val('rw.launch.open_to_first_contentful_paint')],
  ['live browsers after launch', val('rw.launch.live_browsers')],
  ['footprint after launch (MB)', val('rw.launch.footprint_mb')],
  [`${ws150Label}: scroll frame p50 / p95`, p50p95('rw.ws150.scroll.frame_ms', 1)],
  [`${ws150Label}: scroll hitch ratio`, val('rw.ws150.scroll.hitch_ratio', 3)],
  [`${ws150Label}: drag frame p50 / p95 (${val('rw.ws150.drags')} drags)`, p50p95('rw.ws150.drag.frame_ms', 1)],
  [`${ws150Label}: drag hitch ratio`, val('rw.ws150.drag.hitch_ratio', 3)],
  [`${wsLargestLabel}: scroll frame p50 / p95`, p50p95('rw.wsLargest.scroll.frame_ms', 1)],
  [`${wsLargestLabel}: scroll hitch ratio`, val('rw.wsLargest.scroll.hitch_ratio', 3)],
  [`${wsLargestLabel}: drag frame p50 / p95 (${val('rw.wsLargest.drags')} drags)`, p50p95('rw.wsLargest.drag.frame_ms', 1)],
  [`${wsLargestLabel}: drag hitch ratio`, val('rw.wsLargest.drag.hitch_ratio', 3)],
  ['workspace switch, first visit (loads its page) p50 / p95', p50p95('rw.workspace_switch_first_visit')],
  [`workspace switch ×100 among ${PROFILE_MODE ? val('rw.switch_workspaces') : 25} workspaces (click → page displayed) p50 / p95`, p50p95('rw.workspace_switch')],
  ['  via tile clicks / via action fallback / misclicks', `${val('rw.workspace_switch_via_tile_click')} / ${val('rw.workspace_switch_via_action')} / ${val('rw.workspace_switch_tile_misclicks')}`],
  ['live browsers: max while switching → after suspension pass', `${val('rw.live_browsers_max_during_switching')} → ${val('rw.live_browsers_after_suspension_pass')}`],
  ['footprint after switching (MB)', val('rw.after_switching.footprint_mb')],
  ['command bar open (space → open) p50 / p95', p50p95('rw.commandbar.open', 1)],
  [commandBarLabel, p50p95('rw.commandbar.keystroke_to_results', 1)],
];
for (const [k, v] of rows) md.push(`| ${k} | ${v} |`);

md.push('', '## Footprint per process class (MB, phys_footprint)', '', '| checkpoint | total | main | gpu | renderer (n) | utility (n) | other | live browsers |', '|---|---:|---:|---:|---:|---:|---:|---:|');
const fp = [
  [`launch (${PROFILE_MODE ? val('rw.launch.restored_pages') : '1,131'} pages restored), t≈0`, 'rw.launch', 'rw.launch.footprint_mb', 'rw.launch.live_browsers'],
  ['launch +15 s (settled)', 'rw.launch_settled', 'rw.launch_settled.footprint_mb', 'rw.launch_settled.live_browsers'],
  ['after 100 workspace switches', 'rw.after_switching', 'rw.after_switching.footprint_mb', 'rw.live_browsers_after_suspension_pass'],
  ['heavy: 0 apps', 'rw.heavy.at_0', 'rw.heavy.footprint_mb_0_targets', null],
  ['heavy: 5 apps live', 'rw.heavy.at_5', 'rw.heavy.footprint_mb_5_targets', 'rw.heavy.live_browsers_5_targets'],
  ['heavy: 10 apps live', 'rw.heavy.at_10', 'rw.heavy.footprint_mb_10_targets', 'rw.heavy.live_browsers_10_targets'],
  ['heavy: 20 apps live', 'rw.heavy.at_20', 'rw.heavy.footprint_mb_20_targets', 'rw.heavy.live_browsers_20_targets'],
  ['after all requested targets', 'rw.heavy.at_all', 'rw.heavy.footprint_mb_all_targets', 'rw.heavy.live_before_suspension_pass'],
  ['heavy: after suspension pass', 'rw.heavy.after_suspension', 'rw.heavy.footprint_mb_after_suspension_pass', 'rw.heavy.live_after_suspension_pass'],
  ['after churn', 'rw.churn.after', 'rw.churn.after.footprint_mb', 'rw.churn.after.live_browsers'],
];
for (const [label, p, total, liveKey] of fp) {
  if (!M(`${p}.main_footprint_mb`)) continue;
  md.push(`| ${label} | ${val(total)} | ${val(p + '.main_footprint_mb')} | ${val(p + '.gpu_footprint_mb')} | ${val(p + '.renderer_footprint_mb')} (${val(p + '.renderer_processes')}) | ${val(p + '.utility_footprint_mb')} (${val(p + '.utility_processes')}) | ${val(p + '.other_footprint_mb')} | ${liveKey ? val(liveKey) : ''} |`);
}

md.push('', '## B. Public targets (observed surfaces and explicit blocked/unverified outcomes)', '');
const sites = runs[0].sites || [];
if (sites.length) {
  md.push(`Run 1 per-site Performance API (ms from navigation start; ${runs.length > 1 ? 'other runs in the JSON' : 'single run'}). "wall" = tab created → engine stopped loading.`, '');
  md.push('| site | status | final host | TTFB | FP | FCP | LCP | DCL | load | wall | DOM nodes | resources | JS heap MB | started |', '|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|');
  for (const s of sites) md.push(`| ${s.name} | ${s.status}${s.perfAPI ? ' (' + s.perfAPI + ')' : ''} | ${s.finalHost ?? ''} | ${s.ttfb ?? ''} | ${s.fp ?? ''} | ${s.fcp ?? ''} | ${s.lcp ?? ''} | ${s.dcl ?? ''} | ${s.load ?? ''} | ${s.wallCreateToLoadedMs ?? ''} | ${s.domNodes ?? ''} | ${s.resources ?? ''} | ${s.jsHeapMB ?? ''} | ${s.initialVisibility ?? ''} |`);
  md.push('', 'A structural surface observation does not establish authenticated app functionality or simultaneous live-renderer count. Empty FCP/LCP = the page did not report the entry (e.g. canvas-only first paint); "started" = first `visibility-state` entry.');
  const verified = runs[0].phases.web?.launchProblems?.length === 0 ? sites.filter(s => s.status === 'public_surface_observed') : [];
  const fcps = verified.map((s) => s.fcp).filter(Number.isFinite), lcps = verified.map((s) => s.lcp).filter(Number.isFinite);
  const pct = (a, p) => { const s = [...a].sort((x, y) => x - y); return s.length ? s[Math.min(s.length - 1, Math.ceil(p * s.length) - 1)] : null; };
  md.push('', `Across observed public surfaces only: FCP p50 ${round(pct(fcps, 0.5), 0)} / p95 ${round(pct(fcps, 0.95), 0)} ms (n=${fcps.length}); LCP p50 ${round(pct(lcps, 0.5), 0)} / p95 ${round(pct(lcps, 0.95), 0)} ms (n=${lcps.length}); displayed ${val('rw.heavy.sites_displayed')}/${sites.length}, public surfaces observed ${val('rw.heavy.public_surfaces_observed')}/${sites.length}.`);
} else md.push(PHASES.includes('web') ? 'No per-site data (the web launch did not complete).' : 'Web launch not run (--scale-only).');
md.push('', '| Measurement | value (ms unless noted) |', '|---|---:|');
const cpuKeys = Object.keys(summary).filter((k) => /^rw\.heavy\.cpu_[^.]*_percent$/.test(k));
const cpuRow = (k) => {
  const base = k.replace(/_percent$/, '');
  const parts = ['main', 'gpu', 'renderer', 'utility'].filter((c) => M(`${base}.${c}_percent`)).map((c) => `${c} ${val(`${base}.${c}_percent`, 1)}`);
  return `${val(k, 1)}${parts.length ? ` (${parts.join(' / ')})` : ''}`;
};
const rows2 = [
  ['switch between public targets: mouse-up → selected p50 / p95', p50p95('rw.heavy.switch_mouseup_to_selected', 1)],
  ['switch between public targets: mouse-up → displayed p50 / p95', p50p95('rw.heavy.switch_mouseup_to_displayed', 1)],
  ['switch between public targets: mouse-up → first page frame p50 / p95', p50p95('rw.heavy.switch_mouseup_to_page_frame', 1)],
  ...['wikipedia-large', 'reddit', 'github-large-pr'].flatMap((n) => [
    [`scroll ${n}: page frame p50 / p95`, p50p95(`rw.heavy.scroll.${n}.frame_ms`, 1)],
    [`scroll ${n}: hitch ratio`, val(`rw.heavy.scroll.${n}.hitch_ratio`, 3)]]),
  ...cpuKeys.map((k) => [`CPU, ${k.replace('rw.heavy.cpu_', '').replace(/_percent$/, '').replace(/_/g, ' ')} (% of one core; by class)`, cpuRow(k)]),
  ['live browsers with suspension off → after re-enabling + one pass', `${val('rw.heavy.live_before_suspension_pass')} → ${val('rw.heavy.live_after_suspension_pass')}`],
  ['churn: operations (open / switch / close)', `${val('rw.churn.operations')} (${val('rw.churn.opens')} / ${val('rw.churn.switches')} / ${val('rw.churn.closes')})`],
  ['churn: simulated minutes (suspension passes) / wall seconds', `${val('rw.churn.simulated_minutes')} (${val('rw.churn.suspension_passes')}) / ${val('rw.churn.wall_seconds')}`],
  ['churn: open → displayed p50 / p95', p50p95('rw.churn.open_to_displayed')],
  ['churn: open → loaded p50 / p95', p50p95('rw.churn.open_to_loaded')],
  ['churn: switch → displayed p50 / p95', p50p95('rw.churn.switch_to_displayed', 1)],
  ['churn: responsiveness probe (new page loads + answers JS) p50 / p95', p50p95('rw.churn.probe_page_load_and_js')],
  ['churn: probe failures', val('rw.churn.probe_failures')],
  ['churn: max live browsers (any time / right after a suspension pass)', `${val('rw.churn.live_browsers_max')} / ${val('rw.churn.live_browsers_max_after_pass')}`],
  ['after churn: switch → displayed p50 / p95', p50p95('rw.churn.after.switch_to_displayed', 1)],
  ['after churn: fresh page load + JS', val('rw.churn.after.probe_page_load_and_js')],
];
for (const [k, v] of rows2) md.push(`| ${k} | ${v} |`);

md.push('', '## Heavy app URLs used', '');
for (const s of result.heavyApps) md.push(`- ${s.name}: ${s.url}`);
md.push('', '## All metrics', '', '| metric | median | p95 | min | max | unit | runs |', '|---|---:|---:|---:|---:|---|---:|');
for (const [name, s] of Object.entries(summary)) md.push(`| ${name}${s.sampled ? ' *' : ''} | ${s.median ?? ''} | ${s.p95 ?? ''} | ${s.min ?? ''} | ${s.max ?? ''} | ${s.unit} | ${s.runs} |`);
md.push('', '`*` sampled: median = median of per-run p50; p95 = max of per-run p95.');
fs.writeFileSync(out + '.md', md.join('\n') + '\n');
console.log(md.join('\n'));
process.exit(tests.some((t) => t.status !== 'passed') ? 1 : 0);
