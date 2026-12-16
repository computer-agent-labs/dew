// Headless checks for Sources/DewApp/Resources/CatchTheRaccoon.html (the game on Dew's "No internet!" card).
// Run: NODE_PATH=<a node_modules with playwright> node Tests/CatchTheRaccoon/raccoon.test.mjs
// The page is loaded from a temp copy with Dew's policy put right after <head>, as RaccoonGameWebView.document does.
// Nothing is written to the repo. Prints PASS/FAIL lines and a total; exits 1 on any failure.
import { createRequire } from 'node:module';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const require = createRequire(import.meta.url);
const { chromium } = require('playwright');

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, '../..');
const GAME = path.join(root, 'Sources/DewApp/Resources/CatchTheRaccoon.html');

// Dew's policy, read from the Swift source so the test can't drift from it.
function dewPolicy() {
  const swift = fs.readFileSync(path.join(root, 'Sources/DewCore/Engine/OfflinePagePolicy.swift'), 'utf8');
  const block = swift.match(/contentSecurityPolicy\s*=\s*\[([\s\S]*?)\]\.joined\(separator: "; "\)/);
  if (!block) throw new Error('contentSecurityPolicy not found in OfflinePagePolicy.swift');
  return [...block[1].matchAll(/"([^"]+)"/g)].map((m) => m[1]).join('; ');
}
const CSP = dewPolicy();
const source = fs.readFileSync(GAME, 'utf8');
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'catch-the-raccoon-test-'));
const copy = path.join(tmp, 'CatchTheRaccoon.html');
const headAt = source.indexOf('<head>');
fs.writeFileSync(copy, source.slice(0, headAt + 6) + `<meta http-equiv="Content-Security-Policy" content="${CSP}">` + source.slice(headAt + 6));
const URL_BASE = 'file://' + copy;

let failures = 0, total = 0;
function check(name, ok, detail = '') {
  total++;
  if (!ok) failures++;
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${detail !== '' && (!ok || process.env.VERBOSE) ? '  (' + (typeof detail === 'string' ? detail : JSON.stringify(detail)) + ')' : ''}`);
}
const section = (s) => console.log(`\n--- ${s}`);

const browser = await chromium.launch();
const pageErrors = [], requests = [], violations = [];

// Init scripts (run before the page's own, as Dew's bootstrap does).
// The bridge stub also notes the mode the page was in when each message was sent.
const HANDLER = () => { window.__msgs = []; window.__modes = []; window.webkit = { messageHandlers: { raccoon: { postMessage(m) { window.__msgs.push(JSON.stringify(m)); window.__modes.push(window.__raccoonState().mode); } } } }; };
const LS_SPY = () => {
  window.__ls = [];
  try {
    const real = window.localStorage, d = Object.getOwnPropertyDescriptor(window, 'localStorage') || Object.getOwnPropertyDescriptor(Window.prototype, 'localStorage');
    const g = Storage.prototype.getItem, s = Storage.prototype.setItem;
    Storage.prototype.getItem = function (k) { window.__ls.push('get ' + k); return g.call(this, k); };
    Storage.prototype.setItem = function (k, v) { window.__ls.push('set ' + k + '=' + v); return s.call(this, k, v); };
    Object.defineProperty(window, 'localStorage', { configurable: true, get() { window.__ls.push('touch'); return d && d.get ? d.get.call(window) : real; } });
  } catch (e) { window.__ls.push('spy failed ' + e.message); }
};
const NO_AUDIO = () => { try { delete window.AudioContext; delete window.webkitAudioContext; } catch (e) {} window.AudioContext = undefined; window.webkitAudioContext = undefined; };

async function open({ hash = '#test', init = [], reducedMotion = 'no-preference', viewport = { width: 1280, height: 720 }, dpr = 1 } = {}) {
  const ctx = await browser.newContext({ viewport, deviceScaleFactor: dpr, reducedMotion });
  const page = await ctx.newPage();
  page.on('console', (m) => { if (m.type() === 'error' || m.type() === 'warning') pageErrors.push(`${m.type()}: ${m.text()}`); });
  page.on('pageerror', (e) => pageErrors.push('pageerror: ' + e.message));
  page.on('request', (r) => { if (r.url().split('#')[0] !== URL_BASE) requests.push(r.url()); });
  await page.addInitScript(() => {
    window.__csp = [];
    document.addEventListener('securitypolicyviolation', (e) => window.__csp.push(e.violatedDirective + ' ' + e.blockedURI));
  });
  for (const f of init) await page.addInitScript(f);
  await page.goto(URL_BASE + hash);
  if (hash === '#test') await page.evaluate(HELPERS);
  const close = async () => { violations.push(...(await page.evaluate(() => window.__csp || []))); await ctx.close(); };
  return { ctx, page, close };
}
// run(fn, arg): fn runs in the page as fn(T, h, arg). It is sent as a Playwright function, so Dew's policy (no eval in
// the page) is not in its way.
function runner(page) {
  return (fn, arg) => page.evaluate(new Function('arg', `return (${fn.toString()})(window.__raccoonTest, window.__h, arg)`), arg);
}

// In-page helpers for the rule checks. They may read positions (they check rules); the bot at the end aims from pixels only.
const HELPERS = `window.__h = {
  T: window.__raccoonTest,
  PARK: [236, 50],
  park() { this.T.pointer(236, 50); },
  rac(id) { return this.T.state().raccoons.find(r => r.id === id); },
  // a fresh, quiet board on night n with nothing coming in by itself
  board(seed, night) { const T = this.T; T.seed(seed); T.tap(' '); if (night && night > 1) T.night(night); T.manual(); T.clear(); this.park(); },
  // step until fn(state) is true; the number of steps, or -1
  until(fn, max) { const T = this.T; for (let i = 0; i <= max; i++) { if (fn(T.state())) return i; T.step(1); } return -1; },
  // keep the light on raccoon id; the steps until 'caught' rises, or -1
  hold(id, max) { const T = this.T, c0 = T.state().caught; for (let i = 1; i <= max; i++) { const r = this.rac(id); if (!r) return -1; T.pointer(r.x, r.y); T.step(1); if (T.state().caught > c0) return i; } return -1; },
  // flash raccoon id at its center
  zap(id) { const T = this.T, r = this.rac(id); T.pointer(r.x, r.y); T.click(); },
  // wait for a raccoon that came in by itself to be catchable, then flash it
  zapNext(max) { const T = this.T; for (let i = 0; i < max; i++) { const r = T.state().raccoons.find(q => q.catchable && q.onBoard && q.x > 12 && q.x < 308); if (r) { T.pointer(r.x, r.y); T.click(); this.park(); return r.id; } T.step(1); } return 0; },
  words() { return this.T.state().clues.map(c => c.text); },
};`;

async function board(opts = {}) {
  const o = await open(opts);
  o.run = runner(o.page);
  return o;
}

// ===================================================================================================================
section('the file');
{
  const bytes = Buffer.byteLength(source);
  check('the game is one file of at most 150 KB', bytes <= 150 * 1024, `${bytes} bytes`);
  check('it has a literal <head> (Dew puts its policy right after it)', headAt > 0 && source.indexOf('<head>', headAt + 1) < 0);
  check('it has exactly one <canvas>', (source.match(/<canvas\b/g) || []).length === 1);
  check('the page background is #0b0e22', /html,body\{[^}]*background:#0b0e22/.test(source));
  const code = source.replace(/\/\*[\s\S]*?\*\//g, '');
  const banned = ['fetch(', 'XMLHttpRequest', 'WebSocket', 'EventSource', 'sendBeacon', 'RTCPeerConnection', 'import(', 'eval', 'new Function', 'Worker(', 'importScripts'];
  const found = banned.filter((b) => code.includes(b));
  check('no network or code-from-text calls in the source (fetch, XHR, WebSocket, EventSource, sendBeacon, RTC, import(), eval, new Function, workers)', found.length === 0, found.join(', '));
  const urls = code.match(/(https?:|wss?:|ftp:|\/\/[a-z0-9-]+\.[a-z]{2,})/gi) || [];
  check('no addresses in the source', urls.length === 0, urls.join(', '));
  check('no <script src>, <link>, <img>, <iframe>, @import or url() in the source', !/<script[^>]+src=|<link\b|<img\b|<iframe\b|@import|[^A-Za-z]url\(/.test(code));
  check('the sim has no Math.random and no wall clock', !/Math\.random/.test(code) && (code.match(/Date\.now|performance\.now/g) || []).length <= 1, 'Date.now is allowed once, for the first seed');
  check("Dew's policy was read from OfflinePagePolicy.swift", CSP.startsWith("default-src 'none'; script-src 'unsafe-inline'") && CSP.includes("connect-src 'none'"), CSP);
}

// ===================================================================================================================
section('deterministic replay');
{
  const play = async (seed) => {
    const { run, close } = await board();
    const s = await run((T, h, seed) => {
      T.seed(seed); T.tap(' ');
      let nights = 0, last = 1;
      for (let i = 0; i < 3600; i++) {
        // the light wanders and flashes; every half second it flashes the first raccoon it can, so nights go by
        T.pointer(160 + 130 * Math.sin(i / 50), 125 + 40 * Math.sin(i / 37));
        if (i % 90 === 0) T.click();
        if (i % 30 === 15) { const r = T.state().raccoons.find((q) => q.catchable && q.onBoard); if (r) { T.pointer(r.x, r.y); T.click(); } }
        T.step(1);
        const n = T.state().night; if (n !== last) { nights++; last = n; }
      }
      return JSON.stringify(Object.assign(T.state(), { nightChanges: nights }));
    }, seed);
    await close();
    return s;
  };
  const a = await play(1234), b = await play(1234), c = await play(99);
  const A = JSON.parse(a);
  check('the same seed and inputs give the same state after 3600 steps', a === b, `score ${A.score}, night ${A.night}, ${A.raccoons.length} raccoons`);
  check('a different seed gives a different run', a !== c);
  check('that run played across a night change: a score, finds, night 2 or later', A.score > 0 && A.caught > 0 && A.night >= 2 && A.nightChanges >= 1, `score ${A.score} caught ${A.caught} night ${A.night} tabs ${A.tabs} night changes ${A.nightChanges}`);
}

// ===================================================================================================================
section('holding the light');
{
  const { run, close } = await board();
  const r = await run((T, h) => {
    h.board(7);
    const id = T.spawn('scamp', { x: 160, y: 140, quiet: true });
    const p0 = h.rac(id), pos = [];
    let at = -1;
    const c0 = T.state().caught;
    for (let i = 1; i <= 40 && at < 0; i++) {
      const q = h.rac(id); T.pointer(q.x, q.y); T.step(1);
      pos.push(h.rac(id).x);
      if (T.state().caught > c0) at = i;
      if (i === 24) var at24 = T.state().caught, hold24 = h.rac(id).hold;
    }
    const s = T.state();
    return { at, at24, hold24, still12: pos.slice(0, 12).every((x) => x === p0.x), moved: pos[Math.min(pos.length - 1, 22)] !== p0.x, score: s.score, state: h.rac(id).state, catchable: h.rac(id).catchable, pops: s.pops };
  });
  check('0.4 s of light does not find it', r.at24 === 0 && r.hold24 > 0.8 && r.hold24 < 1, r);
  check('0.45 s of light finds it (27 steps, 28 with rounding)', r.at === 27 || r.at === 28, r);
  check('a hold find scores 100 and shows +100', r.score === 100 && r.pops.includes('+100'), r);
  check('lit for the first time it freezes 0.2 s, then bolts', r.still12 && r.moved, r);
  check('a found raccoon puts its paws up and cannot be found again', r.state === 'found' && r.catchable === false, r);

  const d = await run((T, h) => {
    h.board(8);
    const id = T.spawn('scamp', { x: 160, y: 140, quiet: true });
    for (let i = 0; i < 12; i++) { const q = h.rac(id); T.pointer(q.x, q.y); T.step(1); }
    const lit = h.rac(id).hold;
    h.park(); T.step(3);
    const after3 = h.rac(id).hold;
    T.step(10);
    return { lit, after3, gone: h.rac(id).hold, caught: T.state().caught };
  });
  check('the ring fills at 1/0.45 a second and drains twice as fast', Math.abs(d.lit - 12 / 27) < 0.02 && Math.abs(d.after3 - 6 / 27) < 0.02 && d.gone === 0 && d.caught === 0, d);

  const n = await run((T, h) => {
    h.board(9);
    const a = T.spawn('scamp', { x: 150, y: 140, quiet: true }), b = T.spawn('scamp', { x: 172, y: 140, quiet: true });
    T.pointer(154, 133); T.step(6);
    const s1 = { a: h.rac(a).hold, b: h.rac(b).hold, la: h.rac(a).lit, lb: h.rac(b).lit };
    const first = h.hold(a, 40), bAfter = h.rac(b).hold, c1 = T.state().caught;
    const second = h.hold(b, 40);
    return { s1, first, bAfter, c1, second, caught: T.state().caught };
  });
  check('one light on two raccoons fills only the nearer ring', n.s1.la && n.s1.lb && n.s1.a > 0.2 && n.s1.b === 0, n);
  check('the nearer is found, then the other fills from zero', n.c1 === 1 && n.bAfter === 0 && n.second >= 27 && n.caught === 2, n);
  await close();
}

// ===================================================================================================================
section('the flash');
{
  const { run, close } = await board();
  const r = await run((T, h) => {
    h.board(11);
    const id = T.spawn('scamp', { x: 160, y: 140, quiet: true });
    const c = h.rac(id), out = {};
    T.pointer(c.x + 12, c.y); T.click();
    let s = T.state(); out.miss = { caught: s.caught, dim: s.dim, score: s.score };
    h.park(); T.step(1);
    T.pointer(c.x, c.y); T.click();                       // still dimmed: nothing
    s = T.state(); out.whileDim = { caught: s.caught, lit: h.rac(id).lit };
    h.park();
    out.dimSteps = 1 + h.until((q) => !q.dim, 60);
    T.pointer(c.x, c.y - 12); T.click(); out.missY = T.state().dim; h.park(); h.until((q) => !q.dim, 60);
    T.pointer(c.x + 11, c.y + 11); T.click();
    s = T.state(); out.hit = { caught: s.caught, dim: s.dim, score: s.score, state: h.rac(id).state, pops: s.pops };
    return out;
  });
  check('a flash 12 px off its center misses: no find, no score, the light dims', r.miss.caught === 0 && r.miss.dim === true && r.miss.score === 0, r);
  check('a dimmed light finds and lights nothing', r.whileDim.caught === 0 && r.whileDim.lit === false, r);
  check('the dim lasts 0.4 s (24 steps)', r.dimSteps === 24 || r.dimSteps === 25, r.dimSteps);
  check('12 px above or below misses too', r.missY === true, r);
  check('a flash on its box (11 px, both ways) finds it at once: +150, no dim', r.hit.caught === 1 && r.hit.score === 150 && r.hit.dim === false && r.hit.state === 'found' && r.hit.pops.includes('+150'), r);

  const h2 = await run((T, h) => {
    h.board(12);
    const id = T.spawn('scamp', { spot: 2, state: 'hide', quiet: true });
    const before = h.rac(id);
    h.zap(id);
    return { hidden: before.hidden, catchable: before.catchable, caught: T.state().caught, state: h.rac(id).state };
  });
  check('a raccoon hiding behind a can is found by a flash on the can', h2.hidden && h2.catchable && h2.caught === 1 && h2.state === 'found', h2);
  await close();
}

// ===================================================================================================================
section('thieves');
{
  const { run, close } = await board();
  const first = await run((T, h) => {
    T.seed(21); T.tap(' '); h.park();
    let seen = -1, climbing = -1, alert = -1, clink = false;
    for (let i = 0; i <= 12 * 60; i++) {
      const s = T.state(), t = s.raccoons.find((r) => r.kind === 'thief');
      if (t && t.onBoard && seen < 0) seen = i;
      if (t && t.state === 'climb' && climbing < 0) climbing = i;
      if (s.alert && alert < 0) alert = i;
      if (s.clues.some((c) => c.text === 'CLINK')) clink = true;
      T.step(1);
    }
    const s = T.state(), t = s.raccoons.find((r) => r.kind === 'thief');
    return { seen: seen / 60, climbing: climbing / 60, alert: alert / 60, clink, kind: t && t.kind, state: t && t.state, tab: t && t.tab, tabs: s.tabs };
  });
  check('night 1 has its thief from the start: it sets out at 2.5 s and is on the board by 3 s', first.seen > 2.5 && first.seen <= 3, first);
  check('by 6 s it is climbing for a tab and "HEY! YOUR TAB!" has shown', first.climbing > 0 && first.climbing <= 6 && first.alert > 0 && first.alert <= 6 && first.clink, first);

  const soon = await run((T) => {
    const out = [];
    for (const [seed, n] of [[91, 2], [92, 3], [93, 4], [94, 6], [95, 9]]) {
      T.seed(seed); T.tap(' '); T.night(n); T.pointer(236, 50);
      let at = -1; for (let i = 0; i < 900; i++) { if (T.state().raccoons.some((r) => r.kind === 'thief')) { at = i / 60; break; } T.step(1); }
      const c = T.cfg;
      out.push({ n, at, title: c.nightTitle });
    }
    return out;
  });
  check('from night 2 the first thief of a night sets out as the night\'s title goes (1.8 s), on the fastest nights too',
    soon.every((o) => Math.abs(o.at - o.title) < 0.05), soon);

  const alley = await run((T, h) => {
    T.seed(96); T.tap(' ');
    const a = h.zapNext(600), b = h.zapNext(600);
    const thief = h.until((s) => s.raccoons.some((r) => r.kind === 'thief'), 60);
    // while that thief walks in, the alley is not left empty
    const next = h.until((s) => s.raccoons.some((r) => r.kind === 'scamp' && r.state !== 'found' && r.state !== 'leave'), 120);
    const t = T.state().raccoons.find((r) => r.kind === 'thief');
    return { a, b, thief, next: next / 60, thiefState: t && t.state };
  });
  check('night 1: the alley is not left empty while the thief walks in: a raccoon to find within 1.5 s', alley.a > 0 && alley.b > 0 && alley.thief >= 0 && alley.thiefState === 'toClimb' && alley.next >= 0 && alley.next <= 1.5, alley);

  const rescue = await run((T, h) => {
    h.board(5);
    const id = T.spawn('thief', { tab: 2 }), out = { path: [] };
    let last = '';
    for (let i = 0; i < 2400; i++) {
      const r = h.rac(id); if (!r) break;
      if (r.state !== last) { last = r.state; out.path.push(last); const s = T.state();
        if (last === 'tug') out.atTug = { tab: s.tabState[2], tabs: s.tabs, y: r.fy };
        if (last === 'back') out.atBack = { tab: s.tabState[2], tabs: s.tabs, carry: r.carry };
        if (last === 'carry') { out.atCarry = { y: r.fy, carry: r.carry }; break; } }
      T.step(1);
    }
    const score0 = T.state().score;
    out.steps = h.hold(id, 60);
    let s = T.state();
    out.after = { score: s.score - score0, caught: s.caught, tab: s.tabState[2], tabs: s.tabs, words: h.words() };
    T.step(40); s = T.state();
    out.landed = { tab: s.tabState[2], tabs: s.tabs };
    return out;
  });
  check('a thief runs in, climbs, shuffles to its tab, tugs, comes back down and carries it', rescue.path.join('>') === 'toClimb>climb>shimmy>tug>back>slide>carry', rescue.path.join('>'));
  check('while it tugs the tab is still there; once pulled it is held, and still counts until it leaves', rescue.atTug.tab === 'here' && rescue.atBack.tab === 'held' && rescue.atBack.tabs === 5 && rescue.atBack.carry, rescue);
  check('lighting the carrier finds it: +250 (100 + 150 thief), the tab flies back', rescue.steps > 0 && rescue.after.score === 250 && rescue.after.caught === 1 && rescue.after.tab === 'fly' && rescue.after.words.includes('GOT IT BACK!'), rescue);
  check('the tab lands back in its place', rescue.landed.tab === 'here' && rescue.landed.tabs === 5, rescue.landed);

  const esc = await run((T, h) => {
    h.board(6);
    const a = T.spawn('scamp', { x: 100, y: 150, quiet: true }), b = T.spawn('scamp', { x: 60, y: 150, quiet: true });
    h.zap(a); h.zap(b); h.park();
    const combo = T.state().combo;
    T.set({ comboT: 999 });                                 // keep the combo alive so the loss is what resets it
    const id = T.spawn('thief', { tab: 4 });
    let lastPos = null, words = [];
    for (let i = 0; i < 3000; i++) { const r = h.rac(id); if (!r) break; lastPos = r; T.step(1); for (const w of h.words()) if (!words.includes(w)) words.push(w); }
    const s = T.state();
    return { combo, comboAfter: s.combo, tabs: s.tabs, tab: s.tabState[4], lastX: lastPos.fx, lastY: lastPos.fy, words, mode: s.mode, said: s.said };
  });
  check('a thief nobody lights gets away along the ground at a side edge: the tab is lost as it leaves the board', esc.tabs === 4 && esc.tab === 'lost' && (esc.lastX < 4 || esc.lastX > 316) && esc.lastY > 120 && esc.words.includes('TAB GONE!'), esc);
  check('a lost tab resets the combo', esc.combo === 2 && esc.comboAfter === 1, esc);

  // The line under the tab strip: which tab is being stolen, until it is rescued or lost.
  const line = await run((T, h) => {
    h.board(7);
    const id = T.spawn('thief', { tab: 2 }), out = {};
    const al = () => T.state().alertLine, st = (name) => h.until((s) => { const r = s.raccoons.find((r) => r.id === id); return r && r.state === name; }, 2400);
    const hey = () => { let n = 0; for (let i = 0; i < 12; i++) { n = Math.max(n, T.find(['#ff4040'], 28, 42).length); T.step(1); } return n; };   // it blinks: the most red in 12 steps
    st('climb'); T.step(30); out.climb = al(); T.set({ alertT: 2 }); out.heyClimb = hey();
    st('tug'); out.tug = al(); out.tugSaid = T.state().said; out.yellow = T.find(['#ffd84a'], 14, 24).length; T.set({ alertT: 2 }); out.heyTug = hey();
    T.step(30); out.tugLater = al();
    st('carry'); out.carry = al(); out.slotRed = T.find(['#ff4040', '#96283e'], 1, 13).filter((p) => p[0] >= 124 && p[0] < 184).length;
    out.steps = h.hold(id, 60); out.back = al(); out.backSaid = T.state().said; out.green = T.find(['#7dff86'], 14, 24).length;
    T.step(90); out.back90 = al(); T.step(8); out.back98 = al();
    return out;
  });
  check('no line while a thief only climbs', line.climb === null, line.climb);
  check('when it tugs a tab a yellow line names the tab and the live region says it is pulling at it, with what to do; the red "HEY! YOUR TAB!" shows while it climbs and never with the yellow line', line.tug && line.tug.kind === 'steal' && line.tug.text === 'A RACCOON IS STEALING CAT VIDEOS! LIGHT IT UP!' && line.yellow > 100 && /pulling at CAT VIDEOS\. Light it up/.test(line.tugSaid) && line.heyClimb > 100 && line.heyTug === 0, line);
  check('the line stays while it tugs and carries, and the empty place is marked in red', line.tugLater && line.tugLater.kind === 'steal' && line.carry && line.carry.text === line.tug.text && line.slotRed > 20, line);
  check('on a rescue a green "CAT VIDEOS IS BACK!" shows for 1.6 s, and is said', line.steps > 0 && line.back && line.back.kind === 'back' && line.back.text === 'CAT VIDEOS IS BACK!' && line.green > 40 && /CAT VIDEOS is back/.test(line.backSaid) && line.back90 && line.back90.kind === 'back' && line.back98 === null, line);

  const lineEnds = await run((T, h) => {
    h.board(8);
    const out = {}, al = () => T.state().alertLine;
    const a = T.spawn('thief', { tab: 4, state: 'carry', x: 300, dir: 1 });
    T.step(1); out.steal = al();
    h.until((s) => s.tabs === 4, 600); out.gone = al(); out.goneSaid = T.state().said;
    T.step(120); out.gone120 = al(); T.step(16); out.gone136 = al();
    const b = T.spawn('thief', { tab: 1, state: 'tug' }); T.step(2); out.tug = al();
    h.zap(b); out.safe = al(); out.safeSaid = T.state().said; out.safeWords = h.words(); out.tab = T.state().tabState[1];
    T.step(100);
    T.spawn('thief', { tab: 0, state: 'carry', x: 100 }); T.spawn('thief', { tab: 3, state: 'carry', x: 200 }); T.step(1); out.two = al();
    h.until((s) => s.tabs === 2, 900); T.spawn('thief', { tab: 1, state: 'carry', x: 300, dir: 1 }); h.until((s) => s.tabs === 1, 900); out.oneSaid = T.state().said;
    return out;
  });
  check('on a loss a red "DOC FINAL(2) IS GONE!" shows for 2.2 s, and is said', lineEnds.steal.kind === 'steal' && lineEnds.gone && lineEnds.gone.kind === 'gone' && lineEnds.gone.text === 'DOC FINAL(2) IS GONE!' && /DOC FINAL\(2\) is gone/.test(lineEnds.goneSaid) && lineEnds.gone120 && lineEnds.gone120.kind === 'gone' && lineEnds.gone136 === null && /4 tabs left\./.test(lineEnds.goneSaid) && /1 tab left\./.test(lineEnds.oneSaid), lineEnds);
  check('a thief found while it still tugs: "TAXES (DUE) IS SAFE!", the tab never left', lineEnds.tug.text === 'A RACCOON IS STEALING TAXES (DUE)! LIGHT IT UP!' && lineEnds.safe.kind === 'back' && lineEnds.safe.text === 'TAXES (DUE) IS SAFE!' && lineEnds.tab === 'here' && /TAXES \(DUE\) is safe/.test(lineEnds.safeSaid) && lineEnds.safeWords.includes('HANDS OFF!') && !lineEnds.safeWords.includes('GOT IT BACK!'), lineEnds);
  check('two thefts at once are named on the one line', lineEnds.two && lineEnds.two.text === 'RACCOONS ARE STEALING INBOX (9999) AND PIZZA NEARBY!', lineEnds.two);
  const three = await run((T, h) => {
    h.board(77, 9);
    const a = T.spawn('thief', { tab: 0, state: 'tug' }), b = T.spawn('thief', { tab: 2, state: 'tug' }), c = T.spawn('thief', { tab: 4, state: 'tug' });
    T.step(1); const all = T.state().alertLine;
    h.zap(a); const said = T.state().said, two = T.state().alertLine;
    return { all, two, said, fits: all && all.text.length * 4 < 320 };
  });
  check('three thefts at once (late nights) are counted on the line, and it fits', three.all && three.all.kind === 'steal' && three.all.text === 'RACCOONS ARE STEALING 3 TABS! LIGHT THEM UP!' && three.fits, three);
  check('with one of the three found the other two are named again, and said', three.two && three.two.text === 'RACCOONS ARE STEALING CAT VIDEOS AND DOC FINAL(2)!' && /still stealing CAT VIDEOS and DOC FINAL\(2\)\. Light them up\./.test(three.said), three);

  // One theft ending must not hide the warning for a tab that can still be saved.
  const overlap = await run((T, h) => {
    h.board(9);
    const al = () => T.state().alertLine, out = {};
    T.spawn('thief', { tab: 4, state: 'carry', x: 300, dir: 1 });            // about to get away at the right
    const b = T.spawn('thief', { tab: 1, state: 'carry', x: 160, dir: -1 });  // a long way from either edge
    T.step(1); out.both = al();
    out.steps = h.until((s) => s.tabs === 4, 600);
    out.afterLoss = al(); out.said = T.state().said; out.bCatchable = !!(h.rac(b) && h.rac(b).catchable);
    T.step(30); out.later = al();
    h.zap(b); out.afterRescue = al(); out.saidRescue = T.state().said;
    return out;
  });
  check('a tab lost while another is being carried: the line goes on naming the one that can be saved, and it is said',
    overlap.steps > 0 && overlap.both.kind === 'steal' && overlap.bCatchable && overlap.afterLoss && overlap.afterLoss.kind === 'steal' &&
    overlap.afterLoss.text === 'A RACCOON IS STEALING TAXES (DUE)! LIGHT IT UP!' && overlap.later && overlap.later.kind === 'steal' &&
    /DOC FINAL\(2\) is gone/.test(overlap.said) && /still stealing TAXES \(DUE\)/.test(overlap.said), overlap);
  check('and once that one is rescued the line says so', overlap.afterRescue && overlap.afterRescue.kind === 'back' && overlap.afterRescue.text === 'TAXES (DUE) IS BACK!' && !/still stealing/.test(overlap.saidRescue), overlap);

  // The line names a theft only while its thief can still be caught. The tab is lost, and the thief is out of the
  // picture, on the step its middle leaves the board: nothing that cannot be caught stays on the board, and a click
  // where it left is an ordinary miss (the light dims 0.4 s).
  const honest = await run((T, h) => {
    const rows = [];
    for (const [night, side] of [[1, -1], [1, 1], [11, -1], [20, 1]]) {
      h.board(300 + night + side, night);
      const id = T.spawn('thief', { tab: 2, state: 'carry', x: side < 0 ? 40 : 280, dir: side });
      let lied = 0, lostAt = -1, goneAt = -1, offSeen = 0, last = null;
      for (let i = 0; i < 900 && goneAt < 0; i++) {
        T.step(1);
        const s = T.state(), r = s.raccoons.find((q) => q.id === id), line = s.alertLine;
        if (s.tabState[2] === 'lost' && lostAt < 0) lostAt = i;
        if (!r) { goneAt = i; break; }
        last = { x: r.x, y: r.y };
        if (!r.onBoard) offSeen++;
        if (line && line.kind === 'steal' && !r.catchable) lied++;
      }
      const thieves = T.state().raccoons.filter((q) => q.kind === 'thief').length;
      T.pointer(side < 0 ? 4 : 316, last.y); const c0 = T.state().caught; T.click();
      rows.push({ night, side, lied, lostAt, goneAt, offSeen, thieves, miss: { caught: T.state().caught - c0, dim: T.state().dim, tabs: T.state().tabs } });
    }
    return rows;
  });
  check('the line never says LIGHT IT UP for a thief that cannot be caught: the tab is lost and the thief is gone from the picture on the step it leaves the board (either side, early and late nights); a click there afterwards is an ordinary miss',
    honest.every((r) => r.lied === 0 && r.lostAt > 0 && r.goneAt === r.lostAt && r.offSeen === 0 && r.thieves === 0 && r.miss.caught === 0 && r.miss.dim === true && r.miss.tabs === 4), honest);

  // One tab getting away must not cost the other. With no runner left to click, the thief still on the board is
  // caught at once.
  const after = await run((T, h) => {
    h.board(719, 11);
    const a = T.spawn('thief', { tab: 0, state: 'carry', x: 2.4, dir: -1 }), b = T.spawn('thief', { tab: 4, state: 'carry', x: 300, dir: 1 });
    T.step(1);
    const out = { tabsAfterA: T.state().tabs, line: T.state().alertLine && T.state().alertLine.text, aLeft: !h.rac(a) };
    h.zap(b); out.caught = T.state().caught; out.tabs = T.state().tabs; out.bTab = T.state().tabState[4];
    return out;
  });
  check('when one thief gets away the other can be caught at once: the one that left is not on the board to be clicked',
    after.tabsAfterA === 4 && /DOC FINAL/.test(after.line || '') && after.aLeft && after.caught === 1 && after.tabs === 4 && after.bTab !== 'lost', after);
  const lastOut = await run((T, h) => {
    h.board(78);
    for (let i = 0; i < 5; i++) T.spawn('thief', { tab: i, state: 'carry', x: 6 + i * 6, dir: -1 });
    const steps = h.until((s) => s.mode === 'over', 900);
    return { steps, tabs: T.state().tabs, runners: T.state().raccoons.filter((r) => r.kind === 'thief').length };
  });
  check('when the last tab goes, no thief is left running at the edge of the game-over picture', lastOut.steps > 0 && lastOut.tabs === 0 && lastOut.runners === 0, lastOut);


  const pre = await run((T, h) => {
    h.board(4);
    const id = T.spawn('thief', { tab: 1, state: 'climb', y: 90 });
    T.step(2); h.zap(id);
    const s = T.state();
    return { score: s.score, tab: s.tabState[1], tabs: s.tabs };
  });
  check('a thief found before it pulls still pays the thief bonus (100 + 50 + 150)', pre.score === 300 && pre.tab === 'here' && pre.tabs === 5, pre);

  // "HEY! YOUR TAB!" goes with the last thief.
  const hey = await run((T, h) => {
    h.board(5);
    const id = T.spawn('thief', { tab: 1 });
    const steps = h.until((s) => s.alert, 1200), before = T.state().alert;
    h.zap(id); const after = T.state().alert; T.step(30);
    return { steps, before, after, later: T.state().alert, caught: T.state().caught };
  });
  check('the climb warning ends when its only thief is found', hey.steps > 0 && hey.before === true && hey.caught === 1 && hey.after === false && hey.later === false, hey);

  // The rescue window, measured from the state: from the step a thief is first seen tugging to the last step it can
  // still be caught, and to the step its tab is lost. Every tab (so every route it climbs), early and late nights.
  const win = await run((T, h) => {
    const rows = [];
    const measure = (night, tab, flicker) => {
      h.board(200 + night * 10 + tab, night);
      const away = () => T.pointer(65, 70);                  // a place the light reaches no pipe, ledge or ground from
      away();
      const id = T.spawn('thief', { tab });
      let tug = -1, lastCatch = -1, lost = -1, route = null, gaps = 0;
      for (let i = 1; i <= 3600 && lost < 0; i++) {
        const r0 = h.rac(id);
        // a light that comes and goes on it: lit two steps in three, never long enough to fill its ring
        if (flicker && r0 && tug >= 0) { if (i % 30 < 20) T.pointer(r0.x, r0.y); else away(); }
        T.step(1);
        const s = T.state(), r = s.raccoons.find((q) => q.id === id);
        if (r && r.state === 'tug' && tug < 0) { tug = i; route = Math.round(r.fx); }
        if (tug >= 0 && r && r.catchable) { if (lastCatch >= 0 && lastCatch !== i - 1) gaps++; lastCatch = i; }
        if (s.tabState[tab] === 'lost') lost = i;
        if (s.caught > 0) break;
      }
      rows.push({ night, tab, flicker: !!flicker, tempo: T.state().tempo, route, catchable: (lastCatch - tug) / 60, toLoss: (lost - tug) / 60, gaps, tug, lost });
    };
    for (const night of [2, 5, 11, 20]) for (let tab = 0; tab < 5; tab++) measure(night, tab, false);
    for (let tab = 0; tab < 5; tab++) measure(20, tab, true);
    return { rows, min: T.cfg.minSteal };
  });
  const short = win.rows.filter((r) => !(r.tug > 0 && r.lost > 0 && r.gaps === 0 && r.catchable >= win.min / r.tempo - 0.02 && r.toLoss >= r.catchable));
  check('nights 2, 5, 11, 20, every tab: from its first tug a thief can be caught for at least CFG.minSteal (4 s) of the raccoons\' clock (a third of a second on night 20) without a break, and only then is the tab lost; a light flickering on it does not shorten that',
    win.min === 4 && win.rows.length === 25 && win.rows[24].tempo > 11.9 && short.length === 0, short.length ? short : win.rows.map((r) => `n${r.night} t${r.tab}${r.flicker ? ' lit' : ''} ${r.catchable.toFixed(2)}/${r.toLoss.toFixed(2)}`).join(', '));
  console.log('      shortest rescue window: ' + JSON.stringify(win.rows.slice().sort((a, b) => a.catchable - b.catchable)[0]));

  const two = await run((T, h) => {
    T.seed(31); T.tap(' '); T.night(6); h.park();
    let max = 0, sameTab = false, seen = 0;
    for (let i = 0; i < 70 * 60 && T.state().mode === 'play'; i++) {
      const th = T.state().raccoons.filter((r) => r.kind === 'thief' && r.state !== 'found' && r.state !== 'leave');
      max = Math.max(max, th.length); if (th.length) seen++;
      if (th.length === 2 && th[0].tab === th[1].tab) sameTab = true;
      T.step(1);
    }
    return { max, sameTab, seen, tabs: T.state().tabs };
  });
  check('later nights: thieves come by themselves, at most 2 at once, each for its own tab', two.max >= 1 && two.max <= 2 && !two.sameTab && two.seen > 0, two);
  await close();
}

// ===================================================================================================================
section('game over and restart');
{
  const { run, close } = await board();
  const r = await run((T, h) => {
    h.board(3);
    const out = { tabs: [] };
    for (let i = 0; i < 5; i++) { T.spawn('thief', { tab: i, state: 'carry', x: 6 + i * 6, dir: -1 }); }
    out.rowInPlay = T.find(['#ffdb52'], 171, 180).length;                                              // the score's yellow in the bottom row
    for (let i = 0; i < 600 && T.state().mode === 'play'; i++) { T.step(1); const n = T.state().tabs; if (out.tabs[out.tabs.length - 1] !== n) out.tabs.push(n); }
    let s = T.state(); out.over = { mode: s.mode, tabs: s.tabs, said: s.said, floating: s.clues.length + s.pops.length + s.parts, row: T.find(['#ffdb52'], 171, 180).length };
    T.tap(' '); out.atOnce = T.state().mode;
    T.step(34); T.tap(' '); T.click(); out.at057 = { mode: T.state().mode, t: T.state().overTime };
    T.step(3); T.tap(' ');
    s = T.state(); out.again = { mode: s.mode, score: s.score, tabs: s.tabs, night: s.night, caught: s.caught, combo: s.combo, tabState: s.tabState.join() };
    return out;
  });
  check('each tab carried off counts down; 0 tabs ends the game', r.tabs.join() === '5,4,3,2,1,0' || r.tabs.join() === '4,3,2,1,0', r.tabs.join());
  check('game over: mode over, 0 tabs, the result is said, and no word, number or flying bit is left over from play', r.over.mode === 'over' && r.over.tabs === 0 && /real tabs are safe/i.test(r.over.said) && /Click or press Space to play again/.test(r.over.said) && r.over.floating === 0 && r.rowInPlay > 0 && r.over.row === 0, r.over);
  check('Space and a click are ignored for the first 0.6 s of game over', r.atOnce === 'over' && r.at057.mode === 'over' && r.at057.t < 0.6, r);
  check('after 0.6 s Space starts a fresh game: night 1, score 0, 5 tabs', r.again.mode === 'play' && r.again.score === 0 && r.again.tabs === 5 && r.again.night === 1 && r.again.caught === 0 && r.again.tabState === 'here,here,here,here,here', r.again);

  const edge = await run((T, h) => {
    h.board(3);
    for (let i = 0; i < 4; i++) T.spawn('thief', { tab: i, state: 'carry', x: 4, dir: -1 });
    h.until((s) => s.tabs === 1, 600);
    T.spawn('thief', { tab: 4, state: 'carry', x: -33.9, dir: -1 });
    T.set({ clear: true });                                  // the night would clear on this very step
    T.step(1);
    return { mode: T.state().mode, tabs: T.state().tabs };
  });
  check('the last tab lost on the step a night would clear ends the game (no banner with 0 tabs)', edge.mode === 'over' && edge.tabs === 0, edge);
  await close();
}

// ===================================================================================================================
section('the cat');
{
  const { run, close } = await board();
  const r = await run((T, h) => {
    h.board(9, 2);
    const a = T.spawn('scamp', { x: 100, y: 150, quiet: true }), b = T.spawn('scamp', { x: 60, y: 150, quiet: true });
    h.zap(a); h.zap(b); h.park(); T.set({ comboT: 999 });
    const out = { before: { score: T.state().score, combo: T.state().combo, caught: T.state().caught } };
    T.spawn('cat', { x: 300 });
    T.step(1);
    const cat = T.state().cat; out.cat = cat;
    out.listed = T.state().raccoons.some((q) => q.kind === 'cat') || T.state().raccoons.length !== 2;
    T.pointer(cat.x, cat.y); T.step(24);
    out.at24 = { words: h.words(), hold: T.state().cat.hold };
    T.step(4);
    const s = T.state();
    out.after = { score: s.score, combo: s.combo, caught: s.caught, words: h.words(), state: s.cat && s.cat.state, pops: s.pops, kinds: s.raccoons.map((q) => q.kind).join() };
    T.step(600);
    out.left = T.state().cat === null;
    return out;
  });
  check('the cat is never in raccoons', r.listed === false && !r.after.kinds.includes('cat'), r);
  check('0.4 s of light on the cat does nothing yet', !r.at24.words.includes('MEOW!') && r.at24.hold > 0.8, r.at24);
  check('0.45 s of light on the cat: MEOW!, it arches, no points, no find', r.after.words.includes('MEOW!') && r.after.state === 'arch' && r.after.score === r.before.score && r.after.caught === r.before.caught && r.after.pops.includes('NOT A RACCOON'), r.after);
  check('a lit cat resets the combo', r.before.combo === 2 && r.after.combo === 1, r);
  check('the cat then leaves', r.left);

  const f = await run((T, h) => {
    h.board(9, 2);
    T.spawn('cat', { x: 300 }); T.step(1);
    const cat = T.state().cat;
    T.pointer(cat.x, cat.y); T.click();
    const s = T.state();
    return { dim: s.dim, score: s.score, caught: s.caught, words: h.words() };
  });
  check('a flash on the cat is a miss (the light dims, HISS!)', f.dim === true && f.score === 0 && f.caught === 0 && f.words.includes('HISS!'), f);

  const sched = await run((T, h) => {
    T.seed(41); T.tap(' '); h.park();
    let n1 = false; for (let i = 0; i < 25 * 60; i++) { T.step(1); if (T.state().cat) n1 = true; }
    T.night(2); h.park();
    const at = h.until((s) => !!s.cat, 20 * 60);
    return { n1, at: at / 60, y: T.state().cat && T.state().cat.y };
  });
  check('no cat on night 1; from night 2 it comes by itself and sits on the fence', sched.n1 === false && sched.at >= 0 && sched.y < 90, sched);
  await close();
}

// ===================================================================================================================
section('Pashmak');
{
  const { run, close } = await board();
  const nat = await run((T, h) => {
    T.seed(51); T.tap(' '); h.park();
    const none = T.state().pashmak === null;
    h.zapNext(600); T.step(1);
    const came = T.state().pashmak !== null, t = T.state().nightTime;
    const on = h.until((s) => s.pashmak && s.pashmak.onBoard, 600);
    let visits = 1, was = true;
    for (let i = 0; i < 60 * 60 && T.state().mode === 'play'; i++) { T.step(1); const p = !!T.state().pashmak; if (p && !was) visits++; was = p; }
    return { none, came, t, on, visits, mode: T.state().mode, night: T.state().night };
  });
  check('Pashmak comes in right after the first find of night 1', nat.none && nat.came && nat.on >= 0, nat);
  check('one visit a night', nat.visits === 1 && nat.night === 1, nat);

  const fb = await run((T, h) => {
    T.seed(52); T.tap(' '); h.park();
    const at = h.until((s) => !!s.pashmak, 30 * 60);
    return { at: at / 60, cfg: T.cfg.pomFallback };
  });
  check('with no find at all he still comes (by 16 s), so a first game sees him in 30 s', fb.at > 0 && fb.at <= fb.cfg + 0.1 && fb.at < 30, fb);

  const pet = await run((T, h) => {
    h.board(53);
    const a = T.spawn('scamp', { spot: 2, state: 'hide', quiet: true }), b = T.spawn('scamp', { x: 60, y: 150, quiet: true }), c = T.spawn('thief', { tab: 0, state: 'climb', y: 80 });
    T.pashmak({ x: 160, sit: 60 }); T.step(1);
    const out = { hiddenBefore: h.rac(a).hidden }, p = T.state().pashmak;
    T.pointer(p.x, p.y); T.step(24); out.at24 = T.state().score;
    T.step(4);
    let s = T.state();
    out.tag = s.tag; out.num = s.popsAt.find((q) => q.text === '+300'); out.woof = s.clues.find((c) => c.text === 'WOOF!');
    out.pet = { score: s.score, freeze: s.freeze, words: h.words(), pops: s.pops, petted: s.pashmak.petted, states: [a, b, c].map((i) => h.rac(i).state).join(), hidden: h.rac(a).hidden, dim: s.dim, caught: s.caught };
    h.park();
    const pos0 = [a, b, c].map((i) => [h.rac(i).x, h.rac(i).y]).join();
    T.step(60);
    out.still = pos0 === [a, b, c].map((i) => [h.rac(i).x, h.rac(i).y]).join();
    // once a visit: the light and a click do nothing more, and a click on him is never a miss
    for (let i = 0; i < 40; i++) { const q = T.state().pashmak; T.pointer(q.x, q.y); T.step(1); }
    T.click();
    s = T.state(); out.again = { score: s.score, dim: s.dim, freeze: s.freeze };
    h.park();
    out.findFrozen = h.hold(b, 40); out.afterFind = T.state().caught;
    out.thawAt = h.until((q) => q.freeze === 0, 400);
    T.step(30);
    out.thawed = [a, c].map((i) => h.rac(i) && h.rac(i).state).join();
    return out;
  });
  check('0.4 s of light on Pashmak is not yet a pet; 0.45 s is: +300, WOOF!, hearts', pet.at24 === 0 && pet.pet.score === 300 && pet.pet.words.includes('WOOF!') && pet.pet.pops.includes('+300') && pet.pet.petted, pet);
  // The number is drawn twice as big for its first moment: its rim ends 11 rows under its y. The tag's rim starts 1 row
  // over its y. It starts 2 clear rows over the tag and floats up from there.
  const gap = pet.num && pet.tag ? pet.tag[1] - 1 - (pet.num.y + 11) - 1 : -1;
  check('the +300 starts 2 px over the name tag and floats up; WOOF! is beside the dog, under the tag', pet.num && pet.num.big && gap >= 2 && gap <= 4 && pet.woof && pet.woof.y - 1 > pet.tag[1] + pet.tag[3] + 1, { gap, num: pet.num, tag: pet.tag, woof: pet.woof });
  check('the pet freezes every raccoon on the board for 3 s, the thief on its pipe too, and the one in hiding pops out', pet.pet.states === 'frozen,frozen,frozen' && pet.pet.freeze > 2.9 && pet.pet.freeze <= 3 && pet.hiddenBefore === true && pet.pet.hidden === false, pet.pet);
  check('frozen raccoons stay put', pet.still);
  const dark = await run((T, h) => {
    h.board(58); T.pashmak({ x: 160, sit: 60 }); T.step(30);
    const out = { before: T.state().tag }, p = T.state().pashmak;
    out.sniffAt = h.until((q) => q.clues.some((c) => c.text === 'SNIFF SNIFF'), 200) / 60;
    T.pointer(p.x, p.y); T.step(3); out.lit = !!T.state().tag;
    h.park(); T.step(30);
    const s = T.state(); out.after = [s.tag, s.pashmak.petted, s.score];
    return out;
  });
  check('Pashmak shows his name tag only while the light is on him (a touch does not keep him found, and is not a pet); in the dark his sniffing gives him away', dark.before === null && dark.lit && dark.after.join() === ',false,0' && dark.sniffAt >= 0 && dark.sniffAt < 3, dark);
  check('one pet a visit: more light or a click gives nothing, and a click on him never dims the light', pet.again.score === 300 && pet.again.dim === false, pet.again);
  check('a frozen raccoon can be found', pet.findFrozen > 0 && pet.afterFind === 1, pet);
  check('the freeze ends and they move again', pet.thawAt > 0 && !pet.thawed.includes('frozen'), pet);
  check('a pet is never a miss or a find', pet.pet.dim === false && pet.pet.caught === 0);

  const fl = await run((T, h) => {
    h.board(54);
    T.pashmak({ x: 200, sit: 60 }); T.step(1);
    const p = T.state().pashmak; T.pointer(p.x, p.y); T.click();
    const s = T.state();
    return { score: s.score, dim: s.dim, freeze: s.freeze, petted: s.pashmak.petted };
  });
  check('a flash on Pashmak pets him at once (+300), no dim', fl.score === 300 && fl.dim === false && fl.petted && fl.freeze === 3, fl);

  const off = await run((T, h) => {
    h.board(57); T.pashmak({ x: 200, sit: 60 }); T.step(1);
    const p = T.state().pashmak; T.pointer(p.x, p.y); T.click(); h.park();
    return { gone: h.until((s) => !s.pashmak, 600) / 60 };
  });
  check('once petted he runs off the board within 5 s, so the next night gets its own visit', off.gone > 0 && off.gone <= 5, off);

  const ti = await run((T) => {
    T.seed(56);
    let seen = false; for (let i = 0; i < 25 * 60; i++) { T.step(1); if (T.state().pashmak) seen = true; }
    const s = T.state();
    return { seen, mode: s.mode, score: s.score, caught: s.caught, racs: s.raccoons.length };
  });
  check('on the title raccoons roam and no second Pashmak walks under the big one by the name; nothing scores', !ti.seen && ti.mode === 'title' && ti.score === 0 && ti.caught === 0 && ti.racs > 0, ti);
  await close();
}

// ===================================================================================================================
section('cart rider and trench coat');
{
  const { run, close } = await board();
  const cart = await run((T, h) => {
    h.board(61, 3);
    const id = T.spawn('cart', { x: 150 }); T.step(1);
    const e = h.rac(id), out = { kind: e.kind, catchable: e.catchable };
    out.steps = h.hold(id, 60);
    const s = T.state();
    out.after = { caught: s.caught, nightCaught: s.nightCaught, score: s.score, words: h.words(), combo: s.combo, kinds: s.raccoons.map((r) => r.kind + ':' + r.state).join() };
    return out;
  });
  check('the cart rider is one thing to find, with two raccoons', cart.kind === 'cart' && cart.catchable, cart);

  // A cart found one short of the goal finds two; the HUD's count stops at the goal.
  const over = await run((T, h) => {
    h.board(62, 3);
    const need = T.state().need; T.set({ nightCaught: need - 1 });
    const id = T.spawn('cart', { x: 150 }); T.step(1);
    h.hold(id, 60);
    const s = T.state();
    return { need, mode: s.mode, nightCaught: s.nightCaught, shown: s.foundShown, caught: s.caught };
  });
  check('a cart found one short of the goal clears the night and the count shown stops at the goal', over.mode === 'banner' && over.nightCaught === over.need + 1 && over.shown === over.need && over.caught === 1, over);
  check('one find stops both: one catch (caught +1), 2 toward the night, JOYRIDE OVER, 200 x the combo of two (400)', cart.steps > 0 && cart.after.caught === 1 && cart.after.nightCaught === 2 && cart.after.words.includes('JOYRIDE OVER!') && cart.after.score === 400 && cart.after.combo === 2, cart.after);

  const coat = await run((T, h) => {
    h.board(62, 3);
    const id = T.spawn('trench', { x: 160, y: 150 }); T.step(1);
    const e = h.rac(id), out = { entry: { kind: e.kind, catchable: e.catchable, onBoard: e.onBoard } };
    T.pointer(e.x, e.y); T.step(24); out.at24 = T.state().raccoons.map((r) => r.kind).join();
    T.step(4);
    let s = T.state();
    out.after = { kinds: s.raccoons.map((r) => r.kind).sort().join(), caught: s.caught, score: s.score, words: h.words(), dim: s.dim };
    h.park(); T.step(50);
    const q = T.state().raccoons.find((r) => r.kind === 'coat');
    h.zap(q.id); s = T.state();
    out.find = { caught: s.caught, score: s.score, words: h.words() };
    return out;
  });
  check('the trench coat is on the board but is not a find by itself', coat.entry.kind === 'trench' && coat.entry.catchable === false && coat.entry.onBoard, coat.entry);
  check('0.45 s of light drops the coat: NOT A PERSON!, two raccoons run, no find yet', coat.at24 === 'trench' && coat.after.kinds === 'coat,coat' && coat.after.caught === 0 && coat.after.score === 0 && coat.after.words.includes('NOT A PERSON!'), coat);
  check('each coat raccoon is then a find worth 50 more (flash: 100 + 50 + 50)', coat.find.caught === 1 && coat.find.score === 200 && coat.find.words.includes('BUSTED!'), coat.find);

  const cf = await run((T, h) => {
    h.board(63, 3);
    const id = T.spawn('trench', { x: 160, y: 150 }); T.step(1);
    h.zap(id);
    const s = T.state();
    return { kinds: s.raccoons.map((r) => r.kind).sort().join(), dim: s.dim };
  });
  check('a flash on the coat drops it too, and is not a miss', cf.kinds === 'coat,coat' && cf.dim === false, cf);

  const sched = await run((T, h) => {
    const out = {};
    T.seed(64); T.tap(' '); h.park();
    let ev = false, hat = false;
    for (let i = 0; i < 30 * 60; i++) { T.step(1); const s = T.state(); if (s.event) ev = true; if (s.raccoons.some((r) => r.hat)) hat = true; }
    out.night1 = { ev, hat };
    for (const n of [3, 4]) {
      T.seed(64 + n); T.tap(' '); T.night(n); h.park();
      const kinds = new Set();
      for (let i = 0; i < 40 * 60 && T.state().mode === 'play'; i++) { T.step(1); for (const r of T.state().raccoons) { kinds.add(r.kind); } }
      out['night' + n] = [...kinds].sort().join();
    }
    return out;
  });
  check('night 1 has no cart, coat or hats', !sched.night1.ev && !sched.night1.hat, sched);
  check('from night 3 the cart and the coat come by themselves', (sched.night3 + sched.night4).includes('cart') && (sched.night3 + sched.night4).includes('trench'), sched);

  const hat = await run((T, h) => {
    h.board(65, 2);
    const id = T.spawn('cone', { x: 80, y: 150 }); T.step(30);
    const e = h.rac(id); const out = { kind: e.kind, hat: e.hat, catchable: e.catchable };
    h.zap(id); const s = T.state();
    out.after = { caught: s.caught, hat: h.rac(id).hat, words: h.words() };
    return out;
  });
  check('a cone head is a raccoon under a cone; found, the cone comes off', hat.kind === 'cone' && hat.hat === 'cone' && hat.catchable && hat.after.caught === 1 && hat.after.hat === '' && hat.after.words.includes('CONE HEAD!'), hat);
  await close();
}

// ===================================================================================================================
section('walls, corners and the edge of the board');
{
  const { page, close } = await board();
  const run = runner(page);

  // The light comes and goes (4 steps on it, 4 off), so the ring never fills and the raccoon keeps fleeing to the wall.
  const wall = await run((T, h) => {
    const out = {};
    for (const [side, x0] of [['left', 44], ['right', 276]]) {
      h.board(81); const id = T.spawn('scamp', { x: x0, y: 150, quiet: true }); T.step(1);
      const o = { minX: 999, maxX: -999, corner: 0, onSpot: 0, run: 0, catchableInCorner: true, wholeInCorner: true, leftWall: -1, states: [] };
      let px = null, cornered = -1;
      for (let i = 0; i < 300; i++) {
        const r = h.rac(id); if (!r || r.state === 'found') { o.gone = i; break; }
        if (i % 8 < 4) T.pointer(r.x + (side === 'left' ? 18 : -18), r.y); else h.park();
        T.step(1);
        const q = h.rac(id); if (!q) break;
        o.minX = Math.min(o.minX, q.x); o.maxX = Math.max(o.maxX, q.x);
        if (o.states[o.states.length - 1] !== q.state) o.states.push(q.state);
        if (q.state === 'corner') { o.corner++; if (cornered < 0) cornered = i; if (!q.catchable) o.catchableInCorner = false; if (q.x < 13 || q.x > 307) o.wholeInCorner = false; }
        // running on the spot: in a running state and not moving
        if (q.state === 'bolt' && px !== null && Math.abs(q.x - px) < 0.01) { o.run++; o.onSpot = Math.max(o.onSpot, o.run); } else o.run = 0;
        if (cornered >= 0 && o.leftWall < 0 && q.state !== 'corner' && (side === 'left' ? q.x > 40 : q.x < 280)) o.leftWall = i - cornered;
        px = q.x;
      }
      o.caught = T.state().caught; out[side] = o;
    }
    // the light held on a cornered raccoon finds it
    h.board(82); const id = T.spawn('scamp', { x: 44, y: 150, quiet: true }); T.step(1);
    for (let i = 0; i < 200 && (h.rac(id) || {}).state !== 'corner'; i++) { const r = h.rac(id); if (i % 8 < 4) T.pointer(r.x + 18, r.y); else h.park(); T.step(1); }
    out.held = { state: (h.rac(id) || {}).state, steps: h.hold(id, 60), caught: T.state().caught };
    out.cfg = { wallX: T.cfg.wallX, cornerTime: T.cfg.cornerTime };
    return out;
  });
  for (const side of ['left', 'right']) {
    const o = wall[side];
    check(`a raccoon chased to the ${side} wall cowers there for 0.4 s, whole on the board and still catchable`,
      o.corner >= 20 && o.corner <= 30 * Math.ceil(300 / 60) && o.catchableInCorner && o.wholeInCorner && o.minX >= wall.cfg.wallX - 0.01 && o.maxX <= 320 - wall.cfg.wallX + 0.01 && o.states.includes('corner'), o);
    check(`then it darts out along the ground, off the ${side} wall within 1.5 s; it never runs on the spot`, o.leftWall > 0 && o.leftWall <= 90 && o.onSpot <= 1 && o.caught === 0, o);
  }
  check('the light held on a cornered raccoon finds it', wall.held.state === 'corner' && wall.held.steps > 0 && wall.held.caught === 1, wall.held);

  // With the light parked on the ground a raccoon beside it stays busy on its own side: it does not shuttle at the rim.
  const rim = await run((T, h) => {
    h.board(83); const id = T.spawn('scamp', { x: 30, y: 140, quiet: true, t: 0.4 }); T.pointer(60, 150);
    let bolts = 0, prev = '', crossed = false;
    for (let i = 0; i < 1500; i++) { T.step(1); const r = h.rac(id); if (!r) break; if (r.state === 'bolt' && prev !== 'bolt') bolts++; prev = r.state; if (r.x > 100) crossed = true; }
    return { bolts, crossed, caught: T.state().caught };
  });
  check('beside a parked light a raccoon keeps to its own side: in 25 s it runs into the rim at most 3 times and is not found by itself', rim.bolts <= 3 && rim.caught === 0, rim);

  // A pet freezes only what is on the board.
  const edge = await run((T, h) => {
    h.board(84);
    const inId = T.spawn('scamp', { x: 120, y: 150, quiet: true }), outId = T.spawn('scamp', { side: 1 });
    T.pashmak({ x: 200, sit: 60 }); T.step(1);
    const before = h.rac(outId);
    const p = T.state().pashmak; T.pointer(p.x, p.y); T.click(); h.park();
    const o = { before: { x: before.x, onBoard: before.onBoard }, in: h.rac(inId).state, out: h.rac(outId).state, freeze: T.state().freeze };
    T.step(40); const later = h.rac(outId); o.moved = later.x < before.x - 5; o.laterState = later.state;
    // and a flash where a dog is off the board is a plain miss, as for a raccoon there
    h.board(85); T.pashmak({ x: 331, sit: 60 }); T.step(1); T.pointer(319, 151); T.click();
    o.offDog = { score: T.state().score, dim: T.state().dim, petted: T.state().pashmak.petted, onBoard: T.state().pashmak.onBoard };
    return o;
  });
  check('a pet freezes the raccoons on the board; one still walking in keeps walking', edge.before.onBoard === false && edge.in === 'frozen' && edge.out !== 'frozen' && edge.moved && edge.freeze === 3, edge);
  check('a flash at a dog that is off the board does not pet it', edge.offDog.onBoard === false && edge.offDog.score === 0 && edge.offDog.petted === false && edge.offDog.dim === true, edge.offDog);
  await close();
}

// ===================================================================================================================
section('nights');
{
  const { run, close } = await board();
  const ramp = await run((T, h) => {
    const rows = []; T.seed(71); T.tap(' ');
    for (let n = 1; n <= 22; n++) { T.night(n); const s = T.state(); rows.push([n, s.need, s.onMax, s.tempo, s.radius]); }
    return { rows, cfg: T.cfg };
  });
  const c = ramp.cfg;
  const late = (n) => Math.pow(c.tempoLate, Math.min(Math.max(n, c.lateFrom), c.lastNight) - c.lateFrom);
  const want = (n) => [n, Math.min(c.needBase + n, c.needMax), Math.min(c.onBase + Math.floor((n - 1) / 2), c.onMax), Math.round(Math.min(c.tempoMax, Math.pow(c.tempo, n - 1)) * late(n) * 1000) / 1000, Math.max(c.beamR - c.beamRStep * (n - 1), c.beamRMin)];
  const harder = (a, b) => b[1] >= a[1] && b[2] >= a[2] && b[3] > a[3] && b[4] <= a[4] && (b[1] > a[1] || b[2] > a[2] || b[4] < a[4]);
  check('every night to night 20 is harder than the one before: finds needed 3 + n (23 on night 20), raccoons at once 2 +1 every 2 nights (11), light 34 - (n - 1) (15), the raccoons\' clock 1.18^(n-1) times the player\'s to 6 on night 12, then 1.09 a night to 12 on night 20; nights 21 and 22 are night 20 again',
    ramp.rows.every((r) => r.join() === want(r[0]).join()) && ramp.rows.slice(1, 20).every((r, i) => harder(ramp.rows[i], r)) && ramp.rows.slice(0, 4).map((r) => r.slice(0, 5).join('/')).join(' ') === '1/4/2/1/34 2/5/2/1.18/33 3/6/3/1.392/32 4/7/3/1.643/31'
      && ramp.rows[11].slice(0, 5).join() === '12,15,7,6,23' && ramp.rows[12].slice(0, 5).join() === '13,16,8,6.54,22' && ramp.rows[19].slice(0, 5).join() === '20,23,11,11.955,15'
      && [20, 21].every((i) => ramp.rows[i].slice(1, 5).join() === ramp.rows[19].slice(1, 5).join()), ramp.rows.map((r) => r.slice(0, 5).join('/')).join(' '));

  const ban = await run((T, h) => {
    h.board(72);
    T.set({ nightCaught: 3 });
    const id = T.spawn('scamp', { x: 100, y: 150, quiet: true });
    T.step(1); h.zap(id);
    let s = T.state();
    const out = { mode: s.mode, score: s.score, night: s.night, said: s.said };
    T.pointer(200, 140); T.click(); out.flashInBanner = { caught: T.state().caught, dim: T.state().dim };
    T.tap('p'); out.paused = T.state().mode; T.step(200); T.tap(' '); out.resumed = T.state().mode;
    T.step(93); out.at155 = T.state().mode;
    T.step(4); s = T.state();
    out.next = { mode: s.mode, night: s.night, need: s.need, nightCaught: s.nightCaught, tabs: s.tabs, tabState: s.tabState.join() };
    return out;
  });
  check('the find that clears a night starts the banner and pays 200 x n', ban.mode === 'banner' && ban.score === 150 + 200 && ban.night === 1 && /Night 1 clear/.test(ban.said), ban);
  check('nothing is found during the banner; it can be paused and goes on as a banner', ban.flashInBanner.caught === 1 && ban.flashInBanner.dim === false && ban.paused === 'paused' && ban.resumed === 'banner', ban);
  check('the banner lasts 1.6 s, then the next night starts from 0 finds', ban.at155 === 'banner' && ban.next.mode === 'play' && ban.next.night === 2 && ban.next.need === 5 && ban.next.nightCaught === 0, ban);

  // A night does not end under a theft: the last find neither hands the stolen tab back nor calls the thief off, one
  // still on its way to its tab either ('way'): a quick night would never meet a thief.
  const held = await run((T, h) => {
    const out = {};
    for (const how of ['rescue', 'loss', 'tug', 'way', 'both', 'three']) {
      h.board(72); T.set({ nightCaught: 3 });
      const id = T.spawn('scamp', { x: 100, y: 150, quiet: true });
      const th = how === 'tug' ? T.spawn('thief', { tab: 3, state: 'tug' }) : how === 'way' ? T.spawn('thief', { tab: 3, state: 'climb' }) : T.spawn('thief', { tab: 3, state: 'carry', x: 200 });
      if (how === 'both' || how === 'three') T.spawn('thief', { tab: 1, state: 'climb' });   // one carries a tab, another is on its way
      if (how === 'three') T.spawn('thief', { tab: 0, state: 'climb' });                     // or two more are
      T.step(1); h.zap(id);
      let s = T.state();
      const o = { mode: s.mode, score: s.score, tab: s.tabState[3], found: s.foundShown + '/' + s.need, alert: s.alertLine && s.alertLine.kind, line: s.alertLine && s.alertLine.text, said: s.said, thief: (h.rac(th) || {}).state };
      h.park(); T.step(20); o.later = T.state().mode;
      if (how === 'loss') { o.steps = h.until((q) => q.mode !== 'play', 900); s = T.state(); o.end = { mode: s.mode, tab: s.tabState[3], tabs: s.tabs, score: s.score }; }
      else { h.zap(th); s = T.state(); o.end = { mode: s.mode, tab: s.tabState[3], tabs: s.tabs, score: s.score, caught: s.caught, said: s.said, line: s.alertLine && s.alertLine.text }; }
      out[how] = o;
    }
    return out;
  });
  check('with a thief carrying a tab the last find does not end the night: still play, the tab still held, the count full, the alert still up',
    held.rescue.mode === 'play' && held.rescue.later === 'play' && held.rescue.tab === 'held' && held.rescue.found === '4/4' && held.rescue.alert === 'steal' && held.rescue.thief === 'carry' && held.rescue.score === 150, held.rescue);
  check('finding that thief brings the tab back and then the night ends', held.rescue.end.mode === 'banner' && held.rescue.end.tab === 'fly' && held.rescue.end.tabs === 5 && held.rescue.end.caught === 2, held.rescue);
  check('if it gets away the tab is lost and then the night ends', held.loss.mode === 'play' && held.loss.steps > 0 && held.loss.end.mode === 'banner' && held.loss.end.tab === 'lost' && held.loss.end.tabs === 4, held.loss);
  check('a thief tugging at a tab holds the night up too, until it is found', held.tug.mode === 'play' && held.tug.thief === 'tug' && held.tug.end.mode === 'banner' && held.tug.end.tab === 'here' && held.tug.end.tabs === 5, held.tug);
  check('so does one still on its way to its tab: the count is in, the line says a raccoon is after the tab, and the night ends when it is found',
    held.way.mode === 'play' && held.way.later === 'play' && held.way.thief === 'climb' && held.way.found === '4/4' && held.way.alert === 'after' && held.way.line === 'A RACCOON IS AFTER PIZZA NEARBY! FIND IT!'
    && held.way.said === 'All found, but a raccoon is still after PIZZA NEARBY. Find it.' && held.way.end.mode === 'banner' && held.way.end.tab === 'here' && held.way.end.tabs === 5 && held.way.end.caught === 2, held.way);
  check('with one carrying a tab and another on its way, finding the carrier does not end the night: the other is named, aloud too (two others are counted)',
    held.both.alert === 'steal' && held.both.end.mode === 'play' && held.both.end.tab === 'fly' && held.both.end.line === 'A RACCOON IS AFTER TAXES (DUE)! FIND IT!'
    && held.both.end.said === 'PIZZA NEARBY is back! Tab thief found. A raccoon is still after TAXES (DUE). Find it.'
    && held.three.end.mode === 'play' && held.three.end.line === 'RACCOONS ARE AFTER 2 TABS! FIND THEM!' && held.three.end.said === 'PIZZA NEARBY is back! Tab thief found. Raccoons are still after 2 tabs. Find them.', [held.both, held.three]);

  const combo = await run((T, h) => {
    h.board(73, 9);
    const ids = []; for (let i = 0; i < 7; i++) ids.push(T.spawn('scamp', { x: 40 + i * 36, y: 150, quiet: true }));
    const scores = [], combos = [];
    for (const id of ids.slice(0, 6)) { h.zap(id); scores.push(T.state().score); combos.push(T.state().combo); }
    T.step(179); const held = T.state().combo; T.step(2); const lapsed = T.state().combo;
    h.zap(ids[6]); const fresh = T.state().score - scores[5];
    return { scores, combos, held, lapsed, fresh };
  });
  check('finds within 3 s of each other climb the combo x1 to x5 and multiply the find', combo.combos.join() === '1,2,3,4,5,5' && combo.scores.join() === [150, 450, 900, 1500, 2250, 3000].join(), combo);
  check('the combo lapses 3 s after the last find', combo.held === 5 && combo.lapsed === 1 && combo.fresh === 150, combo);
  await close();
}

// ===================================================================================================================
section('keyboard');
{
  const { run, close } = await board();
  const k = await run((T, h) => {
    T.seed(81);
    const out = { title: T.state().mode };
    T.tap('Enter'); out.started = T.state().mode;
    T.manual(); T.clear();
    const b0 = T.state().beam;
    T.key('ArrowRight', true); T.step(36); T.key('ArrowRight', false);
    const b1 = T.state().beam; T.step(20); const b2 = T.state().beam;
    out.right = { dx: b1.x - b0.x, dy: b1.y - b0.y, coast: b2.x - b1.x };
    T.key('a', true); T.step(60); T.key('a', false); out.a = T.state().beam.x - b2.x;
    const y0 = T.state().beam.y; T.key('w', true); T.step(10); T.key('w', false); out.w = T.state().beam.y - y0;
    T.key('s', true); T.step(10); T.key('s', false); out.s = T.state().beam.y - y0;
    T.key('ArrowDown', true); T.key('d', true); T.step(6); T.key('ArrowDown', false); T.key('d', false);
    const x1 = T.state().beam.x; T.key('a', true); T.key('ArrowLeft', true); T.step(6); T.key('a', false); T.step(6); T.key('ArrowLeft', false);
    out.twoKeys = x1 - T.state().beam.x;
    for (let i = 0; i < 400; i++) { T.key('ArrowLeft', true); T.step(1); } T.key('ArrowLeft', false); out.clampX = T.state().beam.x;
    return out;
  });
  check('the game opens on the title; Enter (or Space) starts it', k.title === 'title' && k.started === 'play', k);
  check('→ held 0.6 s moves the light right by more than 20 px (110 px/s and a little faster), straight, and it stops on release', k.right.dx > 60 && k.right.dx < 95 && k.right.dy === 0 && k.right.coast === 0, k.right);
  check('A, W and S move it left, up and down', k.a < -100 && k.w < -15 && Math.abs(k.s) < 3, k);
  check('holding A and ←, then letting go of A, keeps moving left', k.twoKeys > 15, k);
  check('the light stays on the board', k.clampX === 0, k);

  const play = await run((T, h) => {
    T.seed(82); T.tap(' '); T.manual(); T.clear();
    const id = T.spawn('scamp', { x: 60, y: 152, quiet: true });
    const set = (k, on) => T.key(k, on);
    let steps = 0;
    for (; steps < 600 && T.state().caught === 0; steps++) {
      const r = h.rac(id), b = T.state().beam, dx = r.x - b.x, dy = r.y - b.y;
      set('ArrowLeft', dx < -3); set('ArrowRight', dx > 3); set('ArrowUp', dy < -3); set('ArrowDown', dy > 3);
      if (Math.abs(dx) <= 8 && Math.abs(dy) <= 8 && !T.state().dim) T.tap(' ');
      T.step(1);
    }
    return { caught: T.state().caught, steps, score: T.state().score };
  });
  check('keyboard only: arrows aim, Space flashes, a raccoon is found', play.caught === 1 && play.score >= 100, play);

  const hold = await run((T, h) => {
    T.seed(83); T.tap(' '); T.manual(); T.clear();
    const id = T.spawn('scamp', { x: 150, y: 150, quiet: true });
    let steps = 0;
    for (; steps < 900 && T.state().caught === 0; steps++) {
      const r = h.rac(id), b = T.state().beam, dx = r.x - b.x, dy = r.y - b.y;
      T.key('ArrowLeft', dx < -2); T.key('ArrowRight', dx > 2); T.key('ArrowUp', dy < -2); T.key('ArrowDown', dy > 2);
      T.step(1);
    }
    return { caught: T.state().caught, steps, score: T.state().score };
  });
  check('keyboard only, no flash: chasing with the arrows holds the light long enough to find it', hold.caught === 1 && hold.score === 100, hold);
  await close();
}

// ===================================================================================================================
section('pause');
{
  const { run, page, close } = await board();
  const p = await run((T, h) => {
    T.seed(91); T.tap(' ');
    T.step(120);
    const out = {};
    T.tap('p'); out.p = T.state().mode;
    const a = JSON.stringify(T.state()); T.step(240); out.frozen = a === JSON.stringify(T.state());
    T.pointer(10, 160); out.pointerWhilePaused = T.state().beam.x;
    T.tap(' '); out.space = T.state().mode;
    T.tap('Escape'); out.esc = T.state().mode; out.escSaid = T.state().said; T.tap('Escape'); out.esc2 = T.state().mode;
    T.tap('p'); out.p2 = T.state().mode;
    T.tap('Escape');
    const score = T.state().score, caught = T.state().caught;
    T.click(160, 100); out.click = { mode: T.state().mode, dim: T.state().dim, score: T.state().score - score, caught: T.state().caught - caught };
    T.draw(); out.cursorPlay = document.querySelector('canvas').style.cursor;
    T.tap('p'); T.draw(); out.cursorPaused = document.querySelector('canvas').style.cursor;
    T.tap('p');
    return out;
  });
  check('P pauses and the sim does not move while paused', p.p === 'paused' && p.frozen, p);
  check('Space resumes; Esc pauses (and only pauses; outside Dew the keyboard stays the game\'s, so it says Space goes on); P toggles', p.space === 'play' && p.esc === 'paused' && /press Space to resume/.test(p.escSaid) && p.esc2 === 'paused' && p.p2 === 'play', p);
  check('a click resumes without flashing', p.click.mode === 'play' && p.click.dim === false && p.click.score === 0 && p.click.caught === 0, p.click);
  check('the cursor is hidden only while playing', p.cursorPlay === 'none' && p.cursorPaused === 'default', p);

  const b = await run((T, h) => {
    T.seed(92); T.tap(' '); T.manual(); T.clear();
    T.key('ArrowRight', true); T.step(10);
    window.dispatchEvent(new Event('blur'));
    const out = { blur: T.state().mode };
    T.tap(' '); out.resumed = T.state().mode;
    const x = T.state().beam.x; T.step(30); out.drift = T.state().beam.x - x;
    T.key('ArrowRight', false);
    T.seed(92); window.dispatchEvent(new Event('blur')); out.titleBlur = T.state().mode;
    return out;
  });
  check('losing focus pauses, and lets go of held keys', b.blur === 'paused' && b.resumed === 'play' && b.drift === 0, b);

  // A key still held when the game comes back keeps sending repeats: they move nothing until it is pressed afresh.
  const beamX = () => page.evaluate(() => window.__raccoonState().beam.x), steps = (n) => page.evaluate((n) => window.__raccoonTest.step(n), n);
  await run((T) => { T.seed(93); T.tap(' '); T.manual(); T.clear(); T.pointer(160, 100); });
  const rp = {};
  await page.keyboard.down('ArrowRight'); await steps(6); rp.moving = await beamX();
  await page.keyboard.down('ArrowRight'); await steps(6); rp.heldRepeat = await beamX();   // a repeat of a key that is down: goes on
  await page.evaluate(() => window.dispatchEvent(new Event('blur')));
  await page.keyboard.press('Space'); rp.mode = await page.evaluate(() => window.__raccoonState().mode); rp.resumed = await beamX();
  await page.keyboard.down('ArrowRight'); await steps(6); rp.afterRepeat = await beamX();    // Playwright sends this as a repeat (the key never came up)
  await page.keyboard.up('ArrowRight'); await page.keyboard.down('ArrowRight'); await steps(6); rp.afterFresh = await beamX();
  await page.keyboard.up('ArrowRight');
  // Shift changes a letter's name between down ("D") and up ("d"); it is still one key.
  await page.keyboard.down('Shift'); await page.keyboard.down('KeyD'); await steps(6); rp.shiftMoving = await beamX();
  await page.keyboard.up('Shift'); await page.keyboard.up('KeyD'); rp.shiftUp = await beamX(); await steps(20); rp.shiftAfter = await beamX();
  await page.keyboard.down('KeyA'); await page.keyboard.down('Shift'); await steps(6); await page.keyboard.up('KeyA'); await page.keyboard.up('Shift');
  rp.shiftUp2 = await beamX(); await steps(20); rp.shiftAfter2 = await beamX();
  check('after a pause a held key\'s repeats do not move the light; a fresh press does', rp.moving > 160 && rp.heldRepeat > rp.moving && rp.mode === 'play' && rp.afterRepeat === rp.resumed && rp.afterFresh > rp.resumed + 5, rp);
  check('Shift held or let go around D or A: the light moves with the key and stops when the key comes up', rp.shiftMoving > rp.afterFresh + 5 && rp.shiftAfter === rp.shiftUp && rp.shiftUp2 < rp.shiftUp && rp.shiftAfter2 === rp.shiftUp2, rp);
  check('losing focus on the title does nothing', b.titleBlur === 'title', b);
  // A key held when focus goes is let go on every screen, so a new game does not start moving.
  const stale = await run((T, h) => {
    const out = {};
    T.seed(701); T.key('d', true); window.dispatchEvent(new Event('blur')); T.tap(' '); T.manual(); T.clear();
    let x = T.state().beam.x; T.step(12); out.title = T.state().beam.x - x; out.mode = T.state().mode;
    for (let i = 0; i < 5; i++) T.spawn('thief', { tab: i, state: 'carry', x: 3, dir: -1 });
    T.key('ArrowRight', true); h.until((s) => s.mode === 'over', 200); window.dispatchEvent(new Event('blur'));
    T.step(60); T.tap(' '); T.manual(); T.clear(); out.mode2 = T.state().mode;
    x = T.state().beam.x; T.step(12); out.over = T.state().beam.x - x;
    T.key('ArrowRight', true); T.step(6); out.fresh = T.state().beam.x - x; T.key('ArrowRight', false);
    return out;
  });
  check('a key held when focus is lost on the title or on game over is let go: the new game starts with a still light, and a fresh press moves it',
    stale.mode === 'play' && stale.title === 0 && stale.mode2 === 'play' && stale.over === 0 && stale.fresh > 3, stale);
  await close();
}

// ===================================================================================================================
section('page contract: state, Dew, messages, storage');
{
  // Without test mode, as Dew loads it: __dew frozen before the page's scripts, the raccoon message handler present.
  const dew = () => { window.__dew = Object.freeze({ best: 4321, sound: true }); };
  const { page, close } = await open({ hash: '', init: [HANDLER, LS_SPY, dew] });
  await page.waitForFunction(() => typeof window.__raccoonState === 'function');
  const s = await page.evaluate(() => ({ s: window.__raccoonState(), hook: typeof window.__raccoonTest, ls: window.__ls, msgs: window.__msgs, canvases: document.querySelectorAll('canvas').length,
    focus: document.activeElement && document.activeElement.tagName, bg: getComputedStyle(document.body).backgroundColor, scroll: [document.documentElement.scrollWidth <= innerWidth, document.documentElement.scrollHeight <= innerHeight],
    label: document.querySelector('canvas').getAttribute('aria-label'), live: !!document.querySelector('[aria-live=polite]'), again: window.__raccoonState() !== window.__raccoonState() }));
  const fields = ['mode', 'night', 'score', 'best', 'tabs', 'combo', 'caught', 'sound', 'soundAvailable', 'beam', 'raccoons', 'pashmak', 'view'];
  check('__raccoonState() exists without test mode, with every field of the contract', fields.every((f) => f in s.s), Object.keys(s.s).join());
  check('its types: mode title, numbers, booleans, beam {x,y}, raccoons [], view {left,top,scale}',
    s.s.mode === 'title' && [s.s.night, s.s.score, s.s.best, s.s.tabs, s.s.combo, s.s.caught, s.s.beam.x, s.s.beam.y, s.s.view.left, s.s.view.top, s.s.view.scale].every((n) => typeof n === 'number' && isFinite(n)) &&
    typeof s.s.sound === 'boolean' && typeof s.s.soundAvailable === 'boolean' && Array.isArray(s.s.raccoons) && s.s.tabs === 5 && s.s.night === 1 && s.again, s.s);
  check('without test mode there is no test hook', s.hook === 'undefined');
  check('__dew.best and __dew.sound are what the game starts from', s.s.best === 4321 && s.s.sound === true && s.s.soundAvailable === true, s.s);
  check('with __dew nothing touches localStorage at load', s.ls.length === 0, s.ls.join());
  check('nothing is posted at load', s.msgs.length === 0, s.msgs.join());
  check('one canvas, focused, on the night-sky background, nothing scrolls', s.canvases === 1 && s.focus === 'CANVAS' && s.bg === 'rgb(11, 14, 34)' && s.scroll[0] && s.scroll[1], s);
  check('the canvas has a label and there is a polite live region', /Catch the Raccoon/.test(s.label) && s.live, s.label);

  // The Mac test's flow, with real keys and clicks (UIErrorCardTests.swift, RaccoonE2E).
  const st = (f) => page.evaluate((f) => String(f.split('.').reduce((o, k) => o[k], window.__raccoonState())), f);
  await page.keyboard.press('Space');
  await page.waitForFunction(() => window.__raccoonState().mode === 'play', null, { timeout: 3000 });
  check('a real Space starts the game', (await st('mode')) === 'play');
  const x0 = Number(await st('beam.x'));
  await page.keyboard.down('ArrowRight'); await page.waitForTimeout(600); await page.keyboard.up('ArrowRight');
  const x1 = Number(await st('beam.x'));
  check('a real → held 0.6 s moves beam.x by more than 20', x0 >= 0 && x1 > x0 + 20, `${x0} -> ${x1}`);
  await page.evaluate(() => window.dispatchEvent(new Event('blur')));
  check('losing focus pauses', (await st('mode')) === 'paused');
  await page.keyboard.press('Space');
  check('a real Space resumes', (await st('mode')) === 'play');
  // In Dew, Esc pauses and Dew takes the keyboard back for its own keys (KeyboardMonitor): only a click goes on, and the game says so.
  await page.keyboard.press('Escape');
  const esc = await page.evaluate(() => [window.__raccoonState().mode, document.querySelector('[aria-live=polite]').textContent]);
  await page.mouse.click(640, 360);
  check('in Dew a real Esc pauses and says a click goes on; the click does', esc[0] === 'paused' && /Click the game/.test(esc[1]) && (await st('mode')) === 'play', esc);
  await page.keyboard.down('Meta'); await page.keyboard.press('l'); await page.keyboard.up('Meta');
  check('a ⌘ key is not the game\'s', (await st('mode')) === 'play');

  // RaccoonE2E.catchOne, as written: click the first raccoon that is onBoard && catchable at view-mapped scene px.
  const catchOne = async () => {
    const start = Number(await st('caught'));
    for (let i = 0; i < 40; i++) {
      if ((await st('mode')) === 'paused') { await page.mouse.click(640, 360); await page.waitForTimeout(300); continue; }
      const g = await page.evaluate(() => window.__raccoonState());
      const r = g.raccoons.find((q) => q.onBoard === true && q.catchable === true);
      if (r) {
        await page.mouse.click(g.view.left + r.x * g.view.scale, g.view.top + r.y * g.view.scale);
        for (let k = 0; k < 5; k++) { const now = Number(await st('caught')); if (now > start) return now; await page.waitForTimeout(100); }
      }
      await page.waitForTimeout(450);
    }
    return Number(await st('caught'));
  };
  const c1 = await catchOne(), c2 = await catchOne();
  check('the Mac test\'s catch loop: two real clicks, two finds', c1 === 1 && c2 === 2, `${c1}, ${c2}`);
  const after = await page.evaluate(() => ({ s: window.__raccoonState(), msgs: window.__msgs.slice(), ls: window.__ls.slice() }));
  check('a score below Dew\'s best posts nothing', after.s.score > 0 && after.s.score < 4321 && after.msgs.length === 0 && after.s.best === 4321, { score: after.s.score, msgs: after.msgs });
  await page.keyboard.press('m');
  const m1 = await page.evaluate(() => ({ s: window.__raccoonState().sound, msgs: window.__msgs.slice() }));
  await page.keyboard.press('m');
  const m2 = await page.evaluate(() => ({ s: window.__raccoonState().sound, msgs: window.__msgs.slice(), ls: window.__ls.slice() }));
  check('M switches sound and posts {sound} each time, as a single-key object', m1.s === false && m1.msgs.join() === '{"sound":false}' && m2.s === true && m2.msgs.join() === '{"sound":false},{"sound":true}', m2.msgs.join());
  check('with __dew nothing touched localStorage through play, finds and the sound switch', m2.ls.length === 0, m2.ls.join());
  await close();
}
{
  // Messages for a new best: at once, single key, whole numbers.
  const dew = () => { window.__dew = Object.freeze({ best: 200, sound: false }); };
  const { run, close } = await board({ init: [HANDLER, LS_SPY, dew] });
  const r = await run((T, h) => {
    h.board(101);
    const ids = [0, 1, 2].map((i) => T.spawn('scamp', { x: 60 + i * 50, y: 150, quiet: true }));
    const out = { best0: T.state().best, steps: [] };
    for (const id of ids) { h.zap(id); out.steps.push({ score: T.state().score, best: T.state().best, msgs: window.__msgs.slice() }); T.step(20); }
    T.set({ nightCaught: 3 });
    const last = T.spawn('scamp', { x: 250, y: 150, quiet: true }); T.set({ comboT: 0 }); h.zap(last);
    out.clear = { mode: T.state().mode, score: T.state().score, msgs: window.__msgs.slice(), modes: window.__modes.slice() };
    T.set({ score: 999900 }); T.set({ mode: 'play' });
    const cap = T.spawn('scamp', { x: 120, y: 140, quiet: true }); h.zap(cap);
    out.cap = { score: T.state().score, best: T.state().best, last: window.__msgs[window.__msgs.length - 1] };
    out.ls = window.__ls.slice();
    return out;
  });
  const parsed = r.clear.msgs.map((m) => JSON.parse(m));
  check('a score at or under the best posts nothing (150 < 200)', r.best0 === 200 && r.steps[0].score === 150 && r.steps[0].msgs.length === 0 && r.steps[0].best === 200, r.steps[0]);
  check('each find that passes the best posts {best} at once, before any step', r.steps[1].msgs.join() === '{"best":450}' && r.steps[2].msgs.join() === '{"best":450},{"best":900}' && r.steps[2].best === 900, r.steps[2].msgs.join());
  check('the find that clears the night posts its score and then the night bonus, both while the mode is still play; only then the banner starts',
    r.clear.mode === 'banner' && r.clear.msgs.slice(-2).join() === `{"best":${r.clear.score - 200}},{"best":${r.clear.score}}` && r.clear.modes.length === r.clear.msgs.length && r.clear.modes.every((m) => m === 'play'), r.clear);
  check('every message is one key with a whole number', parsed.every((m) => Object.keys(m).length === 1 && Number.isInteger(m.best) && m.best >= 0), r.clear.msgs.join());
  check('the score and the posted best stop at 999,999', r.cap.score === 999999 && r.cap.best === 999999 && r.cap.last === '{"best":999999}', r.cap);
  check('with __dew nothing touches localStorage in a whole game', r.ls.length === 0, r.ls.join());
  await close();
}
{
  // No Dew: the browser's own storage keeps the best and the sound switch.
  const { run, page, ctx, close } = await board({ init: [LS_SPY] });
  const r = await run((T, h) => {
    h.board(102);
    const id = T.spawn('scamp', { x: 100, y: 150, quiet: true }); h.zap(id);
    return { best: T.state().best, ls: window.__ls.slice(), stored: localStorage.getItem('ftr.best') };
  });
  check('without __dew the best is kept in localStorage', r.best === 150 && r.stored === '150' && r.ls.some((l) => l === 'set ftr.best=150'), r);
  // Chromium hands a write to its storage in the background: a reload right behind it can read the old value (seen
  // about once in 40 runs, and a wait in a second page for the write timed out once and ended the whole run). So the
  // page is loaded again until it reads the best back, for up to 10 s; never reading it back fails the check below.
  let again = -1;
  for (let i = 0; i < 40 && again !== 150; i++) {
    if (i) await page.waitForTimeout(250);
    await page.reload();
    again = await page.evaluate(() => window.__raccoonState().best);
  }
  await page.evaluate(HELPERS);
  check('and read back on the next load', again === 150, again);
  await page.evaluate(() => localStorage.clear());
  await close();
}
{
  // The best on screen (HUD, game over, __raccoonState) is the higher of what was kept and this run's score.
  const dew = () => { window.__dew = Object.freeze({ best: 400, sound: false }); };
  const { run, close } = await board({ init: [HANDLER, dew] });
  const r = await run((T, h) => {
    h.board(104);
    const a = T.state().best;
    T.set({ score: 900 }); const b = T.state().best;        // a score past the best that no find posted
    T.set({ score: 100 }); const c = T.state().best;
    return { a, b, c };
  });
  check('the best shown is the higher of the kept best and this run\'s score', r.a === 400 && r.b === 900 && r.c === 400, r);
  await close();
}
{
  // Storage that throws (a page with no base address): the game still loads and plays.
  const broken = () => { Object.defineProperty(window, 'localStorage', { configurable: true, get() { throw new DOMException('The operation is insecure.', 'SecurityError'); } }); };
  const { run, close } = await board({ init: [broken] });
  const r = await run((T, h) => {
    h.board(103);
    const id = T.spawn('scamp', { x: 100, y: 150, quiet: true }); h.zap(id);
    T.tap('m'); T.draw();
    return { mode: T.state().mode, best: T.state().best, score: T.state().score };
  });
  check('localStorage that throws does not break the page: it plays and keeps the best for the visit', r.mode === 'play' && r.score === 150 && r.best === 150, r);
  await close();
}
{
  // __dew.tabs: Dew could hand the game tab names later.
  const dew = () => { window.__dew = Object.freeze({ best: 0, sound: false, tabs: ['GitHub — pull requests', 'ünïcode ✓ naïve', 42, '', 'a_very_long_tab_title_that_never_ends', 'six', 'seven', 'eight'] }); };
  const { run, close } = await board({ init: [dew] });
  const names = await run((T) => T.state().tabNames);
  check('__dew.tabs: only its first 5 entries are looked at, each in its own place: a string is shown upper case, cut to fit, unknown characters replaced; an entry that is no string or is empty keeps that tab its made-up name',
    names.length === 5 && names[0].startsWith('GITHUB') && names.every((n) => n === n.toUpperCase() && n.length > 0 && n.length <= 14 && /^[A-Z0-9 .,!?:'()\/*%<>=+"#_&-]+$/.test(n)) && names[2] === 'CAT VIDEOS' && names[3] === 'PIZZA NEARBY' && names[4].startsWith('A_VERY_LONG'), names.join(' | '));
  {
    // Dew's own pages for tabs: Dew is told which of them a raccoon has (a bit a tab), and nothing about a made-up one.
    const mine = () => { window.__dew = Object.freeze({ best: 0, sound: false, tabs: ['Inbox', '日本語', 'Docs'] }); };
    const real = await board({ init: [HANDLER, mine] });
    const t = await real.run((T, h) => {
      h.board(61); const out = { names: T.state().tabNames.join('|') };
      const said = () => window.__msgs.filter((m) => m.includes('taken')).join();
      const a = T.spawn('thief', { tab: 2, state: 'carry', x: 160, dir: -1 }); T.step(2); out.carried = said();
      h.hold(a, 60); h.park(); T.step(60); out.rescued = said(); out.back = T.state().tabState[2];
      T.spawn('thief', { tab: 1, state: 'carry', x: 160, dir: -1 }); T.step(2); out.madeUp = said();
      T.spawn('thief', { tab: 0, state: 'carry', x: 300, dir: 1 }); out.lostAt = h.until((s) => s.tabState[0] === 'lost', 900); out.lost = said();
      T.seed(62); T.step(1); out.title = said(); out.mode = T.state().mode;
      return out;
    });
    check('with Dew\'s page names: a carried tab is told ({taken: its bit}), its rescue too, a tab with a made-up name never, a lost tab stays told, and the title takes them all back',
      t.names === 'INBOX|TAXES (DUE)|DOCS|PIZZA NEARBY|DOC FINAL(2)' && t.carried === '{"taken":4}' && t.back === 'here' && t.rescued === '{"taken":4},{"taken":0}' && t.madeUp === t.rescued
      && t.lostAt >= 0 && t.lost === t.rescued + ',{"taken":1}' && t.mode === 'title' && t.title === t.lost + ',{"taken":0}', t);
    await real.close();
  }
  {
    // Dew's sidebar holds the tabs (__dew.rows): no strip of the game's own, only the named tabs exist, a thief leaves by
    // the left edge for the sidebar (a raid), comes back in with the tab and must cross the whole board.
    const side = () => { window.__dew = Object.freeze({ best: 0, sound: false, rows: true, tabs: ['Inbox', 'Docs'] }); };
    const rows = await board({ init: [HANDLER, side] });
    const t = await rows.run((T, h) => {
      h.board(63); const out = { tabs: T.state().tabs, states: T.state().tabState.join() };
      const said = (k) => window.__msgs.filter((m) => m.includes(k)).join();
      const a = T.spawn('thief', { tab: 1 }); out.start = [h.rac(a).state, h.rac(a).x > 300];
      out.raidAt = h.until((s) => { const r = s.raccoons.find((q) => q.id === a); return r && r.state === 'raid'; }, 1200);
      out.raid = said('raid'); out.grabIn = [window.__raccoonGrabIn(1), window.__raccoonGrabIn(0)]; out.offBoard = h.rac(a).onBoard === false && h.rac(a).catchable === false; out.takenYet = said('taken');
      out.hasAt = h.until((s) => { const r = s.raccoons.find((q) => q.id === a); return r && r.carry; }, 600) / 60;
      out.has = [said('raid'), said('taken'), T.state().tabState[1], h.rac(a).state];
      out.backAt = out.hasAt + h.until((s) => { const r = s.raccoons.find((q) => q.id === a); return r && r.state === 'carry'; }, 600) / 60;
      out.carried = [said('raid'), said('taken')];
      h.until((s) => { const r = s.raccoons.find((q) => q.id === a); return r && r.onBoard && r.x > 60; }, 600);
      out.crossing = h.rac(a).x; out.found = h.hold(a, 60) > 0; h.park(); T.step(60);
      out.rescued = [said('taken'), T.state().tabState[1], T.state().tabs];
      const b = T.spawn('thief', { tab: 0 }); out.lostAt = h.until((s) => s.tabState[0] === 'lost', 3000);
      out.lost = [said('taken'), T.state().tabs, h.rac(b) === undefined];
      return out;
    });
    check('with the tabs in Dew\'s sidebar: only the named tabs exist; a thief comes in from the right, hurries over the board (1.8 times its pace: 6.5 s on night 1), leaves by the left edge (a raid: told, off the board, not catchable), has the tab 1 s before it is back on the board at 2.7 s (told in that order; Dew is told how long until it has it), is caught on its way across (the tab is back), and one left alone gets away at the right edge',
      t.tabs === 2 && t.states === 'here,here,none,none,none' && t.start.join() === 'toSide,true' && Math.abs(t.raidAt / 60 - 352 / 54) < 0.1 && t.raid === '{"raid":2}' && t.offBoard && t.takenYet === ''
      && Math.abs(t.hasAt - 1.7) < 0.1 && Math.abs(t.grabIn[0] - t.hasAt) < 0.05 && t.grabIn[1] === -1 && t.has.join('|') === '{"raid":2}|{"taken":2}|held|raid' && Math.abs(t.backAt - 2.7) < 0.1
      && t.carried.join('|') === '{"raid":2},{"raid":0}|{"taken":2}' && t.crossing > 60 && t.found
      && t.rescued.join('|') === '{"taken":2},{"taken":0}|here|2' && t.lostAt > 0 && t.lost.join('|') === '{"taken":2},{"taken":0},{"taken":1}|1|true', t);
    const one = await rows.run((T, h) => {
      // Night 1 as it comes: its thief is at the sidebar's edge already and goes straight out to a row.
      const said = (k) => window.__msgs.filter((m) => m.includes(k)).join();
      // with no row in sight at 2.5 s it stays owed, and sets out when one is
      T.seed(66); T.tap(' '); h.park(); window.__raccoonRows(0); T.step(240);
      const owed = { none: !T.state().raccoons.some((r) => r.kind === 'thief') }; window.__raccoonRows(3); T.step(1); owed.then = T.state().raccoons.filter((r) => r.kind === 'thief').map((r) => r.state).join();
      T.seed(65); T.tap(' '); h.park(); T.step(1); window.__msgs.length = 0;
      const out = { owed, at: h.until((s) => s.raccoons.some((r) => r.kind === 'thief'), 600) / 60 };
      const th = T.state().raccoons.find((r) => r.kind === 'thief');
      Object.assign(out, { state: th.state, onBoard: th.onBoard, tab: th.tab, raid: said('raid'), alert: T.state().alert, line: T.state().alertLine.text, said: T.state().said, hey: 0 });
      for (let i = 0; i < 12; i++) { out.hey = Math.max(out.hey, T.find(['#ff4040'], 28, 42).length); T.step(1); }   // the red words blink: none in 12 steps
      out.hasAt = (12 + h.until((s) => s.tabState[1] === 'held', 600)) / 60;
      out.backAt = out.hasAt + h.until((s) => { const r = s.raccoons.find((q) => q.id === th.id); return r && r.state === 'carry'; }, 600) / 60;
      out.thieves = T.state().raccoons.filter((r) => r.kind === 'thief').length;
      return out;
    });
    check('with the tabs in Dew\'s sidebar night 1\'s thief is never on the board on its way: at 2.5 s it is out at a row (told to Dew; the line names the tab and the red "HEY! YOUR TAB!" is not drawn over it; said with the light at the sidebar as a way to stop it), has the tab 1.7 s later and is back on the board with it 1 s after that; with no row in sight at 2.5 s it sets out as soon as one is',
      one.owed.none && one.owed.then === 'raid' && Math.abs(one.at - 2.5) < 0.05 && one.state === 'raid' && one.onBoard === false && one.tab === 1 && one.raid === '{"raid":2}' && one.alert && one.hey === 0 && /Point the light at it there, or catch it on its way back/.test(one.said) && one.line === 'A RACCOON IS STEALING DOCS! LIGHT IT UP!'
      && Math.abs(one.hasAt - 1.7) < 0.1 && Math.abs(one.backAt - 2.7) < 0.1 && one.thieves === 1, one);
    const seen = await rows.run((T, h) => {
      // Dew says which rows are on screen; its light, on its sidebar, finds a raccoon that is out at a row.
      h.board(64); const out = {};
      const of = (id) => T.state().raccoons.find((q) => q.id === id);
      out.said = [window.__raccoonRows(1), window.__raccoonRows(99), window.__raccoonRows(-1)].join();
      const picks = []; for (let i = 0; i < 6; i++) { T.clear(); const id = T.spawn('thief', {}); picks.push(id ? of(id).tab : -1); }
      out.picks = picks.join(); T.clear();
      const a = T.spawn('thief', { tab: 0 }); window.__raccoonRows(2); // its row goes out of sight on its way; tab 1's is seen
      h.until((s) => { const r = s.raccoons.find((q) => q.id === a); return r && r.state === 'raid'; }, 1200);
      out.retarget = of(a).tab; out.early = window.__raccoonScare(0);
      const c0 = T.state().caught; out.scared = window.__raccoonScare(1); T.step(2);
      out.after = [T.state().caught - c0, of(a).state, T.state().tabState.join(), T.state().tabs];
      window.__raccoonRows(0); out.none = T.spawn('thief', {});
      const b = T.spawn('thief', { tab: 1 }); h.until((s) => { const r = s.raccoons.find((q) => q.id === b); return !r || r.state === 'leave'; }, 1200);
      out.gaveUp = [of(b) ? of(b).state : 'gone', T.state().tabState.join()];
      // Out at a row that then goes out of sight, before it has the tab: it gives up, from the board or the far edge.
      const raidSaid = () => window.__msgs.filter((m) => m.includes('raid')).slice(-1)[0];
      T.clear(); window.__raccoonRows(3);
      const c = T.spawn('thief', { tab: 0 }); h.until((s) => { const r = s.raccoons.find((q) => q.id === c); return r && r.state === 'raid'; }, 1200);
      T.step(20); const outAt = raidSaid(); window.__raccoonRows(2); T.step(2);
      out.midRaid = [outAt, of(c) ? of(c).state : 'gone', raidSaid(), T.state().tabState.join()];
      T.step(400); out.midRaid.push(T.state().tabState.join(), T.state().tabs);
      // And one that has just taken the tab when Dew says its row was not in sight after all: the tab is put back.
      T.clear(); window.__raccoonRows(3);
      const g = T.spawn('thief', { tab: 0 }); h.until((s) => s.tabState[0] === 'held', 3000);
      out.drop = [window.__raccoonDrop(1), window.__raccoonDrop(0), T.state().tabState.join(), of(g) ? of(g).state : 'gone', window.__raccoonDrop(0)];
      T.step(400); out.drop.push(T.state().tabState.join(), T.state().tabs, window.__msgs.filter((m) => m.includes('taken')).slice(-1)[0]);
      T.clear(); window.__raccoonRows(3);
      const k = T.spawn('thief', { tab: 1 }); h.until((s) => { const r = s.raccoons.find((q) => q.id === k); return r && r.state === 'carry'; }, 3000);
      out.dropCarry = [T.state().tabState[1], window.__raccoonDrop(1), T.state().tabState.join(), of(k) ? of(k).state : 'gone', /gave up on/.test(T.state().said)];
      T.clear(); window.__raccoonRows(3); const wasSneak = T.cfg.sneak; T.cfg.sneak = 1; T.set({ manual: false, thiefT: 999, spawnT: 999, thiefDone: true });
      const e = T.spawn('thief', { tab: 1 }); T.step(20); const sneakOut = raidSaid(); window.__raccoonRows(1); T.step(2);
      out.midSneak = [/"raid":(66|2050)\b/.test(sneakOut), of(e) === undefined, raidSaid()]; T.step(400); out.midSneak.push(T.state().tabState.join());
      // The same on a fast night (the raccoons' clock takes two steps a frame: one that is gone is not stepped again),
      // and Dew's drop of a tab a sneaking raccoon has just taken.
      T.clear(); window.__raccoonRows(3); T.set({ tempo: 1.7 });
      const e2 = T.spawn('thief', { tab: 1 }); T.step(10); window.__raccoonRows(1); T.step(3);
      out.fast = [of(e2) === undefined, T.state().tabState.join(), raidSaid()];
      T.clear(); window.__raccoonRows(3);
      const e3 = T.spawn('thief', { tab: 1 }); h.until((s) => s.tabState[1] === 'held', 3000);
      out.fast.push(window.__raccoonDrop(1)); T.step(3); out.fast.push(of(e3) === undefined, T.state().tabState.join(), T.state().tabs);
      T.set({ tempo: 1 });
      T.cfg.sneak = wasSneak;
      return out;
    });
    check('with the tabs in Dew\'s sidebar: a raccoon out at a row that goes out of sight before it has the tab gives up (from the board or from the far edge), and one that has just taken it puts it back when Dew says the row was not in sight (still out, or already crossing the board with it); nothing is taken from a row that can\'t be seen',
      seen.midRaid.join('|') === '{"raid":1}|leave|{"raid":0}|here,here,none,none,none|here,here,none,none,none|2'
      && seen.midSneak.join('|') === 'true|true|{"raid":0}|here,here,none,none,none'
      && seen.drop.join('|') === 'false|true|here,here,none,none,none|leave|false|here,here,none,none,none|2|{"taken":0}'
      && seen.dropCarry.join('|') === 'held|true|here,here,none,none,none|leave|true'
      && seen.fast.join('|') === 'true|here,here,none,none,none|{"raid":0}|true|true|here,here,none,none,none|2', seen);
    check('with the tabs in Dew\'s sidebar: a raccoon only goes for a tab whose row Dew says is on screen (one whose row went out of sight takes another, or gives up with none), and Dew\'s light on its sidebar finds the raccoon out at a row',
      seen.said === '1,1,1' && seen.picks === '0,0,0,0,0,0' && seen.retarget === 1 && seen.early === false && seen.scared === true
      && seen.after.join('|') === '1|found|here,here,none,none,none|2' && seen.none === 0 && seen.gaveUp.join('|') === 'leave|here,here,none,none,none', seen);
    const sneak = await rows.run((T, h) => {
      // The getaway across the board that is quicker each time, then a thief that sneaks to the sidebar from the window's
      // far edge: it takes the tab off by that edge, and only Dew's light on the sidebar stops it.
      const out = {}; const was = T.cfg.sneak, wasTop = T.cfg.sneakTop;
      const said = () => window.__msgs.filter((m) => m.includes('raid')).slice(-1)[0];
      const of = (id) => T.state().raccoons.find((q) => q.id === id);
      h.board(65); window.__raccoonRows(31);
      const paces = [];
      for (let i = 0; i < 2; i++) {
        const id = T.spawn('thief', { tab: i });
        h.until((s) => { const r = s.raccoons.find((q) => q.id === id); return r && r.carry; }, 1500);
        h.until((s) => { const r = s.raccoons.find((q) => q.id === id); return r && r.onBoard && r.x > 40; }, 600);
        const x0 = of(id).x; T.step(30); paces.push((of(id).x - x0) / 0.5);
        h.until((s) => !s.raccoons.some((q) => q.id === id), 1200);
      }
      out.paces = paces.map((v) => Math.round(v * 10) / 10); out.tabs = T.state().tabs;
      h.board(65); window.__raccoonRows(31); T.cfg.sneak = 1; T.cfg.sneakTop = 0; T.set({ manual: false, thiefT: 999, spawnT: 999, thiefDone: true });
      const id = T.spawn('thief', { tab: 0 });
      T.step(1); out.first = [of(id).state, of(id).onBoard, said(), (T.state().alertLine || {}).text || ''];
      let onBoard = false, carryAt = -1, steps = 1;
      while (of(id) && steps < 900) { T.step(1); steps++; const r = of(id); if (r && r.onBoard) onBoard = true; if (r && r.carry && carryAt < 0) carryAt = steps; }
      out.edge = [onBoard, carryAt, steps, T.state().tabState[0], said()];
      const next = T.spawn('thief', { tab: 1 });
      h.until((s) => { const r = s.raccoons.find((q) => q.id === next); return r && r.carry; }, 600);
      out.held = T.state().tabState[1]; out.scared = window.__raccoonScare(1); T.step(2);
      out.saved = [T.state().tabState[1], (of(next) || {}).state, T.state().caught];
      // Or down the gutter from the window's top: told as such, the tab in hand as soon, gone 1 s later (the way up is longer).
      const fresh = () => { h.board(65); window.__raccoonRows(31); T.set({ manual: false, thiefT: 999, spawnT: 999, thiefDone: true }); };
      fresh(); T.cfg.sneakTop = 1;
      const top = T.spawn('thief', { tab: 0 });
      T.step(1); out.top = [said(), /climbing down/.test(T.state().said || ''), window.__raccoonGrabIn(0)];
      let topBoard = false, topCarry = -1, topSteps = 1;
      while (of(top) && topSteps < 900) { T.step(1); topSteps++; const r = of(top); if (r && r.onBoard) topBoard = true; if (r && r.carry && topCarry < 0) topCarry = topSteps; }
      out.top.push(topBoard, topCarry, topSteps, T.state().tabState[0], said());
      const sprites = JSON.parse(window.__raccoonSprites());
      out.climb = [sprites.shape.climb.length, sprites.eyes.climb.length, sprites.topBack, 'run' in sprites];
      // Across the board, but onto it down the drainpipe by TRASH PANDAS, not in from the right edge.
      const wasPipe = T.cfg.pipeIn;
      fresh(); T.cfg.sneak = 0; T.cfg.pipeIn = 1;
      const piper = T.spawn('thief', { tab: 0 });
      out.piper = [of(piper).state, of(piper).x, of(piper).onBoard];
      out.piper.push(h.until((s) => s.raccoons.find((q) => q.id === piper).state === 'toSide', 300), of(piper).x, of(piper).catchable,
        h.until((s) => { const r = s.raccoons.find((q) => q.id === piper); return r && r.state === 'raid'; }, 1500) > 0, said());
      // The ways in, as the night deals them: 3 in 5 across the board, 1 in 5 from the far edge, 1 in 5 from the top.
      fresh(); T.cfg.sneak = was; T.cfg.sneakTop = wasTop; T.cfg.pipeIn = wasPipe;
      const mix = { board: 0, pipe: 0, edge: 0, top: 0 };
      for (let i = 0; i < 400; i++) {
        const id = T.spawn('thief', { tab: 0 }), first = of(id).state; T.step(1);
        if (first === 'raid') mix[JSON.parse(said()).raid & 1024 ? 'top' : 'edge']++; else mix[first === 'drop' ? 'pipe' : 'board']++;
        T.clear(); T.step(1);
      }
      out.mix = mix;
      // One the night sends for the bins may come down a drainpipe too: the one the light is further from; it can be caught on it.
      h.board(66); T.cfg.pipeIn = 1;
      const a = T.spawn('scamp', { wild: true }); out.scamp = [h.rac(a).state, h.rac(a).x, h.rac(a).onBoard];
      out.scamp.push(h.until((s) => s.raccoons.find((q) => q.id === a).state !== 'drop', 300), h.rac(a).state, h.rac(a).y);
      T.pointer(40, 50); const b = T.spawn('scamp', { wild: true }); T.step(40);
      const c0 = T.state().caught; out.scampB = [h.rac(b).x, h.rac(b).state, h.rac(b).catchable]; h.zap(b); T.step(1);
      out.scampB.push(T.state().caught - c0, h.rac(b).state);
      h.park(); T.cfg.pipeIn = 0; out.placed = h.rac(T.spawn('scamp', { wild: true })).state + ',' + (T.cfg.pipeIn = 1, h.rac(T.spawn('scamp')).state);
      T.cfg.pipeIn = wasPipe;
      return out;
    });
    const base = 30 * 1.1;
    check('with the tabs in Dew\'s sidebar: a thief with a tab is 1.7 times as quick, 1.12 times quicker again for each tab picked up before',
      Math.abs(sneak.paces[0] - base * 1.7) < 1 && Math.abs(sneak.paces[1] - base * 1.7 * 1.12) < 1 && sneak.tabs === 0, sneak);
    check('with the tabs in Dew\'s sidebar: a thief that sneaks in from the window\'s far edge is never on the board (told as a raid from that edge, named in the alert at once); it has the tab as soon as any other (1.7 s) and the tab is gone 1 s later, by that edge; Dew\'s light on the sidebar stops one that has the tab, and the tab flies back; one that comes down the gutter from the window\'s top is told as that, has the tab as soon and is gone with it 1.4 s later (Dew gets the climbing frames for it, as a shape and as eyes, never the raccoon itself)',
      sneak.first[0] === 'raid' && sneak.first[1] === false && sneak.first[2] === '{"raid":33}' && /STEALING INBOX/.test(sneak.first[3])
      && sneak.edge[0] === false && Math.abs(sneak.edge[1] - 103) <= 2 && Math.abs(sneak.edge[2] - 163) <= 2 && sneak.edge[3] === 'lost' && sneak.edge[4] === '{"raid":0}'
      && sneak.held === 'held' && sneak.scared === true && sneak.saved[0] === 'fly' && sneak.saved[1] === 'found' && sneak.saved[2] === 1
      && sneak.top[0] === '{"raid":1025}' && sneak.top[1] === true && Math.abs(sneak.top[2] - 1.68) < 0.05 && sneak.top[3] === false && Math.abs(sneak.top[4] - 103) <= 2
      && Math.abs(sneak.top[5] - 187) <= 2 && sneak.top[6] === 'lost' && sneak.top[7] === '{"raid":0}' && sneak.climb.join() === '2,2,1.4,false', sneak);
    check('with the tabs in Dew\'s sidebar: of 400 thieves about 3 in 5 cross the board (a third of those onto it down the pipe by TRASH PANDAS: off the board at first, catchable once on it, then to the sidebar like the rest), 1 in 5 come from the window\'s far edge and 1 in 5 from its top',
      sneak.piper[0] === 'drop' && sneak.piper[1] === 205 && sneak.piper[2] === false && sneak.piper[3] > 30 && sneak.piper[4] === 205 && sneak.piper[5] === true && sneak.piper[6] === true && sneak.piper[7] === '{"raid":1}'
      && Math.abs(sneak.mix.board + sneak.mix.pipe - 240) <= 24 && Math.abs(sneak.mix.edge - 80) <= 20 && Math.abs(sneak.mix.top - 80) <= 20 && Math.abs(sneak.mix.pipe - 82) <= 22, sneak);
    check('a raccoon the night sends may come down a drainpipe from over the top (the pipe the light is further from): off the board at first, on the ground about 1.3 s later and on its way; caught on the pipe like any other; one that was placed never does',
      sneak.scamp[0] === 'drop' && sneak.scamp[1] === 27 && sneak.scamp[2] === false && Math.abs(sneak.scamp[3] - 76) <= 4 && sneak.scamp[4] === 'dash'
      && sneak.scampB[0] === 205 && sneak.scampB[1] === 'drop' && sneak.scampB[2] === true && sneak.scampB[3] === 1 && sneak.scampB[4] === 'found' && sneak.placed === 'dash,dash', sneak);
    await rows.close();
  }
  const none = await board();
  const def = await none.run((T) => T.state().tabNames);
  check('the default tabs are the made-up ones', def.join('|') === 'INBOX (9999)|TAXES (DUE)|CAT VIDEOS|PIZZA NEARBY|DOC FINAL(2)', def.join('|'));
  await none.close(); await close();
}
{
  // __dew.tabs from anyone: a huge first entry among 1,000, an entry that is not a string, a sixth that tells when read.
  // The time is the page's own: from before its scripts to DOMContentLoaded, best of 3 loads, against the same page with
  // __dew and no tabs.
  const clock = () => { window.__t0 = performance.now(); document.addEventListener('DOMContentLoaded', () => { window.__loadMs = performance.now() - window.__t0; }); };
  const plain = () => { window.__dew = Object.freeze({ best: 0, sound: false }); };
  const hostile = () => {
    const tabs = ['L'.repeat(64000), { toString() { window.__coerced = true; return 'surprise'; } }, 'two'];
    for (let i = 3; i < 1000; i++) tabs.push('Other ' + i);
    Object.defineProperty(tabs, 5, { get() { window.__peeked = true; return 'sixth'; } });
    window.__dew = Object.freeze({ best: 0, sound: false, tabs: Object.freeze(tabs) });
  };
  const load = async (init) => {
    let best = Infinity, out = null;
    for (let i = 0; i < 3; i++) {
      const { page, close } = await open({ init: [clock, init] });
      out = await page.evaluate(() => ({ ms: window.__loadMs, names: window.__raccoonTest.state().tabNames, peeked: !!window.__peeked, coerced: !!window.__coerced }));
      best = Math.min(best, out.ms); await close();
    }
    return Object.assign(out, { ms: best });
  };
  const base = await load(plain), big = await load(hostile);
  check('a 64,000-character first entry among 1,000 adds no load time to speak of (under 150 ms over the page without tabs)', big.ms - base.ms < 150, `${big.ms.toFixed(1)} ms against ${base.ms.toFixed(1)} ms`);
  check('nothing past the fifth entry is read, nothing that is not a string is turned into one, and every name still fits',
    !big.peeked && !big.coerced && big.names.join('|') === 'LLLLLLLLLLLL|TAXES (DUE)|TWO|OTHER 3|OTHER 4', big);
}

// ===================================================================================================================
section('page contract: the view, real clicks at any scale');
{
  const viewCase = async (name, viewport, dpr, want) => {
    const { run, page, close } = await board({ viewport, dpr });
    const v = await run((T, h) => {
      h.board(111);
      const c = document.querySelector('canvas'), r = c.getBoundingClientRect();
      return { view: T.state().view, w: r.width, h: r.height, left: r.left, top: r.top, backing: c.width, iw: innerWidth, ih: innerHeight, dpr: devicePixelRatio, ir: getComputedStyle(c).imageRendering };
    });
    check(`${name}: ${want.text}`, want.ok(v), v);
    // a real click on a raccoon, mapped through view, finds it; a real click on nothing dims
    const r = await run((T, h) => { const id = T.spawn('scamp', { x: 97, y: 151, quiet: true }); return h.rac(id); });
    await page.mouse.click(v.view.left + r.x * v.view.scale, v.view.top + r.y * v.view.scale);
    const a = await run((T) => ({ caught: T.state().caught, beam: T.state().beam, dim: T.state().dim }));
    check(`${name}: a real click mapped through view finds the raccoon at once`, a.caught === 1 && Math.abs(a.beam.x - r.x) <= 1 && Math.abs(a.beam.y - r.y) <= 1 && !a.dim, a);
    await page.mouse.click(v.view.left + 250 * v.view.scale, v.view.top + 40 * v.view.scale);
    const m = await run((T) => ({ dim: T.state().dim, caught: T.state().caught }));
    check(`${name}: a real click that hits nothing dims the light`, m.dim === true && m.caught === 1, m);
    await page.mouse.move(v.view.left + 30 * v.view.scale, v.view.top + 60 * v.view.scale);
    const mv = await run((T) => T.state().beam);
    check(`${name}: the light follows the pointer`, Math.abs(mv.x - 30) <= 1 && Math.abs(mv.y - 60) <= 1, mv);
    await close();
  };
  await viewCase('1280x720', { width: 1280, height: 720 }, 1, { text: 'a whole scale (4x), pixel for pixel', ok: (v) => v.view.scale === 4 && v.view.left === 0 && v.view.top === 0 && v.backing === 1280 && v.ir === 'pixelated' });
  await viewCase('1000x700', { width: 1000, height: 700 }, 1, { text: '3x fills 96% of the width: whole, centered', ok: (v) => v.view.scale === 3 && v.view.left === 20 && v.view.top === 80 });
  await viewCase('915x515 (Dew\'s card)', { width: 915, height: 515 }, 1, { text: '2x would fill 70%, so it fills the box exactly (a fractional scale), 16:9', ok: (v) => v.view.scale % 1 !== 0 && v.w >= 0.97 * 915 && v.w <= 915 && v.h <= 515 && Math.abs(v.w / v.h - 16 / 9) < 0.001 && v.backing === 960 });
  await viewCase('500x300 at devicePixelRatio 2', { width: 500, height: 300 }, 2, { text: '3 device px a scene px (480x270 CSS), view scale 1.5', ok: (v) => v.dpr === 2 && v.view.scale === 1.5 && v.w === 480 && v.h === 270 && v.view.left === 10 && v.view.top === 15 });
  await viewCase('280x200 (a narrow side card)', { width: 280, height: 200 }, 1, { text: 'smaller than the scene: it shrinks to fit', ok: (v) => Math.abs(v.w - 280) < 0.01 && v.h <= 200 && v.view.scale < 1 });
}

// ===================================================================================================================
section('page contract: catchable means one real click, one catch');
{
  const { run, page, close } = await board({ viewport: { width: 1000, height: 700 } });   // 3x, the board starts at x 20, y 80
  const pubNow = () => page.evaluate(() => window.__raccoonState());
  const realClick = async (x, y) => { const v = (await pubNow()).view; await page.mouse.click(v.left + x * v.scale, v.top + y * v.scale); };
  const targets = (s) => s.raccoons.filter((r) => r.onBoard && r.catchable);

  // One of each thing published as catchable: a real click at its published place adds exactly one catch.
  const KINDS = {
    'a scamp in the open': [1, (T) => { T.spawn('scamp', { x: 150, y: 148, quiet: true }); }],
    'a scamp hiding behind a can': [1, (T) => { T.spawn('scamp', { spot: 2, state: 'hide', quiet: true }); }],
    'a cone head': [2, (T) => { T.spawn('cone', { x: 80, y: 150 }); T.step(20); }],
    'a thief on its pipe': [1, (T) => { T.spawn('thief', { tab: 1, state: 'climb', y: 90 }); T.step(2); }],
    'a thief tugging a tab': [1, (T) => { T.spawn('thief', { tab: 3, state: 'tug' }); T.step(2); }],
    'a thief carrying a tab': [1, (T) => { T.spawn('thief', { tab: 2, state: 'carry', x: 124 }); T.step(2); }],
    'the cart with its two riders': [3, (T) => { T.spawn('cart', { x: 140 }); T.step(2); }],
    'a raccoon out of the trench coat': [3, (T, h) => { const id = T.spawn('trench', { x: 160, y: 150 }); T.step(1); h.zap(id); h.park(); T.step(10); }],
    'a raccoon frozen by Pashmak': [1, (T, h) => { T.spawn('scamp', { x: 90, y: 150, quiet: true }); T.pashmak({ x: 200, sit: 60 }); T.step(1); const p = T.state().pashmak; T.pointer(p.x, p.y); T.click(); h.park(); T.step(5); }],
  };
  const one = [];
  for (const [name, [night, setup]] of Object.entries(KINDS)) {
    await run((T, h, a) => { h.board(300, a.night); }, { night });
    await run(setup);
    const s0 = await pubNow(), t = targets(s0)[0];
    if (!t) { one.push({ name, error: 'nothing catchable' }); continue; }
    await realClick(t.x, t.y);
    const s1 = await pubNow();
    if (s1.caught - s0.caught !== 1) one.push({ name, kind: t.kind, rose: s1.caught - s0.caught });
  }
  check('a scamp, a hider, a cone head, a thief (climbing, tugging, carrying), the cart, a coat raccoon, a frozen one: each real click at a published catchable place adds exactly 1 to caught', one.length === 0, one);

  // What is not catchable says so: the trench coat, a raccoon already found, and anything while a click would do
  // something else (the light is dimmed after a miss, the game is paused, the title is up).
  const not = await run((T, h) => {
    const out = {}, flags = () => window.__raccoonState().raccoons.map((r) => r.catchable);
    h.board(301, 3); T.spawn('trench', { x: 160, y: 150 }); T.step(1); out.coat = flags();
    h.board(301); const a = T.spawn('scamp', { x: 150, y: 148, quiet: true }); h.zap(a); out.found = flags();
    h.board(301); T.spawn('scamp', { x: 150, y: 148, quiet: true }); out.before = flags();
    T.pointer(236, 50); T.click(); out.dimmed = { dim: T.state().dim, flags: flags() };
    h.until((q) => !q.dim, 60); out.relit = flags();
    T.tap('p'); out.paused = flags(); T.tap('p');
    T.seed(301); T.step(200); out.title = { n: flags().length, any: flags().some(Boolean) };
    return out;
  });
  check('not catchable: the trench coat, a found raccoon, and every raccoon while the light is dimmed, the game is paused or the title is up',
    not.coat.join() === 'false' && not.found.join() === 'false' && not.before.join() === 'true' && not.dimmed.dim && not.dimmed.flags.join() === 'false' && not.relit.join() === 'true' && not.paused.join() === 'false' && not.title.n > 0 && !not.title.any, not);

  // A raccoon already found (paws up, then running off) is no target: a click on or near it goes to the catchable one.
  const over = {};
  await run((T, h) => { h.board(302); T.spawn('scamp', { x: 150, y: 148, quiet: true }); T.spawn('scamp', { x: 150, y: 148, quiet: true }); });
  await realClick(150, 141); over.first = (await pubNow()).caught;
  await realClick(150, 141); over.second = (await pubNow()).caught;                          // the found one stands on the other
  await run((T, h) => { h.board(302); const a = T.spawn('scamp', { x: 150, y: 148, quiet: true }); h.zap(a); h.park(); T.spawn('scamp', { x: 160, y: 148, quiet: true }); });
  await realClick(154, 141); over.near = (await pubNow()).caught;                            // 4 px from the found one, 6 from the other
  over.leaving = await run((T, h) => {
    h.board(302); const a = T.spawn('scamp', { x: 150, y: 148, quiet: true }); h.zap(a); h.park();
    h.until(() => h.rac(a).state === 'leave', 120);
    const l = h.rac(a); T.spawn('scamp', { x: l.fx, y: l.fy, quiet: true });
    T.pointer(l.x, l.y); T.tap(' ');                                                           // Space, on the one running off
    return { state: l.state, caught: T.state().caught };
  });
  over.hold = await run((T, h) => {
    h.board(302); const a = T.spawn('scamp', { x: 150, y: 148, quiet: true }); h.zap(a); h.park();
    const b = T.spawn('scamp', { x: 150, y: 148, quiet: true });
    T.pointer(150, 141); T.step(3);
    return { found: h.rac(a).hold, live: h.rac(b).hold };
  });
  check('a found raccoon never takes a click, Space or the ring from a catchable one under or near it',
    over.first === 1 && over.second === 2 && over.near === 2 && over.leaving.state === 'leave' && over.leaving.caught === 2 && over.hold.found === 0 && over.hold.live > 0, over);
  const again = await run((T, h) => { h.board(303); const a = T.spawn('scamp', { x: 150, y: 148, quiet: true }); h.zap(a); h.zap(a); return { caught: T.state().caught, dim: T.state().dim }; });
  check('a second click on a raccoon just found (nothing else there) finds nothing and is forgiven: no dim', again.caught === 1 && again.dim === false, again);

  // The same promise through whole nights as they come: at every look, each published catchable raccoon is clicked for
  // real and caught must rise by exactly 1; now and then a click on the sky, after which nothing may be catchable.
  const wrong = [];
  let clicks = 0, kinds = new Set(), dimLooks = 0;
  for (const [seed, night] of [[311, 3], [312, 6]]) {
    await run((T, h, a) => { T.seed(a.seed); T.tap(' '); T.night(a.night); T.pointer(236, 50); }, { seed, night });
    for (let i = 0; i < 260; i++) {
      await run((T) => { T.step(9); });
      const s0 = await pubNow();
      if (s0.mode === 'over') break;
      if (s0.mode !== 'play') { if (targets(s0).length) wrong.push({ seed, i, mode: s0.mode, catchable: targets(s0).length }); continue; }
      if (i % 9 === 4) {
        await realClick(236, 20);                                                              // the open sky, under the tab strip
        const s1 = await pubNow(), dim = await run((T) => T.state().dim);
        if (dim) { dimLooks++; if (targets(s1).length) wrong.push({ seed, i, dimmed: true, catchable: targets(s1).length }); }
        continue;
      }
      const list = targets(s0), t = list[i % (list.length || 1)];
      if (!t) continue;
      await realClick(t.x, t.y); clicks++; kinds.add(t.kind);
      const s1 = await pubNow();
      if (s1.caught - s0.caught !== 1) wrong.push({ seed, i, kind: t.kind, state: t.state, at: [t.x, t.y], rose: s1.caught - s0.caught });
    }
  }
  check('through nights 3 and 6 as they come (carts, coats, thieves, hats): every real click on a published catchable raccoon adds exactly 1, and nothing is catchable while dimmed or in the banner',
    wrong.length === 0 && clicks > 60 && kinds.has('cart') && kinds.has('thief') && dimLooks > 5, { wrong: wrong.slice(0, 6), clicks, kinds: [...kinds].join(), dimLooks });

  // The margin beside the board is not the board: a press there is no flash.
  const lb = {};
  await run((T, h) => { h.board(304); T.spawn('thief', { tab: 0, state: 'carry', x: 6, dir: -1 }); T.set({ speed: 0 }); });
  const g = await pubNow(), ty = g.view.top + g.raccoons[0].y * g.view.scale;
  lb.left = g.view.left; lb.target = g.raccoons[0];
  await page.mouse.click(10, ty); lb.margin = await run((T) => ({ caught: T.state().caught, dim: T.state().dim }));
  await page.mouse.click(500, 40); lb.above = await run((T) => ({ caught: T.state().caught, dim: T.state().dim }));
  await page.mouse.click(g.view.left + g.raccoons[0].x * g.view.scale, ty); lb.inside = (await pubNow()).caught;
  await run((T) => { T.tap('p'); }); await page.mouse.click(10, 300); lb.resumed = (await pubNow()).mode;
  await run((T) => { T.seed(304); }); await page.mouse.click(10, 300); lb.started = (await pubNow()).mode;
  check('a press in the margin beside or above the board is not a flash: nothing caught, no dim; on the board the same raccoon is caught; a margin press still resumes and starts',
    lb.left === 20 && lb.target.catchable && lb.margin.caught === 0 && lb.margin.dim === false && lb.above.caught === 0 && lb.above.dim === false && lb.inside === 1 && lb.resumed === 'play' && lb.started === 'play', lb);
  await close();
}

// ===================================================================================================================
section('page contract: sound');
{
  const noAudio = await open({ hash: '', init: [HANDLER, NO_AUDIO, () => { window.__dew = Object.freeze({ best: 0, sound: true }); }] });
  await noAudio.page.waitForFunction(() => typeof window.__raccoonState === 'function');
  await noAudio.page.keyboard.press('Space');
  await noAudio.page.keyboard.press('m');
  await noAudio.page.waitForTimeout(200);
  const a = await noAudio.page.evaluate(() => ({ s: window.__raccoonState(), msgs: window.__msgs.slice() }));
  check('no AudioContext: soundAvailable false, sound off even if Dew kept it on, M does nothing and posts nothing', a.s.soundAvailable === false && a.s.sound === false && a.msgs.every((m) => !m.includes('sound')), { s: a.s.sound, av: a.s.soundAvailable, msgs: a.msgs });
  await noAudio.close();

  // The speaker is drawn only when there is sound to switch.
  const speaker = async (init) => {
    const { run, close } = await board({ init });
    const n = await run((T) => { T.seed(1); T.tap(' '); T.manual(); T.clear(); T.draw(); const d = T.pixels(); let n = 0; for (let y = 171; y < 180; y++) for (let x = 296; x < 320; x++) { const i = (y * 320 + x) * 4; if (d[i] === 0xee && d[i + 1] === 0xec && d[i + 2] === 0xf6) n++; } return { n, av: T.state().soundAvailable }; });
    await close(); return n;
  };
  const withA = await speaker([]), withoutA = await speaker([NO_AUDIO]);
  check('the sound switch and its M are drawn only when Web Audio exists', withA.av === true && withA.n >= 6 && withoutA.av === false && withoutA.n === 0, { withA, withoutA });

  const throwing = await open({ hash: '', init: [HANDLER, () => { window.AudioContext = function () { throw new Error('no audio here'); }; window.webkitAudioContext = undefined; }] });
  await throwing.page.waitForFunction(() => typeof window.__raccoonState === 'function');
  await throwing.page.keyboard.press('Space');
  await throwing.page.keyboard.press('m');
  await throwing.page.waitForTimeout(200);
  const t = await throwing.page.evaluate(() => ({ s: window.__raccoonState(), msgs: window.__msgs.slice() }));
  check('an AudioContext that throws: soundAvailable false after the first key, M does nothing', t.s.soundAvailable === false && t.s.sound === false && t.msgs.length === 0, { av: t.s.soundAvailable, msgs: t.msgs });
  await throwing.close();

  const keys = await open({ hash: '' });
  await keys.page.waitForFunction(() => typeof window.__raccoonState === 'function');
  const prevented = await keys.page.evaluate(() => {
    const out = {};
    for (const [key, code, extra] of [[' ', 'Space'], ['ArrowRight', 'ArrowRight'], ['a', 'KeyA'], ['p', 'KeyP'], ['Escape', 'Escape'], ['m', 'KeyM'], ['x', 'KeyX'], ['Tab', 'Tab'], ['l', 'KeyL', { metaKey: true }], [' ', 'Space', { metaKey: true }]]) {
      const e = new KeyboardEvent('keydown', Object.assign({ key, code, bubbles: true, cancelable: true }, extra || {}));
      window.dispatchEvent(e); out[(extra ? 'meta+' : '') + code] = e.defaultPrevented;
      window.dispatchEvent(new KeyboardEvent('keyup', Object.assign({ key, code, bubbles: true, cancelable: true }, extra || {})));
    }
    return out;
  });
  check('the game\'s keys are taken (preventDefault); others and ⌘ keys are left alone',
    prevented.Space && prevented.ArrowRight && prevented.KeyA && prevented.KeyP && prevented.Escape && prevented.KeyM && !prevented.KeyX && !prevented.Tab && !prevented['meta+KeyL'] && !prevented['meta+Space'], prevented);
  await keys.close();
}

// ===================================================================================================================
section('test mode');
{
  const hookAt = async (hash, init = []) => { const { page, close } = await open({ hash, init }); await page.waitForFunction(() => typeof window.__raccoonState === 'function'); const t = await page.evaluate(() => typeof window.__raccoonTest); await close(); return t; };
  const out = {};
  for (const hash of ['', '#latest', '#test2', '#contest', '#TEST', '#test=1', '#/test']) out[hash || '(none)'] = await hookAt(hash);
  out['#test'] = await hookAt('#test');
  out.flag = await hookAt('', [() => { window.__raccoonTestMode = true; }]);
  out.flagNotTrue = await hookAt('', [() => { window.__raccoonTestMode = 1; }]);
  check('test mode only by the exact fragment #test or __raccoonTestMode === true: #latest, #test2, #contest and the like do not turn it on',
    Object.entries(out).every(([k, v]) => v === (k === '#test' || k === 'flag' ? 'object' : 'undefined')), out);
}

// ===================================================================================================================
section('without test mode: the page runs by itself');
{
  const { page, close } = await open({ hash: '' });
  await page.waitForFunction(() => typeof window.__raccoonState === 'function');
  await page.waitForTimeout(400);
  const lit = async () => page.evaluate(() => { const c = document.querySelector('canvas'), g = document.createElement('canvas'); g.width = 320; g.height = 180; const x = g.getContext('2d'); x.drawImage(c, 0, 0, 320, 180); const d = x.getImageData(0, 0, 320, 180).data; let n = 0, sum = 0; for (let i = 0; i < d.length; i += 4) { if (d[i] > 90 || d[i + 1] > 90 || d[i + 2] > 110) n++; sum = (sum * 31 + d[i] + d[i + 1] * 3 + d[i + 2] * 7) % 1000000007; } return { n, sum }; });
  const a = await lit(); await page.waitForTimeout(700); const b = await lit();
  check('the rAF loop draws the title (thousands of bright pixels)', a.n > 3000, a);
  check('and the picture animates', a.sum !== b.sum, { a: a.sum, b: b.sum });
  const rm = await open({ hash: '', reducedMotion: 'reduce' });
  await rm.page.waitForFunction(() => typeof window.__raccoonState === 'function');
  await rm.page.keyboard.press('Space');
  await rm.page.waitForTimeout(300);
  check('with reduced motion it still starts and plays', (await rm.page.evaluate(() => window.__raccoonState().mode)) === 'play');
  await rm.close();
  await close();
}
{
  const { run, close } = await board({ reducedMotion: 'reduce' });
  const r = await run((T, h) => {
    h.board(121);
    for (let i = 0; i < 5; i++) T.spawn('thief', { tab: i, state: 'carry', x: 6, dir: -1 });
    let shook = false; for (let i = 0; i < 200; i++) { T.step(1); if (T.state().shake) shook = true; }
    return { rm: T.state().reducedMotion, shook, mode: T.state().mode };
  });
  check('reduced motion: no screen shake when a tab is lost', r.rm === true && r.shook === false && r.mode === 'over', r);
  // The marks of a theft hold still: the tab strip (the red frame on a tab being pulled, the empty place of a carried
  // one) and the alert line's left end, over 40 steps. The thieves are frozen in place so only a blink could differ.
  const steady = await run((T, h) => {
    h.board(122, 3);
    T.spawn('thief', { tab: 4, state: 'tug' }); T.spawn('thief', { tab: 0, state: 'carry', x: 160 });
    T.pashmak({ x: 200, sit: 60 }); T.step(1); const p = T.state().pashmak; T.pointer(p.x, p.y); T.click(); h.park();
    const grab = () => { T.draw(); const d = T.pixels(); let k = ''; for (let y = 0; y < 25; y++) for (let x = 0; x < (y < 14 ? 320 : 130); x++) { const i = (y * 320 + x) * 4; k += String.fromCharCode(d[i], d[i + 1], d[i + 2]); } return k; };
    const first = grab(); let same = true, red = 0;
    for (let i = 0; i < 40; i++) { T.step(1); if (grab() !== first) same = false; }
    const d = T.pixels(); for (let y = 0; y < 14; y++) for (let x = 0; x < 320; x++) { const i = (y * 320 + x) * 4; if (d[i] === 255 && d[i + 1] === 64 && d[i + 2] === 64) red++; }
    return { same, red, line: T.state().alertLine, tabs: T.state().tabState.join() };
  });
  check('reduced motion: the stolen-tab marks in the strip and the alert line do not blink', steady.same && steady.red > 40 && steady.line && steady.line.kind === 'steal' && steady.tabs.startsWith('held'), { same: steady.same, red: steady.red, line: steady.line, tabs: steady.tabs });
  await close();
}
{
  // With Reduce Motion Dew runs no raccoon in its sidebar (RaccoonLayer), so the game does not say to light one there.
  const side = () => { window.__dew = Object.freeze({ best: 0, sound: false, rows: true, tabs: ['Inbox', 'Docs'] }); };
  const { run, close } = await board({ init: [side], reducedMotion: 'reduce' });
  const tip = await run((T, h) => { h.board(122); window.__raccoonRows(3); T.spawn('thief', { tab: 1, scripted: true }); T.step(1); return { said: T.state().said, states: T.state().raccoons.map((r) => r.state).join() }; });
  check('reduced motion, tabs in Dew\'s sidebar: a raid is said as one to catch on its way back, not to light at the sidebar', tip.states === 'raid' && /Catch it on its way back/.test(tip.said) && !/Point the light/.test(tip.said), tip);
  const ways = await run((T, h) => {
    // Night 4 as it comes, the light parked: how each thief is first seen. One that sneaks is first seen out at a row.
    const all = [];
    for (let seed = 123; seed < 131; seed++) {                                                  // two tabs a game, eight games
      T.seed(seed); T.tap(' '); T.night(4); h.park(); window.__raccoonRows(3);
      const first = {};
      for (let i = 0; i < 60 * 60 && T.state().mode === 'play'; i++) { for (const r of T.state().raccoons) if (r.kind === 'thief' && !(r.id in first)) first[r.id] = r.state; T.step(1); }
      all.push(...Object.values(first));
    }
    return all;
  });
  check('reduced motion, tabs in Dew\'s sidebar: no thief sneaks to a row unseen (it could not be stopped): each one crosses the board', ways.length >= 12 && !ways.includes('raid'), ways);
  await close();
}

// ===================================================================================================================
section('the street lamp is a look only');
{
  // The lamp's pool shows scenery part-lit. It must not light an animal. Four pictures of the same moment: animals in
  // the pool or none, the lamp on or off (T.set({ noLamp })). Every pixel an animal changes in the dark is the same
  // with the lamp on (shown 0), and every pixel with the lamp on is either the dark picture's or the lamp-lit scenery's
  // with no animal there (made 0): the lamp never makes a color because of an animal. The cone head's cone is away
  // from the pool, so no prop in the pool moves between the pictures.
  const { run, close } = await board();
  const r = await run((T, h) => {
    const shot = (animals, lamp) => {
      h.board(31, 3);
      if (animals) {
        T.spawn('scamp', { x: 262, y: 150, quiet: true, open: true }); T.spawn('scamp', { spot: 3, state: 'hide', quiet: true }); T.spawn('cone', { x: 244, y: 140 });
        T.spawn('trench', { x: 286, y: 152 }); T.spawn('cart', { x: 252, dir: 1 }); T.spawn('thief', { tab: 2, state: 'carry', x: 300, dir: -1 }); T.spawn('cat', { x: 270 });
        T.pashmak({ x: 276, sit: 60 });
      }
      T.set({ noLamp: !lamp }); T.step(12); T.draw();
      return { px: Array.from(T.pixels()), st: T.state() };
    };
    const A1 = shot(true, true), A0 = shot(true, false), B1 = shot(false, true), B0 = shot(false, false);
    const lamp = T.cfg.lamp, out = { animal: 0, shown: 0, made: 0, pool: 0, lit: A1.st.raccoons.filter((q) => q.lit).length, same: JSON.stringify(A1.st.raccoons) === JSON.stringify(A0.st.raccoons) };
    for (let y = 14; y < 170; y++) for (let x = 0; x < 320; x++) {
      const i = (y * 320 + x) * 4, eq = (a, b) => a.px[i] === b.px[i] && a.px[i + 1] === b.px[i + 1] && a.px[i + 2] === b.px[i + 2];
      const inPool = Math.hypot((x - lamp.x) / lamp.rx, (y - lamp.y) / lamp.ry) <= 1;
      if (!eq(B1, B0)) out.pool++;
      if (!eq(A0, B0)) { if (inPool) out.animal++; if (!eq(A1, A0)) out.shown++; }
      if (!eq(A1, A0) && !eq(A1, B1)) out.made++;
    }
    return out;
  });
  check('the lamp pool shows scenery only: with a scamp, a hider, a cone head, the coat, the cart, a thief with a tab, the cat and Pashmak in it, every animal pixel is the one the dark shows and the lamp makes no color because of them; nothing is lit, and nothing moves differently',
    r.pool > 1000 && r.animal > 300 && r.shown === 0 && r.made === 0 && r.lit === 0 && r.same, r);
  await close();
}

// ===================================================================================================================
section('a bot that aims only from the canvas pixels');
{
  // It aims from the picture alone, read back from the page's canvas: a raccoon's eyes (green shine in the dark, a pale
  // glint in the light). With no eyes in sight it sweeps the alley. It never reads a position, a kind, a state or a
  // word from the page. It moves the pointer like a hand (at most 7 px a step) and holds; it never clicks.
  // window.__raccoonState() is read for its mode, night, score and tabs only: to know when to stop and what to report.
  const { run, close } = await board();
  const r = await run((T) => {
    T.seed(2026); T.tap(' ');
    const GLINT = ['#f4fff0', '#f6fde9'];                    // an eye's glint in the light: as drawn, and under the light's warm tint
    let bx = 160, by = 100, tx = 160, ty = 120, sweep = 0, lastNight = 1;
    const log = [], MAX = 60 * 240;
    let i = 0;
    for (; i < MAX; i++) {
      const s = window.__raccoonState();
      if (s.mode === 'over') break;
      if (s.night !== lastNight) { log.push({ night: s.night, at: Math.round(i / 60), tabs: s.tabs, score: s.score }); lastNight = s.night; if (s.night >= 4) break; }
      if (i % 3 === 0 && s.mode === 'play') {
        const pts = T.find(['#7dff86']).concat(T.find(GLINT, 0, 0, 3)), groups = [];
        for (const p of pts) { let g = groups.find((q) => Math.abs(q.x1 - p[0]) <= 7 && p[0] - q.x0 <= 9 && Math.abs(q.y1 - p[1]) <= 2); if (g) { g.n++; g.x0 = Math.min(g.x0, p[0]); g.x1 = Math.max(g.x1, p[0]); g.y1 = Math.max(g.y1, p[1]); } else groups.push({ x0: p[0], x1: p[0], y0: p[1], y1: p[1], n: 1 }); }
        const eyes = groups.filter((g) => g.n <= 6 && g.x1 - g.x0 <= 9 && g.y1 - g.y0 <= 2).map((g) => [(g.x0 + g.x1) / 2, (g.y0 + g.y1) / 2 + 1]);
        if (eyes.length) { eyes.sort((a, b) => Math.hypot(a[0] - bx, a[1] - by) - Math.hypot(b[0] - bx, b[1] - by)); tx = eyes[0][0]; ty = eyes[0][1]; }
        else { sweep += 0.05; tx = 160 + 130 * Math.sin(sweep); ty = 135 + 25 * Math.sin(sweep * 2.3); }
      }
      const dx = tx - bx, dy = ty - by, d = Math.hypot(dx, dy), m = Math.min(7, d);
      if (d > 0) { bx += dx / d * m; by += dy / d * m; }
      T.pointer(bx, by); T.step(1);
    }
    const s = window.__raccoonState();
    return { night: s.night, mode: s.mode, score: s.score, caught: s.caught, tabs: s.tabs, seconds: Math.round(i / 60), log };
  });
  check('the bot clears 3 nights aiming from the canvas pixels alone', r.night >= 4 && r.mode !== 'over', r);
  check('and keeps most of its tabs', r.tabs >= 3, `tabs ${r.tabs}, score ${r.score}, ${r.seconds} s`);
  console.log('      bot: ' + JSON.stringify(r));
  await close();
}

// ===================================================================================================================
section('offline');
check('zero network requests in every page above', requests.length === 0, requests.slice(0, 5).join(', '));
check("zero violations of Dew's policy", violations.length === 0, violations.slice(0, 5).join(', '));
check('zero console errors or warnings', pageErrors.length === 0, pageErrors.slice(0, 5).join(' | '));

await browser.close();
fs.rmSync(tmp, { recursive: true, force: true });
console.log(`\n${total - failures}/${total} passed${failures ? `, ${failures} FAILED` : ''}`);
process.exit(failures ? 1 : 0);
