#!/usr/bin/env node
// The quit timing pass's reader (`scripts/run-e2e.sh quit-marks`): each measured launch's `dew quit:` lines
// (app-stderr.txt, DEW_QUIT_MARKS=1) and the script's outside times, as medians.
//
// Usage: node Tests/E2E/tools/quit-split.mjs <run folder> [--json out.json]
//   <run folder> holds the phase folders quit-marks-1 … quit-marks-6 (the seed's quit isn't counted).
// Every mark is given in ms after `quit.confirmed` (the ⌘Q that starts the quit; `app.shouldTerminate` without one), the
// last one before the quit's `app.shouldTerminate`. Outside: from the runner's quit request (written just before the
// first ⌘Q of the double tap) and from `quit.confirmed` to the process gone, and from the process gone to its helpers gone.
import fs from "node:fs";
import path from "node:path";

const args = process.argv.slice(2);
const root = args[0];
if (!root) { console.error("usage: quit-split.mjs <run folder> [--json out.json]"); process.exit(2); }
const jsonOut = args.includes("--json") ? args[args.indexOf("--json") + 1] : null;

const median = (xs) => {
  const s = [...xs].sort((a, b) => a - b);
  return s.length === 0 ? null : s.length % 2 ? s[(s.length - 1) / 2] : (s[s.length / 2 - 1] + s[s.length / 2]) / 2;
};
const readNumber = (file) => {
  if (!fs.existsSync(file)) return null;
  const n = Number(fs.readFileSync(file, "utf8").trim());
  return Number.isFinite(n) ? n : null;
};

const phases = fs.readdirSync(root).filter((d) => /^quit-marks-\d+$/.test(d)).sort((a, b) => Number(a.split("-")[2]) - Number(b.split("-")[2]));
const launches = [];
for (const phase of phases) {
  const dir = path.join(root, phase);
  const stderr = path.join(dir, "app-stderr.txt");
  if (!fs.existsSync(stderr)) { launches.push({ phase, error: "no app-stderr.txt" }); continue; }
  const marks = [];
  let processStart = null;
  const steps = [];
  for (const line of fs.readFileSync(stderr, "utf8").split("\n")) {
    let m = line.match(/^dew quit: (\S+) (-?[\d.]+) ms$/);
    if (m) { marks.push({ name: m[1], ms: Number(m[2]) }); continue; }
    m = line.match(/^dew quit step: processStart ([\d.]+)$/);
    if (m) { processStart = Number(m[1]); continue; }
    m = line.match(/^dew quit step: (.*)$/);
    if (m) steps.push(m[1]);
  }
  // The quit's own ⌘Q: the last quit.confirmed before the first app.shouldTerminate.
  const should = marks.findIndex((k) => k.name === "app.shouldTerminate");
  const before = should < 0 ? marks : marks.slice(0, should);
  const confirmed = [...before].reverse().find((k) => k.name === "quit.confirmed") ?? marks[should];
  if (!confirmed) { launches.push({ phase, error: "no quit.confirmed or app.shouldTerminate mark" }); continue; }
  const keyDown = [...before].reverse().find((k) => k.name === "quit.keyDown" && k.ms <= confirmed.ms);
  // Each mark's first time at or after the confirmation (a key-down's before it).
  const relative = {};
  if (keyDown) relative["quit.keyDown"] = keyDown.ms - confirmed.ms;
  for (const k of marks) {
    if (k.ms < confirmed.ms || k.name in relative) continue;
    relative[k.name] = k.ms - confirmed.ms;
  }
  // Quiescence starts again when a late window comes: its wait is from the last start before the closing is done.
  const closing = marks.find((k) => k.name === "engine.closingDone" && k.ms >= confirmed.ms);
  const lastQuiet = [...marks].reverse()
    .find((k) => k.name === "engine.quiescentStart" && k.ms >= confirmed.ms && (!closing || k.ms <= closing.ms));
  if (lastQuiet) relative["engine.quiescentStart"] = lastQuiet.ms - confirmed.ms;
  const requested = readNumber(path.join(dir, "quit-requested"));
  const exited = readNumber(path.join(dir, "quit-exit-epoch-ms"));
  const treeGone = readNumber(path.join(dir, "quit-tree-gone-epoch-ms"));
  const outside = {
    requestToExitMs: requested != null && exited != null ? exited - requested : null,
    confirmedToExitMs: processStart != null && exited != null ? exited - (processStart + confirmed.ms) : null,
    exitToHelpersGoneMs: exited != null && treeGone != null ? treeGone - exited : null,
    helpersAtQuit: readNumber(path.join(dir, "quit-helpers")),
    forcedExit: fs.existsSync(path.join(dir, "shutdown-forced")),
  };
  launches.push({ phase, relative, outside, steps });
}

const good = launches.filter((l) => !l.error);
const names = new Map();
for (const l of good) for (const [name, ms] of Object.entries(l.relative)) {
  if (!names.has(name)) names.set(name, []);
  names.get(name).push(ms);
}
const rows = [...names.entries()].map(([name, xs]) => ({ name, n: xs.length, medianMs: median(xs), minMs: Math.min(...xs), maxMs: Math.max(...xs) }))
  .sort((a, b) => a.medianMs - b.medianMs);
const outsideKeys = ["requestToExitMs", "confirmedToExitMs", "exitToHelpersGoneMs", "helpersAtQuit"];
const outside = Object.fromEntries(outsideKeys.map((k) => {
  const xs = good.map((l) => l.outside[k]).filter((x) => x != null);
  return [k, { n: xs.length, median: median(xs), min: xs.length ? Math.min(...xs) : null, max: xs.length ? Math.max(...xs) : null }];
}));

const fmt = (x) => (x == null ? "–" : x.toFixed(1));
console.log(`quit marks: ${good.length} launch(es) read of ${launches.length}${launches.filter((l) => l.error).map((l) => `; ${l.phase}: ${l.error}`).join("")}`);
console.log(`forced exits: ${good.filter((l) => l.outside.forcedExit).length}`);
console.log("\n| mark | n | median ms after quit.confirmed | step from the mark before | min | max |\n|---|---|---|---|---|---|");
let prev = null;
for (const r of rows) {
  console.log(`| ${r.name} | ${r.n} | ${fmt(r.medianMs)} | ${prev == null ? "–" : fmt(r.medianMs - prev)} | ${fmt(r.minMs)} | ${fmt(r.maxMs)} |`);
  prev = r.medianMs;
}
console.log("\n| outside | n | median | min | max |\n|---|---|---|---|---|");
for (const k of outsideKeys) console.log(`| ${k} | ${outside[k].n} | ${fmt(outside[k].median)} | ${fmt(outside[k].min)} | ${fmt(outside[k].max)} |`);
if (jsonOut) fs.writeFileSync(jsonOut, JSON.stringify({ launches, rows, outside }, null, 1));
