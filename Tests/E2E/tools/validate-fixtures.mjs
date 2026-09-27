#!/usr/bin/env node
// Validates the E2E fixtures against a stock Chromium (headless Chrome 154 by default, same major as CEF 154),
// independently of Dew. Proves each fixture page works and reports into window.__result as documented,
// so a failing Dew E2E test points at the app/engine, not at the fixture.
//
// Usage: node Tests/E2E/tools/validate-fixtures.mjs [--only name,name] [--headed] [--json out.json] [--chrome <bin>]
// Needs no GUI (headless) and no permissions. Media uses Chromium's fake devices + fake UI.
import path from 'node:path';
import fs from 'node:fs';
import os from 'node:os';
import {fileURLToPath} from 'node:url';
import {launchChrome, openPage, pageAPI, startFixtureServer} from './cdp.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const repo = path.resolve(here, '..', '..', '..');
const argv = process.argv.slice(2);
const opt = (name) => { const i = argv.indexOf('--' + name); return i >= 0 ? (argv[i + 1] && !argv[i + 1].startsWith('--') ? argv[i + 1] : true) : undefined; };
const only = opt('only') ? String(opt('only')).split(',') : null;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const fx = await startFixtureServer(repo);
const U = fx.url;
const downloadDir = fs.mkdtempSync(path.join(os.tmpdir(), 'dew-e2e-dl-'));
const chrome = await launchChrome({
  headless: !opt('headed'),
  binary: typeof opt('chrome') === 'string' ? opt('chrome') : undefined,
  args: ['--use-fake-device-for-media-stream', '--use-fake-ui-for-media-stream', '--auto-accept-this-tab-capture',
    '--autoplay-policy=no-user-gesture-required', '--enable-features=DocumentPictureInPictureAPI'],
});
const cdp = chrome.cdp;
console.log(`# ${chrome.version.product} (${path.basename(chrome.binary)}) — fixtures at ${U}`);
await cdp.send('Target.setDiscoverTargets', {discover: true});
await cdp.send('Browser.setDownloadBehavior', {behavior: 'allowAndName', downloadPath: downloadDir, eventsEnabled: true});

const results = [];
async function check(name, fn, {info = false} = {}) {
  if (only && !only.some((o) => name.startsWith(o))) return;
  const t0 = Date.now();
  let status = 'pass', detail = null;
  try {
    const r = await fn();
    if (r === false) status = 'fail';
    else if (r && typeof r === 'object' && 'ok' in r) { status = r.ok ? 'pass' : 'fail'; detail = r.detail ?? r; }
    else detail = r ?? null;
  } catch (e) { status = 'fail'; detail = e.message; }
  if (status === 'fail' && info) status = 'info';
  results.push({name, status, ms: Date.now() - t0, detail});
  console.log(`${status.padEnd(4)} ${String(Date.now() - t0).padStart(6)}ms  ${name}${detail && status !== 'pass' ? '  ' + JSON.stringify(detail).slice(0, 300) : ''}`);
}

async function withPage(url, fn) {
  const page = await openPage(cdp, null);
  try { await page.goto(url); return await fn(page); } finally { await page.close().catch(() => {}); }
}

// ---------- server-only checks ----------
await check('server.config', async () => {
  const js = await (await fetch(U + '/__config.js')).text();
  return {ok: js.includes(fx.altURL) && js.includes(fx.refusedURL)};
});
await check('server.hits+reports', async () => {
  await fetch(U + '/__hits', {method: 'DELETE'});
  await fetch(U + '/tab?n=1'); await fetch(U + '/tab?n=2');
  const h = await (await fetch(U + '/__hits?path=/tab')).json();
  await fetch(U + '/__report?key=t', {method: 'POST', body: '{"v":1}'});
  const r = await (await fetch(U + '/__report?key=t')).json();
  return {ok: h.count === 2 && r.value.v === 1, detail: {h, r}};
});

// ---------- pages ----------
await check('canvas-webgl', () => withPage(U + '/media/canvas-webgl.html', async (p) => {
  const r = await p.waitFor('window.__result.pass !== undefined && window.__result', 10000);
  return {ok: r.pass === true, detail: {canvas2d: r.canvas2d.ok, webgl: r.webgl.ok, webgl2: r.webgl2.ok, renderer: r.webgl.renderer, webgpu: r.webgpu}};
}));

await check('webrtc.loopback(canvas)', () => withPage(U + '/media/webrtc.html', async (p) => {
  const r = await p.waitFor('window.__result.pass !== undefined && window.__result', 20000);
  return {ok: r.pass === true, detail: {stats: r.stats, frames: r.remoteFrames, echo: r.dataChannelEcho}};
}));

await check('gum.fake-devices', () => withPage(U + '/media/gum.html?auto=1', async (p) => {
  const r = await p.waitFor('window.__result.pass !== undefined && window.__result', 15000);
  return {ok: r.pass === true && r.tracks.length === 2, detail: {tracks: r.tracks?.map((t) => t.label), frames: r.videoFrames, audioPeak: r.audioPeak, err: r.gumError}};
}));

await check('webrtc.loopback(camera)', () => withPage(U + '/media/webrtc.html?source=camera', async (p) => {
  const r = await p.waitFor('window.__result.pass !== undefined && window.__result', 20000);
  return {ok: r.pass === true, detail: {bytes: r.stats?.bytesReceived, frames: r.remoteFrames}};
}));

await check('meet.join', () => withPage(U + '/media/meet.html', async (p) => {
  await p.click('#join');
  const r = await p.waitFor('window.__result.pass !== undefined && window.__result', 25000);
  return {ok: r.pass === true, detail: {stage: r.stage, processed: r.processedFrames, remote: r.remoteFrames, bytes: r.stats?.bytesReceived, mic: r.micPeak}};
}));

await check('gdm.share', () => withPage(U + '/media/gdm.html', async (p) => {
  await p.click('#share');
  const r = await p.waitFor('window.__result.pass !== undefined && window.__result', 15000);
  return {ok: r.pass === true, detail: {label: r.track?.label, surface: r.displaySurface, frames: r.frames, err: r.gdmError}};
}), {info: true});

await check('video.playing', () => withPage(U + '/media/video.html', async (p) => {
  const r = await p.waitFor('(window.__result.frames||0) > 10 && window.__result', 10000);
  return {ok: true, detail: {frames: r.frames, pipEnabled: r.pipEnabled}};
}));
await check('video.webm-vp9', () => withPage(U + '/media/video.html?src=webm', async (p) => {
  const r = await p.waitFor('(window.__result.frames||0) > 10 && window.__result', 10000);
  return {ok: true, detail: {frames: r.frames}};
}));
await check('codecs.h264-aac+vp9 (Google Chrome has proprietary codecs)', () => withPage(U + '/media/codecs.html', async (p) => {
  const r = await p.waitFor('window.__result.pass !== undefined && window.__result', 15000);
  return {ok: r.pass === true, detail: {canPlay: r.canPlayType, mp4: r.mp4Playback, webm: r.webmPlayback}};
}));
await check('video.mp4-h264', () => withPage(U + '/media/video.html?src=mp4', async (p) => {
  const r = await p.waitFor('(window.__result.frames||0) > 10 && window.__result', 10000);
  return {ok: true, detail: {frames: r.frames}};
}));
await check('video.pip', () => withPage(U + '/media/video.html', async (p) => {
  await p.waitFor('(window.__result.frames||0) > 5', 10000);
  await p.click('#pip');
  const r = await p.waitFor('window.__result.pipRequest && window.__result', 5000);
  return {ok: r.inPip === true, detail: {pipRequest: r.pipRequest, pipEnabled: r.pipEnabled}};
}), {info: true});

await check('docpip.open', () => withPage(U + '/media/docpip.html', async (p) => {
  await p.click('#open');
  const r = await p.waitFor('(window.__result.open || window.__result.openError) && window.__result', 8000);
  return {ok: r.open === true && r.playerInPip === true, detail: {apiAvailable: r.apiAvailable, err: r.openError, size: r.pipInnerSize}};
}), {info: true});

async function oauthFlow(button) {
  return withPage(U + '/popup/opener.html', async (p) => {
    const created = cdp.waitFor('Target.targetCreated', (t) => t.targetInfo.type === 'page' && t.targetInfo.openerId === p.targetId, 5000).catch(() => null);
    await p.click(button);
    const t = await created;
    const r = await p.waitFor('window.__result.pass !== undefined && window.__result', 12000);
    const prov = await (await fetch(U + '/__report?key=popup.provider.hasOpener')).json().catch(() => null);
    return {ok: r.pass === true && !!t, detail: {flow: r.flow, token: r.token, origin: r.tokenOrigin, closed: r.popupClosed, providerHadOpener: prov?.value, popupTarget: !!t}};
  });
}
await check('popup.oauth.sized', () => oauthFlow('#open-sized'));
await check('popup.oauth.async', () => oauthFlow('#open-async'));
await check('popup.oauth.unsized', () => oauthFlow('#open-unsized'));
await check('popup.oauth.empty-url', () => oauthFlow('#open-empty'));

await check('popup.links.window-open', () => withPage(U + '/popup/links.html', async (p) => {
  await p.click('#wopen');
  const r = await p.waitFor('window.__result["childHello.wopen"] && window.__result', 8000);
  return {ok: r['childHello.wopen'].hasOpener === true, detail: r['childHello.wopen']};
}));
async function childOpenerReport(via, timeout = 8000) {
  const until = Date.now() + timeout;
  while (Date.now() < until) {
    const rep = await (await fetch(U + '/__report?key=' + encodeURIComponent('popup.child.hasOpener.' + via))).json();
    if (rep.value !== undefined) return rep.value;
    await sleep(100);
  }
  throw new Error('child page never reported for via=' + via);
}
await check('popup.links.target-blank(implicit-noopener)', () => withPage(U + '/popup/links.html', async (p) => {
  await p.click('#blank');
  return {ok: (await childOpenerReport('blank')) === false};
}));
await check('popup.links.target-blank-rel-opener', () => withPage(U + '/popup/links.html', async (p) => {
  await p.click('#blank-opener');
  return {ok: (await childOpenerReport('blank-opener')) === true};
}));
await check('popup.links.noopener', () => withPage(U + '/popup/links.html', async (p) => {
  await p.click('#blank-noopener');
  return {ok: (await childOpenerReport('noopener')) === false};
}));
await check('popup.links.window-open-features', () => withPage(U + '/popup/links.html', async (p) => {
  await p.click('#wopen-features');
  return {ok: (await childOpenerReport('features')) === true};
}));

await check('dialogs', () => withPage(U + '/dialogs/', async (p) => {
  const seen = [];
  const off = cdp.on('Page.javascriptDialogOpening', (ev, sid) => {
    if (sid !== p.sessionId) return;
    seen.push({type: ev.type, message: ev.message, def: ev.defaultPrompt});
    cdp.send('Page.handleJavaScriptDialog', {accept: ev.type !== 'confirm' || seen.filter((s) => s.type === 'confirm').length === 1, promptText: 'typed by test'}, sid).catch(() => {});
  });
  await p.click('#alert'); await p.waitFor('window.__result.alertDone', 5000);
  await p.click('#confirm'); await p.waitFor('window.__result.confirmResult !== undefined', 5000);
  await p.click('#prompt'); await p.waitFor('window.__result.promptResult !== undefined', 5000);
  off();
  const r = await p.result();
  return {ok: r.alertDone && r.confirmResult === true && r.promptResult === 'typed by test' && seen.length === 3, detail: {seen, r: {c: r.confirmResult, p: r.promptResult}}};
}));

await check('downloads.attachment+pdf+attr', () => withPage(U + '/downloads/', async (p) => {
  const done = new Map();
  const begun = new Map();
  const off1 = cdp.on('Browser.downloadWillBegin', (e) => begun.set(e.guid, e.suggestedFilename));
  const off2 = cdp.on('Browser.downloadProgress', (e) => { if (e.state === 'completed') done.set(e.guid, e.receivedBytes); });
  for (const sel of ['#attachment', '#pdf', '#attr']) { await p.click(sel); await sleep(300); }
  const until = Date.now() + 10000;
  while (Date.now() < until && done.size < 3) await sleep(100);
  off1(); off2();
  const names = [...begun.values()].sort();
  return {ok: done.size === 3 && names.includes('e2e-attachment.txt') && names.includes('e2e-document.pdf') && names.includes('e2e-renamed.txt'), detail: {names, sizes: [...done.values()]}};
}));
await check('downloads.slow-progress', () => withPage(U + '/downloads/', async (p) => {
  const progress = [];
  let guid = null;
  const off1 = cdp.on('Browser.downloadWillBegin', (e) => { if (e.suggestedFilename === 'e2e-large.bin') guid = e.guid; });
  const off2 = cdp.on('Browser.downloadProgress', (e) => { if (e.guid === guid) progress.push({state: e.state, r: e.receivedBytes, t: e.totalBytes}); });
  await p.click('#slow');
  await sleep(2500);
  if (guid) await cdp.send('Browser.cancelDownload', {guid}).catch(() => {});
  await sleep(300);
  off1(); off2();
  const inProgress = progress.filter((x) => x.state === 'inProgress');
  const increasing = inProgress.length > 3 && inProgress[inProgress.length - 1].r > inProgress[0].r;
  return {ok: !!guid && increasing && inProgress[0].t === 20971520, detail: {events: progress.length, last: progress[progress.length - 1]}};
}));

await check('theme.meta', () => withPage(U + '/theme/red.html', async (p) => {
  const v = await p.eval(`document.querySelector('meta[name=theme-color]').content`);
  return {ok: v === '#ff0000'};
}));
await check('theme.dynamic', () => withPage(U + '/theme/dynamic.html', async (p) => {
  await p.waitFor('window.__result.changed', 3000);
  return {ok: (await p.eval(`document.querySelector('meta[name=theme-color]').content`)) === '#00ff00'};
}));

await check('focus.autofocus', () => withPage(U + '/focus/autofocus.html', async (p) => {
  await p.waitFor('window.__result.lateFocusAttempted', 3000);
  const r = await p.result();
  // Headless targets are not focused, so the autofocus attribute may not apply; the late programmatic focus must.
  return {ok: r.activeAfterLateFocus === 'search', detail: {atLoad: r.activeAtLoad, onload: r.activeAtOnload, late: r.activeAfterLateFocus}};
}));
await check('focus.editable', () => withPage(U + '/focus/editable.html', async (p) => {
  const out = {};
  for (const id of ['text', 'textarea', 'ce', 'button', 'plain']) {
    await p.click('#' + id); await sleep(100);
    out[id] = await p.eval('window.__result.pageThinksEditable');
  }
  return {ok: out.text === true && out.textarea === true && out.ce === true && out.button === false && out.plain === false, detail: out};
}));

await check('keys.consume', () => withPage(U + '/keys/', async (p) => {
  const key = async (k, code, keyCode, modifiers = 0) => {
    await p.send('Input.dispatchKeyEvent', {type: 'keyDown', key: k, code, windowsVirtualKeyCode: keyCode, modifiers, text: modifiers ? undefined : k});
    await p.send('Input.dispatchKeyEvent', {type: 'keyUp', key: k, code, windowsVirtualKeyCode: keyCode, modifiers});
  };
  await key('j', 'KeyJ', 74); await key('x', 'KeyX', 88); await key('k', 'KeyK', 75, 4 /* meta */);
  await sleep(200);
  const log = (await p.result()).keyLog.filter((e) => e.type === 'keydown');
  const byCombo = Object.fromEntries(log.map((e) => [e.combo, e.consumed]));
  return {ok: byCombo['j'] === true && byCombo['x'] === false && byCombo['meta+k'] === true, detail: byCombo};
}));

await check('errors.refused', async () => {
  const page = await openPage(cdp, null);
  try { const r = await page.goto(fx.refusedURL + '/', {waitReady: false}); return {ok: /CONNECTION_REFUSED/.test(r.errorText || ''), detail: r.errorText}; } finally { await page.close(); }
});
await check('errors.dns', async () => {
  const page = await openPage(cdp, null);
  try { const r = await page.goto('http://dew-e2e-does-not-exist.invalid/', {waitReady: false}); return {ok: /NAME_NOT_RESOLVED/.test(r.errorText || ''), detail: r.errorText}; } finally { await page.close(); }
});
await check('errors.404', () => withPage(U + '/status/404', async (p) => ({ok: (await p.result()).status === 404})));
await check('errors.redirect-loop', async () => {
  const page = await openPage(cdp, null);
  try { const r = await page.goto(U + '/redirect-loop', {waitReady: false}); return {ok: /TOO_MANY_REDIRECTS/.test(r.errorText || ''), detail: r.errorText}; } finally { await page.close(); }
});

await check('nav.title-favicon', () => withPage(U + '/nav/title-change.html', async (p) => {
  await p.waitFor('window.__result.faviconChanged', 4000);
  return {ok: (await p.eval('document.title')) === 'Title 5'};
}));
await check('nav.persist', () => withPage(U + '/nav/persist.html?mode=write&value=v42', async (p) => {
  await p.goto(U + '/nav/persist.html');
  const r = await p.result();
  return {ok: r.localStorage === 'v42' && r.cookie === 'v42', detail: r};
}));

await check('stress.dom', () => withPage(U + '/stress/dom.html?n=20000', async (p) => {
  const r = await p.result();
  return {ok: r.nodes > 80000, detail: {buildMs: r.buildMs, nodes: r.nodes}};
}));
await check('stress.iframes', () => withPage(U + '/stress/iframes?n=30&cross=1', async (p) => {
  const r = await p.waitFor('window.__result.done && window.__result', 15000);
  return {ok: r.loaded === 30, detail: {ms: r.allLoadedMs}};
}));
await check('stress.raf', () => withPage(U + '/stress/raf.html', async (p) => {
  const r = await p.waitFor('(window.__result.frames||0) >= 60 && window.__result', 10000);
  return {ok: r.fps > 20, detail: {fps: r.fps, p95: r.p95}};
}));
await check('perf.fcp', () => withPage(U + '/perf/fcp.html', async (p) => {
  const r = await p.waitFor('window.__result["first-contentful-paint"] && window.__result', 5000);
  return {ok: r['first-contentful-paint'].epoch > r.timeOrigin, detail: {fcpMs: Math.round(r['first-contentful-paint'].rel)}};
}));
await check('tab.page', () => withPage(U + '/tab?n=7', async (p) => ({ok: (await p.eval('document.title')) === 'Tab 7'})));

let extId = null;
await check('extension.content-script', async () => {
  const extPath = path.join(repo, 'Tests', 'Fixtures', 'extension', 'probe');
  extId = (await cdp.send('Extensions.loadUnpacked', {path: extPath})).id;
  await sleep(500);
  return withPage(U + '/extension/page.html', async (p) => {
    const r = await p.waitFor('window.__result.csRan && window.__result.csResponse && window.__result', 8000);
    return {ok: r.csRan === true && typeof r.csResponse.tabId === 'number' && typeof r.csResponse.windowId === 'number', detail: {extId, csResponse: r.csResponse}};
  });
});
// The SW round-trip (tabs.query + tabs.sendMessage + scripting.executeScript) works when the SW is attached, but
// headless Chrome has no focused window and some queries stall, so this is informational here (the SW guards with timeouts).
await check('extension.sw-probe', () => withPage(U + '/extension/page.html', async (p) => {
  await p.waitFor('window.__result.csRan', 5000);
  await p.click('#probe');
  const r = await p.waitFor('window.__result.probe && window.__result', 20000);
  return {ok: r.probe.all.length >= 1, detail: {tabs: r.probe.all.length, cur: r.probe.cur, sendToTab: r.probe.sendToTab, exec: r.probe.exec}};
}), {info: true});

// ---------- summary ----------
await chrome.close();
fx.stop();
fs.rmSync(downloadDir, {recursive: true, force: true});
const counts = results.reduce((a, r) => ((a[r.status] = (a[r.status] || 0) + 1), a), {});
console.log(`\n${results.length} checks: ${JSON.stringify(counts)}  (info = environment-limited in headless, not a fixture bug)`);
if (opt('json')) fs.writeFileSync(String(opt('json')), JSON.stringify({browser: chrome.version.product, date: new Date().toISOString(), results}, null, 1));
process.exit(counts.fail ? 1 : 0);
