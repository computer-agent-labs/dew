#!/usr/bin/env node
// Dew E2E fixture server — zero dependencies (Node >= 20).
//
// Serves Tests/Fixtures on two origins (primary + "alt" for cross-origin flows such as OAuth
// popups and cross-origin iframes) and implements the dynamic routes the E2E/perf suites need.
// A checkout with Private/ also serves Private/Tests/Fixtures at the same paths, for what Tests/Fixtures doesn't have.
//
// Usage: node scripts/fixture-server.mjs [--port 0] [--alt-port 0] [--root Tests/Fixtures]
//                                        [--port-file f] [--log f] [--quiet]
// On start prints one JSON line to stdout: {"ready":true,"url":...,"altURL":...,"refusedURL":...}
// and (with --port-file) writes the same JSON to that file.
//
// Dynamic routes (all no-store):
//   /__config.js                 window.FIXTURE = {origin, altOrigin, refusedOrigin, comebackOrigin, invalidHostURL,
//                                badCertOrigin, certificateAskingOrigin, startingOrigin}
//   badCertOrigin                https://localhost:<port>, the alt pages over TLS with a self-signed certificate made at
//                                start (openssl): a certificate warning with no internet. Empty when openssl fails.
//   certificateAskingOrigin      https://localhost:<port>, the bad-certificate pages from a server that asks for a client
//                                certificate of an authority nobody has one from, and answers without. Empty without it.
//   startingOrigin               https://localhost:<port>, the bad-certificate server behind a server still starting:
//                                while /__starting?ms=N runs, every handshake is refused (a TLS protocol_version alert,
//                                Chromium's ERR_SSL_VERSION_OR_CIPHER_MISMATCH); after it, connections pass through to
//                                badCertOrigin. Empty without it.
//   /__starting?ms=N             refuses startingOrigin's handshakes for the next N ms (0: none, from now) and starts the
//                                count of refused ones over; {refusing, ms, origin}
//   /__startingCount             {refused, refusing}: the handshakes startingOrigin refused since the last /__starting
//   /gate?key=K                  an empty script, held while gate K is closed (default: open)
//   /__gate?key=K&state=closed|open   closes / opens gate K (opening answers every request it held)
//   /__comeback?state=up|down    starts / stops the "comeback" server (comebackOrigin, down at first): the same pages
//                                as alt, for a page that failed while its server was down and loads once it's back
//   /__health                    "ok"
//   /__report?key=K   POST       store a JSON/text body under K (pages call F.post)
//   /__report?key=K   GET        stored value or 404;  /__reports GET all;  /__reports DELETE clears
//   /__hits?path=P               {"path":P,"count":n} number of requests seen for pathname P
//   /__hits DELETE               reset hit counters
//   /__requests?path=P           last 50 requests for P (method, headers, time)
//   /__next?path=P&delay=ms      the next request for pathname P waits ms first;  &fail=1: its connection is dropped
//          &fail=1&count=N       instead (a network error); &count=N: the next N requests. Arming again replaces it
//                                (no delay / fail: cleared). Tests of a page loaded again later.
//   /api/token?delay=ms&state=s  {"token":..., "state":...} after delay
//   /api/delay?ms=N              {"delayed":N}
//   /slow?ms=N                   HTML page delivered after N ms
//   /slow-body?ms=N&chunks=M     HTML streamed in M chunks spread over N ms
//   /hang                        never responds (until the client gives up / server stops)
//   /status/<code>               responds with that status code and a small HTML body
//   /redirect?to=URL&code=302    single redirect;  /redirect-loop?n=i  infinite redirect loop
//   /login/redirect?to=URL       the same, at a site's own log-in address (one that sends on to its sign-in provider)
//   /download/attachment?name=f&size=n&type=mime   Content-Disposition: attachment
//   /download/slow?size=n&rate=bytesPerSec&name=f  throttled attachment with Content-Length
//   /download/pdf?name=f.pdf&title=t   tiny valid PDF as attachment (title: its document Title metadata)
//   /auth/basic?user=u&pass=p    HTTP Basic auth (realm "Dew E2E")
//   any file with ?pip=off       its page blocks Picture in Picture (Permissions-Policy: picture-in-picture=())
//   /echo/headers                JSON of request headers
//   /ua-hints                    UA client hints lab: the page, a same-origin iframe (/ua-hints/frame) and a dedicated
//                                worker (/ua-hints/worker.js) each read navigator.userAgent / userAgentData (with
//                                high-entropy values) and fetch /echo/headers; window.__ua is {main, frame, worker} once
//                                all three have. Each page also holds its own navigation request's UA headers. Asks for
//                                the high-entropy hints with Accept-CH and Critical-CH (the first request is retried with them).
//                                ?x=1 adds a cross-site frame (the other of 127.0.0.1 / localhost): window.__ua.xframe
//   /ua-hints/workers?as=X       the same reads in a service worker (/ua-hints/sw.js?as=X, scope /ua-hints/as-X/, its
//                                script's own request headers included) and a shared worker (/ua-hints/shared.js?as=X):
//                                window.__ua is {service, shared}; the page unregisters its service worker after
//   /cookie/set?name=n&value=v&maxAge=s[&httpOnly=1][&to=url][&ms=N]   after N ms, sets a persistent cookie
//                                (HttpOnly, as a sign-in's: pages can't read it), and with `to` redirects there; /cookie/get → JSON of the cookies its request carried
//   /theme?meta=RRGGBB&top=RRGGBB&bg=RRGGBB&title=t  page with theme-color meta and colored top band
//   /favicon.svg?shape=comment   the Discussion fixture's speech bubble (dewAgent/agent-comment-icon.svg)
//   /favicon.svg?color=RRGGBB    SVG favicon;  /favicon.png?color=RRGGBB  16x16 PNG favicon
//   /favicon/page?mode=drawn|session&color=RRGGBB  page whose icon it draws itself (a data: URL, like Slack's badge) or
//                                one only its own session can fetch: /favicon/session.png?color=RRGGBB (32x32 PNG,
//                                403 without the cookie the page sets)
//   /tab?n=N&color=RRGGBB        tiny page titled "Tab N" (tab stress)
//   /bfcache?color=RRGGBB        page painted that color, served without no-store so the back-forward cache can keep it;
//                                window.__shows counts its pageshow events, window.__persisted says the last came from it
//   /cacheable/<path>            the static file <path> without no-store (the back-forward cache can keep the page; its
//                                relative links stay under /cacheable/)
//   /stress/dom?n=N              server-rendered heavy DOM page (n rows)
//   /stress/iframes?n=N&cross=1  page with N iframes (alternating cross-origin when cross=1)
//   /mock-api/…, /mock-files/…  mock Dew backend (scripts/mock-dew/index.mjs documents its routes)
//   FedCM identity provider (the RP page is engine/fedcm-rp.html, the IdP is the alt origin as
//   http://localhost:<port>; one made-up account, no real one):
//   /.well-known/web-identity    the IdP's provider list (its /fedcm/config.json)
//   /fedcm/config.json           accounts, client metadata, assertion and login endpoints
//   /fedcm/accounts              the account while the dew_idp=1 cookie is set (approved for "dew-rp" once it signed
//                                in there, until logout or __mode?reset=1), else none
//   /fedcm/client_metadata       privacy policy and terms on the RP's origin (/fedcm/privacy, /fedcm/terms: hit counted)
//   /fedcm/assertion  POST       {"token":"fixture-token"}, or FedCM's error with a More details URL in error mode
//   /fedcm/login                 the login_url pop-up: after the mode's delay (or its button) it signs in (/fedcm/signin),
//                                says navigator.login.setStatus('logged-in'), then IdentityProvider.close(); reports
//                                key "fedcm.login" = typeof IdentityProvider
//   /fedcm/signin  GET|POST      sets dew_idp=1 and Set-Login: logged-in;  /fedcm/logout: clears both, logged-out
//   /fedcm/forget                clears the cookies only (the browser still thinks it's signed in: a mismatch)
//   /fedcm/__mode?error=0|1&loginDelay=ms&reset=1   assertion errors on/off, the login pop-up's delay (default
//                                300 ms); reset: not approved, no login reports
import http from 'node:http';
import https from 'node:https';
import net from 'node:net';
import os from 'node:os';
import {execFileSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import {fileURLToPath} from 'node:url';
import {createDewMock} from './mock-dew/index.mjs';

const args = parseArgs(process.argv.slice(2));
const scriptDir = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(args.root || path.join(scriptDir, '..', 'Tests', 'Fixtures'));
// The private side's fixtures (docs/public-repo.md), under the same paths: only without --root, and only when there.
const privateRoot = args.root ? null : path.resolve(scriptDir, '..', 'Private', 'Tests', 'Fixtures');
const roots = [root, ...(privateRoot && fs.existsSync(privateRoot) ? [privateRoot] : [])];
const host = args.host || '127.0.0.1';
const quiet = !!args.quiet;
const logStream = args.log ? fs.createWriteStream(args.log, {flags: 'a'}) : null;

const reports = new Map();
const hits = new Map();
const requestLog = new Map();
const hanging = new Set();
let origin = '', altOrigin = '', refusedOrigin = '', comebackOrigin = '', badCertOrigin = '', certificateAskingOrigin = '', startingOrigin = '';
let startingUntil = 0, startingRefused = 0;  // /__starting: refusing handshakes until then; how many it has refused
let comebackPort = 0, comeback = null;
const gates = new Map();  // key → requests held while the gate is closed

const MIME = {
  '.html': 'text/html; charset=utf-8', '.htm': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8', '.json': 'application/json; charset=utf-8',
  '.txt': 'text/plain; charset=utf-8', '.svg': 'image/svg+xml', '.png': 'image/png', '.ico': 'image/x-icon',
  '.jpg': 'image/jpeg', '.gif': 'image/gif', '.webm': 'video/webm', '.webp': 'image/webp', '.wav': 'audio/wav',
  '.ogg': 'audio/ogg', '.opus': 'audio/ogg', '.pdf': 'application/pdf', '.wasm': 'application/wasm',
  '.bin': 'application/octet-stream',
};

function parseArgs(a) {
  const o = {};
  for (let i = 0; i < a.length; i++) {
    const m = a[i].match(/^--([^=]+)(?:=(.*))?$/);
    if (!m) continue;
    if (m[2] !== undefined) o[m[1]] = m[2];
    else if (i + 1 < a.length && !a[i + 1].startsWith('--')) o[m[1]] = a[++i];
    else o[m[1]] = true;
  }
  return o;
}

function log(line) {
  if (logStream) logStream.write(line + '\n');
  if (!quiet) process.stderr.write(line + '\n');
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const clampInt = (v, def, min, max) => {
  const n = Number.parseInt(v ?? '', 10);
  return Number.isFinite(n) ? Math.min(max, Math.max(min, n)) : def;
};
const hex = (v, def) => (/^[0-9a-fA-F]{6}$/.test(v || '') ? '#' + v.toLowerCase() : def);
const esc = (s) => String(s).replace(/[&<>"']/g, (c) => ({'&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;'}[c]));

function send(res, status, body, headers = {}) {
  const buf = Buffer.isBuffer(body) ? body : Buffer.from(String(body));
  res.writeHead(status, {'Cache-Control': 'no-store', 'Content-Length': buf.length, ...headers});
  res.end(buf);
}
const sendJSON = (res, status, obj, headers = {}) =>
  send(res, status, JSON.stringify(obj), {'Content-Type': 'application/json; charset=utf-8', 'Access-Control-Allow-Origin': '*', ...headers});
const sendHTML = (res, status, html, headers = {}) => send(res, status, html, {'Content-Type': 'text/html; charset=utf-8', ...headers});

// /ua-hints: what a page, its same-origin iframe and its dedicated worker send and see of the user agent.
const UA_HINTS = ['Sec-CH-UA-Full-Version-List', 'Sec-CH-UA-Platform-Version', 'Sec-CH-UA-Arch', 'Sec-CH-UA-Model',
  'Sec-CH-UA-Bitness', 'Sec-CH-UA-Full-Version'];
const uaHeaders = (headers) => Object.fromEntries(Object.entries(headers).filter(([k]) => k === 'user-agent' || k.startsWith('sec-ch-ua')));
const UA_READ = `async function readUA() {
  const d = navigator.userAgentData;
  let high = null;
  try { high = d ? await d.getHighEntropyValues(['architecture', 'bitness', 'model', 'platformVersion', 'fullVersionList', 'uaFullVersion', 'formFactors', 'wow64']) : null; } catch (e) { high = {error: String(e)}; }
  const echo = await fetch('/echo/headers', {cache: 'no-store'}).then((r) => r.json());
  const headers = Object.fromEntries(Object.entries(echo.headers).filter(([k]) => k === 'user-agent' || k.startsWith('sec-ch-ua')));
  return {userAgent: navigator.userAgent, navigatorPlatform: navigator.platform, hasUserAgentData: 'userAgentData' in navigator,
          brands: d ? d.brands : null, mobile: d ? d.mobile : null,
          platform: d ? d.platform : null, high, fetchHeaders: headers};
}`;
function uaHintsRoute(req, res, p) {
  const hints = {'Accept-CH': UA_HINTS.join(', '), 'Critical-CH': UA_HINTS.join(', ')};
  const nav = JSON.stringify(uaHeaders(req.headers));
  if (p === '/ua-hints/worker.js') {
    return send(res, 200, `${UA_READ}\nreadUA().then((r) => postMessage(r), (e) => postMessage({error: String(e)}));`,
      {'Content-Type': 'text/javascript; charset=utf-8'});
  }
  if (p === '/ua-hints/frame') {
    return sendHTML(res, 200, `<!doctype html><title>UA frame</title><script>${UA_READ}
const key = location.search.includes('x=1') ? 'uaXFrame' : 'uaFrame';
readUA().then((r) => parent.postMessage({[key]: {...r, navigation: ${nav}}}, '*'), (e) => parent.postMessage({[key]: {error: String(e)}}, '*'));</script>`, hints);
  }
  return sendHTML(res, 200, `<!doctype html><title>UA hints</title><body><h1>UA hints</h1><script>${UA_READ}
const out = {};
const cross = location.search.includes('x=1');
const done = () => { if (out.main && out.frame && out.worker && (!cross || out.xframe)) window.__ua = out; };
addEventListener('message', (e) => {
  if (e.data && e.data.uaFrame) { out.frame = e.data.uaFrame; done(); }
  if (e.data && e.data.uaXFrame) { out.xframe = e.data.uaXFrame; done(); }
});
readUA().then((r) => { out.main = {...r, navigation: ${nav}}; done(); }, (e) => { out.main = {error: String(e)}; done(); });
const w = new Worker('/ua-hints/worker.js');
w.onmessage = (e) => { out.worker = e.data; done(); };
w.onerror = (e) => { out.worker = {error: String(e.message || e)}; done(); };
const f = document.createElement('iframe'); f.src = '/ua-hints/frame'; document.body.appendChild(f);
if (cross) {
  // ?x=1: a cross-site frame too (localhost beside 127.0.0.1: another site, its own process).
  const host = location.hostname === 'localhost' ? '127.0.0.1' : 'localhost';
  const x = document.createElement('iframe'); x.src = location.protocol + '//' + host + ':' + location.port + '/ua-hints/frame?x=1';
  document.body.appendChild(x);
}
</script></body>`, hints);
}

// /ua-hints/workers: the same reads in a service worker and a shared worker, one of each per `as` (a fresh start).
function uaWorkersRoute(req, res, p, q) {
  const as = (q.get('as') || 'dew').replace(/[^A-Za-z0-9_-]/g, '');
  const hints = {'Accept-CH': UA_HINTS.join(', ')};
  const script = JSON.stringify(uaHeaders(req.headers));
  if (p === '/ua-hints/sw.js') {
    return send(res, 200, `${UA_READ}
const SCRIPT_HEADERS = ${script};
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (e) => e.waitUntil(self.clients.claim()));
self.addEventListener('message', (e) => {
  readUA().then((r) => e.ports[0].postMessage({...r, scriptHeaders: SCRIPT_HEADERS}),
                (err) => e.ports[0].postMessage({error: String(err)}));
});`, {'Content-Type': 'text/javascript; charset=utf-8', ...hints});
  }
  if (p === '/ua-hints/shared.js') {
    return send(res, 200, `${UA_READ}
const SCRIPT_HEADERS = ${script};
onconnect = (e) => { const port = e.ports[0];
  readUA().then((r) => port.postMessage({...r, scriptHeaders: SCRIPT_HEADERS}), (err) => port.postMessage({error: String(err)})); };`,
      {'Content-Type': 'text/javascript; charset=utf-8', ...hints});
  }
  return sendHTML(res, 200, `<!doctype html><title>UA workers</title><body><h1>UA workers</h1><script>
const out = {};
const done = () => { if (out.service && out.shared) window.__ua = out; };
(async () => {
  try {
    const scope = '/ua-hints/as-${as}/';
    const reg = await navigator.serviceWorker.register('/ua-hints/sw.js?as=${as}', {scope});
    const sw = reg.active || await new Promise((resolve) => {
      const w = reg.installing || reg.waiting;
      w.addEventListener('statechange', () => { if (w.state === 'activated') resolve(w); });
    });
    const channel = new MessageChannel();
    out.service = await new Promise((resolve) => { channel.port1.onmessage = (e) => resolve(e.data); sw.postMessage('read', [channel.port2]); });
    await reg.unregister();
  } catch (e) { out.service = {error: String(e)}; }
  done();
})();
try {
  const shared = new SharedWorker('/ua-hints/shared.js?as=${as}', {name: 'ua-${as}-' + Date.now()});
  shared.port.onmessage = (e) => { out.shared = e.data; done(); };
  shared.port.start();
} catch (e) { out.shared = {error: String(e)}; done(); }
</script></body>`, hints);
}

function page(title, body, head = '') {
  return `<!doctype html><html><head><meta charset="utf-8"><title>${esc(title)}</title>` +
    `<script src="/__config.js"></script><script src="/lib/fixture.js"></script>${head}</head><body>${body}</body></html>`;
}

function readBody(req, limit = 4 * 1024 * 1024, raw = false) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    let size = 0;
    req.on('data', (c) => {
      size += c.length;
      if (size > limit) { reject(new Error('body too large')); req.destroy(); return; }
      chunks.push(c);
    });
    req.on('end', () => resolve(raw ? Buffer.concat(chunks) : Buffer.concat(chunks).toString('utf8')));
    req.on('error', reject);
  });
}

// ---------- PNG generation (favicons) ----------
const CRC_TABLE = (() => {
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n++) { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; t[n] = c >>> 0; }
  return t;
})();
function crc32(buf) { let c = 0xffffffff; for (const b of buf) c = CRC_TABLE[(c ^ b) & 0xff] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; }
function pngChunk(type, data) {
  const len = Buffer.alloc(4); len.writeUInt32BE(data.length);
  const td = Buffer.concat([Buffer.from(type, 'ascii'), data]);
  const crc = Buffer.alloc(4); crc.writeUInt32BE(crc32(td));
  return Buffer.concat([len, td, crc]);
}
function solidPNG(w, h, rgb) {
  const [r, g, b] = [1, 3, 5].map((i) => parseInt(rgb.slice(i, i + 2), 16));
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(w, 0); ihdr.writeUInt32BE(h, 4); ihdr[8] = 8; ihdr[9] = 2; ihdr[10] = 0; ihdr[11] = 0; ihdr[12] = 0;
  const raw = Buffer.alloc((w * 3 + 1) * h);
  for (let y = 0; y < h; y++) { const o = y * (w * 3 + 1); raw[o] = 0; for (let x = 0; x < w; x++) { raw[o + 1 + x * 3] = r; raw[o + 2 + x * 3] = g; raw[o + 3 + x * 3] = b; } }
  return Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), pngChunk('IHDR', ihdr), pngChunk('IDAT', zlib.deflateSync(raw)), pngChunk('IEND', Buffer.alloc(0))]);
}

function tinyPDF(text, title) {
  const objs = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 144] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>',
    null,
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
  ];
  if (title) objs.push(`<< /Title (${title.replace(/[()\\]/g, '')}) >>`);
  const stream = `BT /F1 18 Tf 20 70 Td (${text.replace(/[()\\]/g, '')}) Tj ET`;
  objs[3] = `<< /Length ${stream.length} >>\nstream\n${stream}\nendstream`;
  let out = '%PDF-1.4\n';
  const offsets = [];
  objs.forEach((o, i) => { offsets.push(out.length); out += `${i + 1} 0 obj\n${o}\nendobj\n`; });
  const xref = out.length;
  out += `xref\n0 ${objs.length + 1}\n0000000000 65535 f \n` + offsets.map((o) => String(o).padStart(10, '0') + ' 00000 n \n').join('');
  out += `trailer\n<< /Size ${objs.length + 1} /Root 1 0 R${title ? ` /Info ${objs.length} 0 R` : ''} >>\nstartxref\n${xref}\n%%EOF\n`;
  return Buffer.from(out, 'latin1');
}

function deterministicBytes(size, seed = 7) {
  const buf = Buffer.alloc(size);
  let x = seed;
  for (let i = 0; i < size; i++) { x = (x * 1103515245 + 12345) & 0x7fffffff; buf[i] = 32 + (x % 95); }
  return buf;
}

// ---------- static files ----------
// Every fixture file is read into memory once, at start (2 MB), and served from there: a busy Mac's disk queue (a
// host swapping) held fixture reads 10–37 s while the server itself answered at once, and the pages waiting on them
// timed out. Nothing writes into the fixture folder during a run; a file that wasn't there at start is read from disk
// as before.
const preloaded = new Map();   // absolute path → Buffer
const preloadedDirs = new Set();
function preload(dir) {
  let entries;
  try { entries = fs.readdirSync(dir, {withFileTypes: true}); } catch { return; }
  preloadedDirs.add(dir);
  for (const e of entries) {
    const full = path.join(dir, e.name);
    let st;
    try { st = fs.statSync(full); } catch { continue; }
    if (st.isDirectory()) preload(full);
    else if (st.isFile()) { try { preloaded.set(full, fs.readFileSync(full)); } catch {} }
  }
}
for (const r of roots) preload(r);

/// Where `rel` is: under the public root, else under the private one when it has it there.
function fixtureLocation(rel) {
  const file = path.normalize(path.join(root, rel));
  if (!file.startsWith(root)) return null;
  if (preloaded.has(file) || preloadedDirs.has(file) || preloadedDirs.has(file.replace(/\/$/, '')) || fs.existsSync(file)) return file;
  for (const extra of roots.slice(1)) {
    const alt = path.normalize(path.join(extra, rel));
    if (!alt.startsWith(extra)) continue;
    if (preloaded.has(alt) || preloadedDirs.has(alt) || preloadedDirs.has(alt.replace(/\/$/, '')) || fs.existsSync(alt)) return alt;
  }
  return file;
}

/// The fixture file at `file` (absolute, inside the root): read from disk only when it wasn't there at start.
function fixtureFile(file) {
  return preloaded.get(file) ?? fs.readFileSync(file);
}

function serveStatic(req, res, pathname, cacheControl = 'no-store') {
  let rel = decodeURIComponent(pathname);
  if (rel.includes('\0')) return send(res, 400, 'bad path');
  let file = fixtureLocation(rel);
  if (!file) return send(res, 403, 'forbidden');
  if (preloadedDirs.has(file) || preloadedDirs.has(file.replace(/\/$/, ''))) {
    if (!pathname.endsWith('/')) return send(res, 301, '', {Location: pathname + '/'});
    file = path.join(file, 'index.html');
  }
  const kept = preloaded.get(file);
  if (kept) return serveBuffer(req, res, file, kept, cacheControl);
  let st;
  try { st = fs.statSync(file); } catch { return notFound(res, pathname); }
  if (st.isDirectory()) {
    if (!pathname.endsWith('/')) return send(res, 301, '', {Location: pathname + '/'});
    file = path.join(file, 'index.html');
    try { st = fs.statSync(file); } catch { return notFound(res, pathname); }
  }
  const type = MIME[path.extname(file).toLowerCase()] || 'application/octet-stream';
  const headers = {'Content-Type': type, 'Cache-Control': cacheControl, 'Accept-Ranges': 'bytes'};
  const range = req.headers.range && /^bytes=(\d*)-(\d*)$/.exec(req.headers.range);
  if (range) {
    let start = range[1] === '' ? st.size - Number(range[2]) : Number(range[1]);
    let end = range[1] !== '' && range[2] !== '' ? Number(range[2]) : st.size - 1;
    if (start < 0) start = 0;
    end = Math.min(end, st.size - 1);
    if (start > end || start >= st.size) {
      res.writeHead(416, {'Content-Range': `bytes */${st.size}`}); return res.end();
    }
    res.writeHead(206, {...headers, 'Content-Range': `bytes ${start}-${end}/${st.size}`, 'Content-Length': end - start + 1});
    if (req.method === 'HEAD') return res.end();
    return fs.createReadStream(file, {start, end}).pipe(res);
  }
  res.writeHead(200, {...headers, 'Content-Length': st.size});
  if (req.method === 'HEAD') return res.end();
  fs.createReadStream(file).pipe(res);
}

/// A preloaded file, with the headers and byte ranges `serveStatic` gives one read from disk.
function serveBuffer(req, res, file, data, cacheControl) {
  const type = MIME[path.extname(file).toLowerCase()] || 'application/octet-stream';
  const headers = {'Content-Type': type, 'Cache-Control': cacheControl, 'Accept-Ranges': 'bytes'};
  const range = req.headers.range && /^bytes=(\d*)-(\d*)$/.exec(req.headers.range);
  if (range) {
    let start = range[1] === '' ? data.length - Number(range[2]) : Number(range[1]);
    let end = range[1] !== '' && range[2] !== '' ? Number(range[2]) : data.length - 1;
    if (start < 0) start = 0;
    end = Math.min(end, data.length - 1);
    if (start > end || start >= data.length) {
      res.writeHead(416, {'Content-Range': `bytes */${data.length}`}); return res.end();
    }
    res.writeHead(206, {...headers, 'Content-Range': `bytes ${start}-${end}/${data.length}`, 'Content-Length': end - start + 1});
    return res.end(req.method === 'HEAD' ? undefined : data.subarray(start, end + 1));
  }
  res.writeHead(200, {...headers, 'Content-Length': data.length});
  res.end(req.method === 'HEAD' ? undefined : data);
}

function notFound(res, pathname) {
  sendHTML(res, 404, page('404 Not Found', `<h1>404</h1><p>${esc(pathname)} not found</p>`));
}

// ---------- mock Dew backend (/mock-api, /mock-files; scripts/mock-dew) ----------
const dewMock = createDewMock({send, sendJSON, sendHTML, readBody, log, origin: () => origin});

// ---------- FedCM identity provider (/fedcm/…; engine/fedcm-rp.html is its relying party) ----------
const fedcmMode = {error: false, loginDelay: 300, approved: false};

function fedcmCookies(req) {
  return Object.fromEntries((req.headers.cookie || '').split(/;\s*/).filter(Boolean).map((c) => { const i = c.indexOf('='); return [c.slice(0, i), c.slice(i + 1)]; }));
}

async function fedcmRoute(req, res, p, q) {
  const self = `http://${req.headers.host}`;
  const json = (body, headers = {}) => sendJSON(res, 200, body, headers);
  // Secure is allowed on http://localhost; FedCM's own fetches send only SameSite=None cookies.
  const cookie = (name, value, maxAge) => `${name}=${value}; Path=/; Max-Age=${maxAge}; SameSite=None; Secure`;
  if (p === '/.well-known/web-identity') return json({provider_urls: [`${self}/fedcm/config.json`]});
  if (p === '/fedcm/__mode') {
    if (q.has('error')) fedcmMode.error = q.get('error') === '1';
    if (q.has('loginDelay')) fedcmMode.loginDelay = clampInt(q.get('loginDelay'), 300, 0, 60000);
    if (q.get('reset') === '1') { fedcmMode.approved = false; reports.delete('fedcm.login'); }
    return json(fedcmMode);
  }
  if (p === '/fedcm/config.json') {
    return json({accounts_endpoint: '/fedcm/accounts', client_metadata_endpoint: '/fedcm/client_metadata',
                 id_assertion_endpoint: '/fedcm/assertion', login_url: '/fedcm/login',
                 branding: {background_color: '#1a73e8', color: '#ffffff', name: 'Fixture IdP'}});
  }
  if (p === '/fedcm/accounts') {
    const c = fedcmCookies(req);
    if (c.dew_idp !== '1') return json({accounts: []});
    return json({accounts: [{id: 'fixture-1', name: 'Fixture Person', given_name: 'Fixture', email: 'fixture.person@example.com',
                             approved_clients: fedcmMode.approved ? ['dew-rp'] : []}]});
  }
  if (p === '/fedcm/client_metadata') {
    return json({privacy_policy_url: `${origin}/fedcm/privacy`, terms_of_service_url: `${origin}/fedcm/terms`});
  }
  if (p === '/fedcm/privacy' || p === '/fedcm/terms') return sendHTML(res, 200, page(p.slice(7), `<h1>${p.slice(7)}</h1><script>F.ready();</script>`));
  if (p === '/fedcm/details') return sendHTML(res, 200, page('More details', '<h1>More details</h1><script>F.ready();</script>'));
  if (p === '/fedcm/assertion' && req.method === 'POST') {
    await readBody(req);
    const cors = {'Access-Control-Allow-Origin': req.headers.origin || origin, 'Access-Control-Allow-Credentials': 'true'};
    if (fedcmMode.error) return json({error: {code: 'invalid_request', url: `${self}/fedcm/details`}}, cors);
    fedcmMode.approved = true;
    return json({token: 'fixture-token'}, cors);
  }
  if (p === '/fedcm/signin') {
    if (req.method === 'POST') await readBody(req);
    const headers = {'Set-Cookie': cookie('dew_idp', '1', 86400), 'Set-Login': 'logged-in'};
    return req.method === 'POST' ? json({ok: true}, headers)
      : sendHTML(res, 200, page('Signed in', '<p>Signed in to the fixture IdP.</p><script>F.ready();</script>'), headers);
  }
  if (p === '/fedcm/logout' || p === '/fedcm/forget') {
    const headers = {'Set-Cookie': cookie('dew_idp', '', 0)};
    if (p === '/fedcm/logout') { headers['Set-Login'] = 'logged-out'; fedcmMode.approved = false; }
    return sendHTML(res, 200, page('Signed out', '<p>Signed out of the fixture IdP.</p><script>F.ready();</script>'), headers);
  }
  if (p === '/fedcm/login') {
    return sendHTML(res, 200, page('Fixture IdP sign-in', `<h1>Fixture IdP</h1><p id="s">Signing in as Fixture Person.</p>
<button id="go">Sign in now</button>
<script>
let started = false;
async function done() {
  if (started) return; started = true;
  await fetch('/fedcm/signin', {method: 'POST', credentials: 'include'});
  try { await navigator.login.setStatus('logged-in'); } catch (e) {}
  // Sent and answered before the pop-up closes itself (IdentityProvider.close() ends the page).
  await fetch('/__report?key=fedcm.login', {method: 'POST', body: JSON.stringify(typeof IdentityProvider)});
  if (typeof IdentityProvider !== 'undefined') IdentityProvider.close();
}
document.getElementById('go').onclick = done;
setTimeout(done, ${fedcmMode.loginDelay});
F.ready();
</script>`));
  }
  return false;
}

// One-shot behavior of the next request for a pathname (/__next): {delay: ms} or {fail: true}.
const nextRequest = new Map();

// ---------- dynamic routes ----------
async function route(req, res, url, isAlt) {
  const p = url.pathname;
  const q = url.searchParams;
  if (p === '/__next') {
    const next = {delay: clampInt(q.get('delay'), 0, 0, 60000), fail: q.get('fail') === '1', count: clampInt(q.get('count'), 1, 1, 100)};
    if (next.delay || next.fail) nextRequest.set(q.get('path') || '', next);
    else nextRequest.delete(q.get('path') || '');
    return sendJSON(res, 200, {ok: true});
  }
  const next = nextRequest.get(p);
  if (next) {
    if (--next.count <= 0) nextRequest.delete(p);
    if (next.delay) await sleep(next.delay);
    if (next.fail) return res.destroy();
  }
  if (!isAlt && (p.startsWith('/mock-api/') || p.startsWith('/mock-files/'))) return dewMock(req, res, url);

  if (p === '/__config.js') {
    const cfg = {origin, altOrigin, refusedOrigin, comebackOrigin, invalidHostURL: 'http://dew-e2e-does-not-exist.invalid/', badCertOrigin,
                 certificateAskingOrigin, startingOrigin, servedFrom: isAlt ? 'alt' : 'primary'};
    return send(res, 200, `window.FIXTURE = ${JSON.stringify(cfg)};\n`, {'Content-Type': 'text/javascript; charset=utf-8'});
  }
  if (p === '/__health') return send(res, 200, 'ok', {'Content-Type': 'text/plain'});
  if (p === '/gate') {
    const key = q.get('key') || '';
    const answer = (r) => send(r, 200, ';', {'Content-Type': 'text/javascript; charset=utf-8', 'Cache-Control': 'no-store'});
    const held = gates.get(key);
    if (!held) return answer(res);
    held.push(res);
    res.on('close', () => { const i = held.indexOf(res); if (i >= 0) held.splice(i, 1); });
    return;
  }
  if (p === '/__gate') {
    const key = q.get('key') || '';
    if (q.get('state') === 'closed') { if (!gates.has(key)) gates.set(key, []); }
    else if (q.get('state') === 'open') {
      const held = gates.get(key) || [];
      gates.delete(key);
      for (const r of held) if (!r.destroyed) send(r, 200, ';', {'Content-Type': 'text/javascript; charset=utf-8', 'Cache-Control': 'no-store'});
    }
    return sendJSON(res, 200, {key, closed: gates.has(key), held: gates.get(key)?.length ?? 0});
  }
  if (p === '/__starting') {
    const ms = clampInt(q.get('ms'), 0, 0, 120000);
    startingUntil = ms ? Date.now() + ms : 0;
    startingRefused = 0;
    return sendJSON(res, 200, {refusing: !!ms, ms, origin: startingOrigin});
  }
  if (p === '/__startingCount') return sendJSON(res, 200, {refused: startingRefused, refusing: Date.now() < startingUntil});
  if (p === '/__comeback') {
    if (q.get('state') === 'up' && !comeback) {
      const server = http.createServer(handler(true));
      await listen(server, comebackPort);
      comeback = server;
    } else if (q.get('state') === 'down' && comeback) {
      const server = comeback;
      comeback = null;
      server.closeAllConnections?.();
      await new Promise((r) => server.close(r));
    }
    return sendJSON(res, 200, {up: !!comeback, origin: comebackOrigin});
  }
  if (p === '/__report') {
    const key = q.get('key') || '';
    if (req.method === 'OPTIONS') return send(res, 204, '', {'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Methods': 'GET,POST,DELETE', 'Access-Control-Allow-Headers': '*'});
    if (req.method === 'POST' || req.method === 'PUT') {
      const body = await readBody(req);
      let value = body;
      try { value = JSON.parse(body); } catch {}
      const prev = reports.get(key);
      reports.set(key, {value, time: Date.now(), count: (prev?.count || 0) + 1});
      return sendJSON(res, 200, {ok: true});
    }
    if (req.method === 'DELETE') { reports.delete(key); return sendJSON(res, 200, {ok: true}); }
    const r = reports.get(key);
    return r ? sendJSON(res, 200, r) : sendJSON(res, 404, {error: 'no report', key});
  }
  if (p === '/__reports') {
    if (req.method === 'DELETE') { reports.clear(); return sendJSON(res, 200, {ok: true}); }
    return sendJSON(res, 200, Object.fromEntries(reports));
  }
  if (p === '/__hits') {
    if (req.method === 'DELETE') { hits.clear(); requestLog.clear(); return sendJSON(res, 200, {ok: true}); }
    const hp = q.get('path');
    return hp ? sendJSON(res, 200, {path: hp, count: hits.get(hp) || 0}) : sendJSON(res, 200, Object.fromEntries(hits));
  }
  if (p === '/__requests') return sendJSON(res, 200, requestLog.get(q.get('path') || '') || []);

  if (p === '/api/token') {
    await sleep(clampInt(q.get('delay'), 0, 0, 30000));
    return sendJSON(res, 200, {token: 'tok-' + Math.random().toString(36).slice(2, 10), state: q.get('state') || null});
  }
  if (p === '/api/delay') {
    const ms = clampInt(q.get('ms'), 500, 0, 120000);
    await sleep(ms);
    return sendJSON(res, 200, {delayed: ms});
  }
  if (p === '/slow') {
    const ms = clampInt(q.get('ms'), 3000, 0, 300000);
    await sleep(ms);
    return sendHTML(res, 200, page(q.get('title') || `Slow ${ms}ms`, `<h1>Slow page</h1><p>Delivered after ${ms} ms.</p><script>F.report('delivered', ${ms}); F.ready();</script>`));
  }
  // A page that moves on by itself once loaded (a script, no click), to `to`.
  if (p === '/back/moves') {
    const js = JSON.stringify(q.get('to') || '/nav/b.html');
    return sendHTML(res, 200, page('Welcome', `<h1>Welcome</h1><p>Taking you to the article.</p><script>F.ready();setTimeout(() => { location.href = ${js}; }, 300);</script>`));
  }
  if (p === '/slow-body') {
    const ms = clampInt(q.get('ms'), 3000, 0, 300000);
    const chunks = clampInt(q.get('chunks'), 10, 1, 1000);
    res.writeHead(200, {'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store'});
    res.write(`<!doctype html><html><head><meta charset="utf-8"><title>Streaming</title><script src="/__config.js"></script><script src="/lib/fixture.js"></script></head><body><h1>Streaming body</h1>` + ' '.repeat(2048));
    for (let i = 0; i < chunks; i++) {
      await sleep(ms / chunks);
      if (res.destroyed) return;
      res.write(`<p>chunk ${i + 1}/${chunks}</p>\n`);
    }
    res.end(`<script>F.report('chunks', ${chunks}); F.ready();</script></body></html>`);
    return;
  }
  if (p === '/hang') {
    hanging.add(res);
    res.on('close', () => hanging.delete(res));
    return;
  }
  let m;
  if ((m = /^\/status\/(\d{3})$/.exec(p))) {
    const code = Number(m[1]);
    return sendHTML(res, code, page(`Status ${code}`, `<h1>HTTP ${code}</h1><script>F.report('status', ${code}); F.ready();</script>`));
  }
  if (p === '/redirect' || p === '/login/redirect') {
    const to = q.get('to') || '/nav/a.html';
    return send(res, clampInt(q.get('code'), 302, 300, 308), '', {Location: to});
  }
  if (p === '/redirect-loop') {
    const n = clampInt(q.get('n'), 0, 0, 1e9);
    return send(res, 302, '', {Location: `/redirect-loop?n=${n + 1}`});
  }
  if (p === '/download/attachment') {
    const name = (q.get('name') || 'download.txt').replace(/["\\\r\n]/g, '_');
    const size = clampInt(q.get('size'), 1024, 0, 512 * 1024 * 1024);
    const type = q.get('type') || MIME[path.extname(name).toLowerCase()] || 'application/octet-stream';
    const body = type === 'application/pdf' ? tinyPDF('Dew E2E ' + name) : deterministicBytes(size);
    return send(res, 200, body, {'Content-Type': type, 'Content-Disposition': `attachment; filename="${name}"`});
  }
  if (p === '/download/pdf') {
    const name = (q.get('name') || 'document.pdf').replace(/["\\\r\n]/g, '_');
    return send(res, 200, tinyPDF('Dew E2E PDF', q.get('title') || ''), {'Content-Type': 'application/pdf', 'Content-Disposition': `attachment; filename="${name}"`});
  }
  if (p === '/download/slow') {
    const name = (q.get('name') || 'large.bin').replace(/["\\\r\n]/g, '_');
    const size = clampInt(q.get('size'), 20 * 1024 * 1024, 1, 4 * 1024 * 1024 * 1024);
    const rate = clampInt(q.get('rate'), 2 * 1024 * 1024, 1024, 1024 * 1024 * 1024);
    res.writeHead(200, {'Content-Type': 'application/octet-stream', 'Content-Length': size, 'Content-Disposition': `attachment; filename="${name}"`, 'Cache-Control': 'no-store'});
    const tick = 50;
    const perTick = Math.max(1, Math.floor((rate * tick) / 1000));
    const chunk = deterministicBytes(Math.min(perTick, 1024 * 1024));
    let sent = 0;
    let closed = false;
    res.on('close', () => { closed = true; });
    while (sent < size && !closed) {
      let n = Math.min(perTick, size - sent);
      while (n > 0 && !closed) {
        const part = chunk.subarray(0, Math.min(n, chunk.length));
        if (!res.write(part)) await new Promise((r) => res.once('drain', r));
        n -= part.length; sent += part.length;
      }
      await sleep(tick);
    }
    if (!closed) res.end();
    return;
  }
  if (p === '/auth/basic') {
    const user = q.get('user') || 'dew', pass = q.get('pass') || 'os';
    const expected = 'Basic ' + Buffer.from(`${user}:${pass}`).toString('base64');
    if (req.headers.authorization !== expected) {
      return sendHTML(res, 401, page('Auth required', '<h1>401</h1><script>F.report("authorized", false); F.ready();</script>'), {'WWW-Authenticate': 'Basic realm="Dew E2E"'});
    }
    return sendHTML(res, 200, page('Authorized', `<h1>Welcome ${esc(user)}</h1><script>F.report("authorized", true); F.ready();</script>`));
  }
  if (p === '/.well-known/web-identity' || p.startsWith('/fedcm/')) {
    const handled = await fedcmRoute(req, res, p, q);
    if (handled !== false) return handled;
  }
  if (p === '/echo/headers') return sendJSON(res, 200, {method: req.method, url: req.url, headers: req.headers});
  if (p === '/ua-hints' || p === '/ua-hints/frame' || p === '/ua-hints/worker.js') return uaHintsRoute(req, res, p);
  if (p === '/ua-hints/workers' || p === '/ua-hints/sw.js' || p === '/ua-hints/shared.js') return uaWorkersRoute(req, res, p, q);
  if (p === '/cookie/set') {
    const name = (q.get('name') || 'e2e').replace(/[^A-Za-z0-9_-]/g, '');
    const value = (q.get('value') || '1').replace(/[^A-Za-z0-9_.-]/g, '');
    const maxAge = clampInt(q.get('maxAge'), 86400 * 30, 0, 86400 * 400);
    const set = {'Set-Cookie': `${name}=${value}; Max-Age=${maxAge}; Path=/; SameSite=Lax${q.get('httpOnly') === '1' ? '; HttpOnly' : ''}`};
    await sleep(clampInt(q.get('ms'), 0, 0, 30000));
    if (q.get('to')) return send(res, 302, '', {...set, Location: q.get('to')});
    return sendHTML(res, 200, page('Cookie set', `<p>Set ${esc(name)}=${esc(value)}</p><script>F.report('set', ${JSON.stringify({name, value})}); F.ready();</script>`), set);
  }
  if (p === '/cookie/get') {
    const cookies = Object.fromEntries((req.headers.cookie || '').split(/;\s*/).filter(Boolean).map((c) => { const i = c.indexOf('='); return [c.slice(0, i), c.slice(i + 1)]; }));
    return sendJSON(res, 200, cookies);
  }
  if (p === '/theme') {
    const meta = q.get('meta') ? hex(q.get('meta'), null) : null;
    const top = hex(q.get('top'), meta || '#ffffff');
    const bg = hex(q.get('bg'), '#ffffff');
    const title = q.get('title') || `Theme ${meta || 'none'}`;
    const head = meta ? `<meta name="theme-color" content="${meta}">` : '';
    return sendHTML(res, 200, page(title,
      `<div id="band" style="position:fixed;left:0;top:0;right:0;height:120px;background:${top}"></div>` +
      `<div style="margin-top:140px;font:16px system-ui;padding:16px">theme-color=${meta || 'none'} top=${top} bg=${bg}</div>` +
      `<script>F.report('meta', ${JSON.stringify(meta)}); F.report('top', ${JSON.stringify(top)}); F.ready();</script>`,
      head + `<style>html,body{margin:0;background:${bg}}</style>`));
  }
  if (p === '/favicon.svg') {
    // A drawn mark like a real site's, at the root as sites keep theirs (Dew Agent's site card draws only root icons).
    if (q.get('shape') === 'comment') {
      return send(res, 200, fixtureFile(fixtureLocation('dew-agent/agent-comment-icon.svg')), {'Content-Type': 'image/svg+xml'});
    }
    const c = hex(q.get('color'), '#6b4eff');
    return send(res, 200, `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16"><rect width="16" height="16" rx="3" fill="${c}"/></svg>`, {'Content-Type': 'image/svg+xml'});
  }
  if (p === '/favicon.png' || p === '/favicon.ico') {
    return send(res, 200, solidPNG(16, 16, hex(q.get('color'), '#6b4eff')), {'Content-Type': 'image/png'});
  }
  if (p === '/favicon/session.png') {
    if (!/(?:^|;\s*)favsession=1(?:;|$)/.test(req.headers.cookie || '')) return sendHTML(res, 403, page('Sign in', 'sign in first'));
    return send(res, 200, solidPNG(32, 32, hex(q.get('color'), '#16a34a')), {'Content-Type': 'image/png'});
  }
  if (p === '/favicon/page') {
    const color = hex(q.get('color'), '#7c3aed');
    const mode = q.get('mode') === 'session' ? 'session' : 'drawn';
    const icon = mode === 'session'
      ? `document.cookie = 'favsession=1; path=/'; link.href = '/favicon/session.png?color=${color.slice(1)}';`
      : `const c = document.createElement('canvas'); c.width = c.height = 32; const g = c.getContext('2d');` +
        ` g.fillStyle = '${color}'; g.fillRect(0, 0, 32, 32); link.href = c.toDataURL('image/png');`;
    return sendHTML(res, 200, page(`Favicon ${mode}`, `<p>favicon: ${mode}</p>` +
      `<script>const link = document.createElement('link'); link.rel = 'icon'; ${icon} document.head.appendChild(link);` +
      ` F.report('mode', '${mode}'); F.ready();</script>`));
  }
  if (p === '/bfcache') {
    const color = hex(q.get('color'), '#202024');
    const body = `<!doctype html><html><head><meta charset="utf-8"><title>Back-forward ${color}</title>` +
      `<style>html,body{margin:0;height:100%;background:${color}}</style></head><body>` +
      `<script>window.__shows=0;addEventListener('pageshow',e=>{window.__shows++;window.__persisted=e.persisted;});window.__ready=true;</script></body></html>`;
    const buf = Buffer.from(body);
    res.writeHead(200, {'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'private, max-age=0', 'Content-Length': buf.length});
    return res.end(buf);
  }
  if (p === '/tab') {
    const n = clampInt(q.get('n'), 0, 0, 1e9);
    const color = hex(q.get('color'), `hsl(${(n * 37) % 360} 70% 88%)`);
    return sendHTML(res, 200,
      `<!doctype html><html><head><meta charset="utf-8"><title>Tab ${n}</title><link rel="icon" href="/favicon.svg?color=${((n * 2654435761) >>> 8 & 0xffffff).toString(16).padStart(6, '0')}">` +
      `<style>html,body{margin:0;height:100%;background:${color};font:14px system-ui}</style></head>` +
      `<body><div style="padding:24px"><h1>Tab ${n}</h1><p id="n">${n}</p></div>` +
      `<script>window.__result={n:${n},visible:document.visibilityState};window.__ready=true;document.addEventListener('visibilitychange',()=>{window.__result.visible=document.visibilityState;window.__result.visChanges=(window.__result.visChanges||0)+1;});</script></body></html>`);
  }
  if (p === '/stress/dom') {
    const n = clampInt(q.get('n'), 5000, 1, 200000);
    const rows = [];
    for (let i = 0; i < n; i++) rows.push(`<div class="r"><span class="i">${i}</span><span class="t">Row ${i} lorem ipsum dolor sit amet</span><button>Action</button></div>`);
    return sendHTML(res, 200, page(`Heavy DOM ${n}`,
      `<h1>${n} rows</h1><div id="rows">${rows.join('')}</div><script>F.report('nodes', document.getElementsByTagName('*').length); F.report('rows', ${n}); F.ready();</script>`,
      '<style>.r{display:flex;gap:8px;padding:2px 8px;border-bottom:1px solid #eee;font:12px system-ui}</style>'));
  }
  if (p === '/stress/iframes') {
    const n = clampInt(q.get('n'), 20, 1, 500);
    const cross = q.get('cross') === '1';
    const frames = [];
    for (let i = 0; i < n; i++) {
      const o = cross && i % 2 === 1 ? altOrigin : '';
      frames.push(`<iframe src="${o}/stress/frame.html?i=${i}" width="160" height="90" loading="eager"></iframe>`);
    }
    return sendHTML(res, 200, page(`Iframes ${n}`,
      `<h1>${n} iframes${cross ? ' (cross-origin mix)' : ''}</h1><div id="frames">${frames.join('')}</div>` +
      `<script>(function(){let loaded=0;const t0=performance.now();document.querySelectorAll('iframe').forEach(f=>f.addEventListener('load',()=>{loaded++;F.report('loaded',loaded);if(loaded===${n}){F.report('allLoadedMs',Math.round(performance.now()-t0));F.report('done',true);}}));F.ready();})();</script>`));
  }
  return false;
}

function handler(isAlt) {
  return async (req, res) => {
    const t0 = Date.now();
    let url;
    try { url = new URL(req.url, 'http://x'); } catch { return send(res, 400, 'bad url'); }
    hits.set(url.pathname, (hits.get(url.pathname) || 0) + 1);
    const lst = requestLog.get(url.pathname) || [];
    lst.push({method: req.method, url: req.url, time: t0, alt: isAlt, headers: {ua: req.headers['user-agent'], chUA: req.headers['sec-ch-ua'], host: req.headers.host, referer: req.headers.referer, cookie: req.headers.cookie, purpose: req.headers['sec-purpose']}});
    if (lst.length > 50) lst.shift();
    requestLog.set(url.pathname, lst);
    res.on('finish', () => log(`${new Date(t0).toISOString()} ${isAlt ? 'alt ' : ''}${req.method} ${req.url} ${res.statusCode} ${Date.now() - t0}ms`));
    try {
      const handled = await route(req, res, url, isAlt);
      if (handled === false && url.pathname.startsWith('/cacheable/')) {
        serveStatic(req, res, url.pathname.slice('/cacheable'.length), 'private, max-age=0');
      } else if (handled === false) {
        if (url.searchParams.get('pip') === 'off') res.setHeader('Permissions-Policy', 'picture-in-picture=()');
        serveStatic(req, res, url.pathname);
      }
    } catch (e) {
      log(`error ${req.url}: ${e.stack || e}`);
      if (!res.headersSent) send(res, 500, 'internal error: ' + e.message);
      else res.destroy();
    }
  };
}

function listen(server, port) {
  return new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(port, host, () => resolve(server.address().port));
  });
}

async function reservedClosedPort() {
  const s = http.createServer();
  const port = await listen(s, 0);
  await new Promise((r) => s.close(r));
  return port;
}

const primary = http.createServer(handler(false));
const alt = http.createServer(handler(true));
for (const s of [primary, alt]) { s.keepAliveTimeout = 5000; s.headersTimeout = 60000; s.requestTimeout = 0; }

const port = await listen(primary, clampInt(args.port, 0, 0, 65535));
// The primary pages on the IPv6 loopback too (`http://[::1]:<port>`): an address with no name to look up, for a check
// that needs a host filter lists don't exempt (they exempt localhost and 127.0.0.1) and that WebKit reaches on macOS 15,
// where its network process finds no name under .localhost. Left out when the Mac has no IPv6 loopback.
const primary6 = http.createServer(handler(false));
primary6.keepAliveTimeout = 5000; primary6.headersTimeout = 60000; primary6.requestTimeout = 0;
await new Promise((resolve) => { primary6.once('error', resolve); primary6.listen(port, '::1', resolve); });
const altPort = await listen(alt, clampInt(args['alt-port'], 0, 0, 65535));
const refusedPort = await reservedClosedPort();
comebackPort = await reservedClosedPort();
const badCert = await startBadCertServer();
origin = `http://${host}:${port}`;
altOrigin = `http://${host}:${altPort}`;
refusedOrigin = `http://${host}:${refusedPort}`;
comebackOrigin = `http://${host}:${comebackPort}`;
badCertOrigin = badCert ? `https://localhost:${badCert.port}` : '';
certificateAskingOrigin = badCert?.askingPort ? `https://localhost:${badCert.askingPort}` : '';
const starting = badCert ? await startStartingServer(badCert.port) : null;
startingOrigin = starting ? `https://localhost:${starting.port}` : '';
const info = {ready: true, url: origin, altURL: altOrigin, refusedURL: refusedOrigin, badCertURL: badCertOrigin, port, altPort, root,
              pid: process.pid};
if (args['port-file']) fs.writeFileSync(args['port-file'], JSON.stringify(info) + '\n');
process.stdout.write(JSON.stringify(info) + '\n');

// The alt pages over TLS with a certificate no one trusts (self-signed, for localhost and 127.0.0.1, made now with
// openssl): a certificate error that needs no internet. On 127.0.0.1 and ::1 alike (localhost may be either), never
// beyond this Mac. Null when openssl or the listen fails.
async function startBadCertServer() {
  try {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'dew-fixture-cert-'));
    const conf = path.join(dir, 'cert.cnf'), key = path.join(dir, 'key.pem'), cert = path.join(dir, 'cert.pem');
    fs.writeFileSync(conf, [
      '[req]', 'distinguished_name = dn', 'x509_extensions = ext', 'prompt = no',
      '[dn]', 'CN = localhost',
      '[ext]', 'subjectAltName = DNS:localhost, IP:127.0.0.1, IP:::1', 'basicConstraints = CA:FALSE',
      'keyUsage = digitalSignature, keyEncipherment', 'extendedKeyUsage = serverAuth', '',
    ].join('\n'));
    execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '2', '-config', conf,
                             '-keyout', key, '-out', cert], {stdio: 'ignore'});
    const options = {key: fs.readFileSync(key), cert: fs.readFileSync(cert)};
    fs.rmSync(dir, {recursive: true, force: true});
    const v4 = https.createServer(options, handler(true));
    const port = await listen(v4, 0);
    const servers = [v4];
    try {
      const v6 = https.createServer(options, handler(true));
      await new Promise((resolve, reject) => { v6.once('error', reject); v6.listen(port, '::1', resolve); });
      servers.push(v6);
    } catch (e) { log(`bad-certificate server: no ::1 (${e.message})`); }
    // The same pages from a server that asks for a client certificate too; the authority it names is its own certificate.
    const asking = https.createServer({...options, ca: [options.cert], requestCert: true, rejectUnauthorized: false, keepAliveTimeout: 60000}, handler(true));
    const askingPort = await listen(asking, 0);
    servers.push(asking);
    return {port, askingPort, servers};
  } catch (e) {
    log(`bad-certificate server not started: ${e.message}`);
    return null;
  }
}

// A TLS server still starting, in front of the bad-certificate one: while /__starting runs, each connection's first
// bytes (its ClientHello) get a fatal protocol_version alert and the connection ends; after it, connections pass through
// to the bad-certificate server unchanged. On 127.0.0.1 and ::1, as that one.
async function startStartingServer(backendPort) {
  const accept = (socket) => {
    socket.on('error', () => {});
    if (Date.now() < startingUntil) {
      socket.once('data', () => {
        startingRefused++;
        socket.end(Buffer.from([0x15, 0x03, 0x03, 0x00, 0x02, 0x02, 0x46]));
      });
      return;
    }
    const upstream = net.connect(backendPort, '127.0.0.1');
    upstream.on('error', () => socket.destroy());
    socket.pipe(upstream).pipe(socket);
  };
  try {
    const v4 = net.createServer(accept);
    const port = await new Promise((resolve, reject) => { v4.once('error', reject); v4.listen(0, '127.0.0.1', () => resolve(v4.address().port)); });
    const servers = [v4];
    try {
      const v6 = net.createServer(accept);
      await new Promise((resolve, reject) => { v6.once('error', reject); v6.listen(port, '::1', resolve); });
      servers.push(v6);
    } catch (e) { log(`starting server: no ::1 (${e.message})`); }
    return {port, servers};
  } catch (e) {
    log(`starting server not started: ${e.message}`);
    return null;
  }
}

function shutdown() {
  for (const s of starting?.servers ?? []) s.close();
  for (const r of hanging) r.destroy();
  for (const s of badCert?.servers ?? []) { s.closeAllConnections?.(); s.close(); }
  comeback?.closeAllConnections?.();
  comeback?.close();
  primary.close(); alt.close();
  primary.closeAllConnections?.(); alt.closeAllConnections?.();
  setTimeout(() => process.exit(0), 200).unref();
}
process.on('SIGTERM', shutdown);
process.on('SIGINT', shutdown);
if (args['parent-pid']) {
  const ppid = Number(args['parent-pid']);
  setInterval(() => { try { process.kill(ppid, 0); } catch { shutdown(); } }, 1000).unref();
}
