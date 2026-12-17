// The webNavigation events of the tabs' subframes, as the worker gets them (a test reads them, `navEvents`).
let navEvents = [];
for (const name of ['onBeforeNavigate', 'onCommitted', 'onDOMContentLoaded', 'onCompleted']) {
  chrome.webNavigation[name].addListener((d) => {
    if (d.frameId > 0) navEvents.push({ event: name, tabId: d.tabId, frameId: d.frameId, parentFrameId: d.parentFrameId, url: d.url, documentId: d.documentId || null });
  });
}
// The frames the worker has been told of, by tab, as an ad blocker's frame tracking keeps them: a tab's new top document
// starts its list again, a frame's commit adds it. A frame's hello from a frame not on its tab's list is one the worker
// heard from before it was told of it (`frameCounts`; a test reads them).
const known = new Map();
let frameCounts = { known: 0, unknown: 0 };
chrome.webNavigation.onCommitted.addListener((d) => {
  if (d.frameId === 0) known.set(d.tabId, new Set([0]));
  else if (known.has(d.tabId)) known.get(d.tabId).add(d.frameId);
});
// Which engine's worker answers: Chromium has tab groups, WebKit's extension engine doesn't.
const engine = () => (chrome.tabs && typeof chrome.tabs.group === 'function') ? 'chromium' : 'webkit';
chrome.runtime.onMessage.addListener((m, sender, reply) => {
  const tab = sender.tab || {};
  if (m && 'ping' in m && sender.frameId > 0) {
    if (known.has(tab.id)) frameCounts[known.get(tab.id).has(sender.frameId) ? 'known' : 'unknown'] += 1;
    // A frame of the page said hello: what Chromium was told about it, for the page to read.
    chrome.storage.local.set({ lastFrame: { frameId: sender.frameId, url: sender.url, tabUrl: tab.url || null, documentId: sender.documentId || null } })
      .then(() => reply({ ok: true }));
    return true;
  }
  // The frames Chromium knows for the sender's tab (webNavigation, as an extension's own frame tracking sees them).
  if (m && m.frames) {
    chrome.webNavigation.getAllFrames({ tabId: tab.id }).then(
      (frames) => reply({ frames: (frames || []).map((f) => ({ frameId: f.frameId, parentFrameId: f.parentFrameId, url: f.url })) }),
      (e) => reply({ error: String(e && e.message || e) }));
    return true;
  }
  if (m && m.navEvents) { reply(navEvents.filter((e) => e.tabId === tab.id)); return true; }
  if (m && m.clearNav) { navEvents = []; reply(true); return true; }
  if (m && m.frameCounts) { reply(frameCounts); frameCounts = { known: 0, unknown: 0 }; return true; }
  if (m && m.lastFrame) { chrome.storage.local.get('lastFrame').then((r) => reply(r.lastFrame || null)); return true; }
  if (m && 'ping' in m) {
    chrome.storage.local.get('k').then((r) => reply({ pong: m.ping, engine: engine(), tabUrl: tab.url || null, tabId: tab.id || null,
      frameId: sender.frameId, url: sender.url || null, k: r.k === undefined ? null : r.k }));
    return true;
  }
  if (m && m.bgSet) { chrome.storage.local.set({ k: m.bgSet }).then(() => reply({ ok: true })); return true; }
  // `flood` writes as fast as the worker can, each `f` = its number; when the last one was made.
  if (m && m.flood) {
    (async () => { for (let i = 1; i <= m.flood; i++) await chrome.storage.local.set({ f: i }); return Date.now(); })()
      .then((at) => reply({ lastAt: at }), (e) => reply({ error: String(e) }));
    return true;
  }
  // A write every 2 ms for `ticks` ms, each `t` = 'i:when it was made' (ms since 1970): their times.
  if (m && m.ticks) {
    (async () => {
      const end = Date.now() + m.ticks, times = [];
      for (let i = 0; Date.now() < end; i++) {
        const at = Date.now();
        await chrome.storage.local.set({ t: i + ':' + at });
        times.push(at);
        await new Promise((r) => setTimeout(r, 2));
      }
      return times;
    })().then((times) => reply({ times }), (e) => reply({ error: String(e) }));
    return true;
  }
  // A change, waited for, then a message to the sender's top frame (`orderSet`: { v, pad }): which reaches it first.
  if (m && m.orderSet) {
    const { v, pad } = m.orderSet;
    chrome.storage.local.set({ ord: v, ordPad: 'x'.repeat(pad) })
      .then(() => chrome.tabs.sendMessage(tab.id, { ordered: v }, { frameId: 0 }))
      .then(() => reply({ ok: true }), (e) => reply({ error: String(e) }));
    return true;
  }
  // A value in an area (`areaSet`: { area, v }); the session area opened to content scripts first.
  if (m && m.areaSet) {
    const { area, v } = m.areaSet;
    const s = chrome.storage[area];
    (area === 'session' ? s.setAccessLevel({ accessLevel: 'TRUSTED_AND_UNTRUSTED_CONTEXTS' }) : Promise.resolve())
      .then(() => s.set({ k: v })).then(() => reply({ ok: true }), (e) => reply({ error: String(e) }));
    return true;
  }
  // A burst of storage changes, as a blocker writes its filter data (`burst`: [[count, strings in each], ...]), then
  // k = 'burst-done'.
  if (m && m.burst) {
    (async () => {
      let n = 0;
      // Each group written at once, without waiting for each write, as a blocker saves its lists.
      for (const [count, size] of m.burst) {
        const writes = [];
        for (let i = 0; i < count; i++, n++) {
          writes.push(chrome.storage.local.set({ ['b' + (n % 20)]: Array.from({ length: size }, (_, j) => '##.ad-' + n + '-' + j) }));
        }
        await Promise.all(writes);
      }
      await chrome.storage.local.set({ k: 'burst-done' });
      return n;
    })().then((n) => reply({ ok: true, changes: n }), (e) => reply({ error: String(e) }));
    return true;
  }
  // A big value (`bigSet` thousand short strings), as a blocker's filter data: what a storage change like that costs.
  if (m && m.bigSet) {
    const filters = Array.from({ length: m.bigSet * 1000 }, (_, i) => '##.ad-slot-' + i);
    chrome.storage.local.set({ k: filters }).then(() => reply({ ok: true }), (e) => reply({ error: String(e) }));
    return true;
  }
  // A message to the sender's tab (`pushLater`: { v, frameId }), answered at once: its own result goes to storage
  // (`pushResult`), for a document the tab has by then to read.
  if (m && m.pushLater) {
    const { v, frameId } = m.pushLater;
    chrome.storage.local.remove('pushResult').then(() => {
      reply({ ok: true });
      return chrome.tabs.sendMessage(tab.id, { fromBg: v, toFrame: v }, frameId === undefined ? {} : { frameId });
    }).then((answer) => chrome.storage.local.set({ pushResult: { answer: answer === undefined ? null : answer } }),
      (error) => chrome.storage.local.set({ pushResult: { error: String(error && error.message || error) } }));
    return true;
  }
  if (m && m.pushResult) { chrome.storage.local.get('pushResult').then((r) => reply(r.pushResult || null)); return true; }
  if (m && m.push) {
    chrome.tabs.sendMessage(tab.id, { fromBg: m.push }, { frameId: sender.frameId }).then(
      (answer) => reply({ answer }), (error) => reply({ error: String(error && error.message || error) }));
    return true;
  }
  // What the worker takes as the current tab: the current window's and the last-focused window's active tab.
  if (m && m.activeTabs) {
    const brief = (t) => (t ? { id: t.id, url: t.url || null, width: t.width, height: t.height } : null);
    Promise.all([chrome.tabs.query({ active: true, currentWindow: true }), chrome.tabs.query({ active: true, lastFocusedWindow: true }),
                 chrome.windows.getLastFocused({ populate: true })]).then(([current, lastFocused, w]) => reply({
      current: brief(current[0]), lastFocused: brief(lastFocused[0]), window: brief((w.tabs || []).find((t) => t.active)) }),
      (error) => reply({ error: String(error && error.message || error) }));
    return true;
  }
  // Who in the tab hears the worker's tab messages: a one-time message and a port, both with no frame id.
  // This message's own sender (its frame, address and tab's), for the frame to check.
  if (m && m.navState) { reply(navPorts); return false; }
  if (m && m.senderinfo) { reply({ frameId: sender.frameId, url: sender.url || null, tabUrl: tab.url || null }); return false; }
  if (m && m.whoami) {
    chrome.tabs.sendMessage(tab.id, { whoami: true }).then((answer) => reply({ answer }), (error) => reply({ error: String(error && error.message || error) }));
    return true;
  }
  if (m && m.whoconnect) {
    const port = chrome.tabs.connect(tab.id, { name: 'who' });
    const heard = [];
    port.onMessage.addListener((who) => heard.push(who));
    setTimeout(() => { port.disconnect(); reply({ heard }); }, 1500);
    return true;
  }
  if (m && m.pushAll) {
    // To every frame of the tab (no frame id): the top answers late, the others don't.
    chrome.tabs.sendMessage(tab.id, { fromBgLate: m.pushAll }).then(
      (answer) => reply({ answer }), (error) => reply({ error: String(error && error.message || error) }));
    return true;
  }
  if (m && m.connectAll) {
    // A port to every frame: the frame leaves at once, the top when told; the port ends only then.
    const port = chrome.tabs.connect(tab.id, { name: 'all' });
    let done = false;
    const end = (disconnected) => { if (!done) { done = true; reply({ disconnected }); } };
    port.onDisconnect.addListener(() => end(true));
    setTimeout(() => { try { port.postMessage('bye'); } catch (e) {} }, 500);
    setTimeout(() => end(false), 5000);
    return true;
  }
  if (m && m.execAll) {
    // In every frame: each counts its runs (twice in one frame would say 2).
    chrome.scripting.executeScript({ target: { tabId: tab.id, allFrames: true },
      func: (key) => (window[key] = (window[key] || 0) + 1), args: ['__bppRuns_' + m.execAll] }).then(
      (results) => reply({ results: results.map((r) => ({ frameId: r.frameId, result: r.result })) }),
      (error) => reply({ error: String(error && error.message || error) }));
    return true;
  }
  if (m && m.exec) {
    chrome.scripting.executeScript({ target: { tabId: tab.id }, func: () => document.title }).then(
      (results) => reply({ results }), (error) => reply({ error: String(error && error.message || error) }));
    return true;
  }
  if (m && m.css) {
    chrome.scripting.insertCSS({ target: { tabId: tab.id }, css: 'body { outline: 3px solid rgb(1, 2, 3) !important; }' }).then(
      () => reply({ ok: true }), (error) => reply({ error: String(error && error.message || error) }));
    return true;
  }
  if (m && m.cssCall) {
    // insertCSS or removeCSS on the sender's tab (its top frame, every frame, or its first subframe), then each frame's
    // colors of the elements named, read as soon as the call's promise resolved.
    const c = m.cssCall;
    (async () => {
      const target = { tabId: tab.id };
      if (c.frames === 'all') target.allFrames = true;
      if (c.frames === 'sub') {
        const frames = await chrome.webNavigation.getAllFrames({ tabId: tab.id });
        target.frameIds = frames.filter((f) => f.frameId !== 0).map((f) => f.frameId).slice(0, 1);
      }
      await (c.remove ? chrome.scripting.removeCSS : chrome.scripting.insertCSS)({ target, css: c.css, origin: c.origin || 'AUTHOR' });
      const read = await chrome.scripting.executeScript({ target: { tabId: tab.id, allFrames: true }, args: [c.ids || []],
        func: (ids) => ids.map((id) => { const el = document.getElementById(id); return el ? getComputedStyle(el).color : null; }) });
      return { ok: true, frames: read.map((r) => ({ top: r.frameId === 0, colors: r.result })) };
    })().then(reply, (error) => reply({ error: String(error && error.message || error) }));
    return true;
  }
  if (m && m.capture) {
    chrome.tabs.captureVisibleTab(tab.windowId, { format: 'png' }).then(
      (url) => reply({ prefix: url.slice(0, 22), length: url.length }), (error) => reply({ error: String(error && error.message || error) }));
    return true;
  }
  if (m && m.badge) {
    chrome.action.setBadgeText({ tabId: tab.id, text: String(m.badge) }).then(() => reply({ ok: true, tabId: tab.id }),
      (error) => reply({ error: String(error && error.message || error) }));
    return true;
  }
  if (m && m.tabCall) {
    // A tab call on the sender's tab (a stand-in: Dew does it to its WebKit page); its outcome is the answer.
    const id = tab.id;
    // Each call counted (a test's look at whether one came twice).
    chrome.storage.local.get('calls').then((r) => chrome.storage.local.set({ calls: (r.calls || []).concat([m.tabCall.call]) }));
    const calls = {
      navigate: () => chrome.tabs.update(id, { url: m.tabCall.url }),
      reload: () => chrome.tabs.reload(id),
      back: () => chrome.tabs.goBack(id),
      front: () => chrome.tabs.update(id, { active: true }),
      mute: () => chrome.tabs.update(id, { muted: true }),
      unmute: () => chrome.tabs.update(id, { muted: false }),
      duplicate: () => chrome.tabs.duplicate(id),
      discard: () => chrome.tabs.discard(id),
      remove: () => chrome.tabs.remove(id),
      get: () => chrome.tabs.get(id),
      // A script on the tab: its address, as the page has it.
      script: () => chrome.scripting.executeScript({ target: { tabId: id }, func: () => location.href })
        .then((r) => ({ id: null, url: r && r[0] ? String(r[0].result) : null })),
    };
    calls[m.tabCall.call]().then(
      (made) => reply({ ok: true, id: made ? made.id : null, url: made ? made.url : null, of: id,
                        muted: made && made.mutedInfo ? made.mutedInfo.muted : null, status: made ? made.status || null : null }),
      (error) => reply({ error: String(error && error.message || error) }));
    return true;
  }
  if (m && m.tabs) {
    chrome.tabs.query({}).then((tabs) => reply({ urls: tabs.map((t) => t.url) }));
    return true;
  }
});
// The 'nav' ports: each posts every 200 ms until it closes; how many it posted and whether it closed, by its turn.
const navPorts = [];
chrome.runtime.onConnect.addListener((port) => {
  if (port.name !== 'nav') return;
  const state = { ticks: 0, closed: false };
  navPorts.push(state);
  const timer = setInterval(() => { state.ticks += 1; try { port.postMessage({ tick: state.ticks, secret: 'for the extension frame only' }); } catch (e) {} }, 200);
  port.onDisconnect.addListener(() => { state.closed = true; clearInterval(timer); });
});
chrome.runtime.onConnect.addListener((port) => {
  // A port's sender as Chromium gives it (its tab, frame and address), for the page to check.
  if (port.name === 'senderinfo') {
    port.postMessage({ tabId: port.sender.tab ? port.sender.tab.id : null, frameId: port.sender.frameId, url: port.sender.url || null });
    return;
  }
  port.onMessage.addListener((m) => port.postMessage({ echo: m, name: port.name }));
});
