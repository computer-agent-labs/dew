// Service worker: records tab events, answers probes, reports to the E2E fixture server.
const log = [];
let fixtureOrigin = null;

function rec(e) {
  e.t = Date.now();
  log.push(e);
  if (log.length > 500) log.shift();
  chrome.storage.local.set({log: log});
  report('sw.log', log);
}

async function report(key, value) {
  if (!fixtureOrigin) {
    const s = await chrome.storage.local.get('fixtureOrigin');
    fixtureOrigin = s.fixtureOrigin || null;
  }
  if (!fixtureOrigin) return;
  try { await fetch(fixtureOrigin + '/__report?key=ext.' + key, {method: 'POST', body: JSON.stringify(value)}); } catch (e) {}
}

chrome.runtime.onInstalled.addListener(function (details) {
  chrome.contextMenus.create({id: 'dewprobe-report', title: 'DewProbe: report "%s"', contexts: ['selection']});
  chrome.contextMenus.create({id: 'dewprobe-page', title: 'DewProbe: report page', contexts: ['page', 'link']});
  rec({ev: 'onInstalled', reason: details.reason});
  // A first run that takes a moment, like Bitwarden's (it turns its inline menu on after awaiting its settings): a
  // reload of the extension in between loses it for good, onInstalled "install" never comes again.
  if (details.reason === 'install') {
    chrome.storage.local.remove('firstRun');
    setTimeout(function () { chrome.storage.local.set({firstRun: 'done'}); }, 1500);
  }
});

chrome.contextMenus.onClicked.addListener(function (info, tab) {
  const v = {menuItemId: info.menuItemId, selectionText: info.selectionText || null, linkUrl: info.linkUrl || null, pageUrl: info.pageUrl, tabId: tab && tab.id};
  chrome.storage.local.set({contextMenuClick: v});
  report('contextMenu', v);
  rec({ev: 'contextMenu', id: info.menuItemId});
});

// The inline menu's frame connects; like Bitwarden, the service worker answers on the port with the menu's position.
const menuPorts = {};  // tab id → the menu frame's port
const workerStarted = Date.now();  // new each time the worker starts (tests tell a stopped worker's restart)
// Every size Chrome reports for the windows the probe opened (`window-bounds`): what an extension sees of its window.
const windowBounds = [];
if (chrome.windows && chrome.windows.onBoundsChanged) {
  chrome.windows.onBoundsChanged.addListener(function (w) { windowBounds.push({id: w.id, width: w.width, height: w.height}); });
}
function positionMenu(port) {
  port.postMessage({tabId: port.sender && port.sender.tab ? port.sender.tab.id : null,
                    position: {top: '120px', left: '24px', width: '240px', height: '60px'}});
}
chrome.runtime.onConnect.addListener(function (port) {
  if (port.name !== 'dewprobe-menu') return;
  const tabId = port.sender && port.sender.tab ? port.sender.tab.id : null;
  menuPorts[tabId] = port;
  port.onDisconnect.addListener(function () { if (menuPorts[tabId] === port) delete menuPorts[tabId]; });
  positionMenu(port);
});

// A click on the action when it has no popup for the page (chrome.action.setPopup({tabId, popup: ''})): Dew runs it as
// Chrome's toolbar does (Chromium patch 0017).
chrome.action.onClicked.addListener(function (tab) {
  const v = {tabId: tab && tab.id, url: tab && tab.url, t: Date.now()};
  chrome.storage.local.set({actionClicked: v});
  report('actionClicked', v);
  rec({ev: 'actionClicked', tabId: v.tabId});
});

chrome.tabs.onCreated.addListener(function (t) { rec({ev: 'onCreated', id: t.id, windowId: t.windowId}); });
chrome.tabs.onUpdated.addListener(function (id, ch, t) { if (ch.status || ch.title) rec({ev: 'onUpdated', id: id, status: ch.status || null, title: ch.title || null, url: t.url}); });
chrome.tabs.onActivated.addListener(function (i) { rec({ev: 'onActivated', tabId: i.tabId, windowId: i.windowId}); });
chrome.tabs.onRemoved.addListener(function (id, info) { rec({ev: 'onRemoved', id: id, windowId: info.windowId}); });
chrome.windows.onFocusChanged.addListener(function (w) { rec({ev: 'windowFocus', windowId: w}); });

// Some queries (e.g. lastFocusedWindow with no focused window) can stall; never let a probe hang.
function withTimeout(promise, ms, fallback) {
  return Promise.race([promise, new Promise(function (r) { setTimeout(function () { r(fallback); }, ms); })]);
}
const TIMEOUT = {timeout: true};

async function probe() {
  const all = await withTimeout(chrome.tabs.query({}), 2000, []);
  const cur = await withTimeout(chrome.tabs.query({active: true, currentWindow: true}), 2000, []);
  const lastFocused = await withTimeout(chrome.tabs.query({active: true, lastFocusedWindow: true}), 2000, []);
  const wins = await withTimeout(chrome.windows.getAll({populate: false}), 2000, []);
  return {
    all: all.map(function (t) { return {id: t.id, windowId: t.windowId, url: t.url, active: t.active, title: t.title}; }),
    cur: cur.map(function (t) { return {id: t.id, url: t.url}; }),
    lastFocused: lastFocused.map(function (t) { return {id: t.id, url: t.url}; }),
    wins: wins.map(function (w) { return {id: w.id, type: w.type, focused: w.focused}; }),
    log: log.slice(-50)
  };
}
self.probe = probe;
self.sendToTab = async function (tabId) {
  try { return await withTimeout(chrome.tabs.sendMessage(tabId, {type: 'ping-cs'}), 3000, TIMEOUT); } catch (e) { return 'ERR ' + e.message; }
};
self.exec = async function (tabId) {
  try {
    const r = await withTimeout(chrome.scripting.executeScript({target: {tabId: tabId}, func: function () { return document.title; }}), 3000, TIMEOUT);
    return r === TIMEOUT ? r : r.map(function (x) { return x.result; });
  }
  catch (e) { return 'ERR ' + e.message; }
};

// Native messaging: a port round trip (ping → echo, then ack → acked: both directions on one port) and a one-shot
// sendNativeMessage. Errors come back as {error} (e.g. "Specified native messaging host not found.").
function nativePort(host) {
  return new Promise(function (resolve) {
    let port = null;
    let settled = false;
    function done(r) {
      if (settled) return;
      settled = true;
      try { if (port) port.disconnect(); } catch (e) {}
      resolve(r);
    }
    setTimeout(function () { done({error: 'timeout'}); }, 8000);
    try { port = chrome.runtime.connectNative(host); } catch (e) { done({error: e.message}); return; }
    port.onMessage.addListener(function (m) {
      if (m.echo !== undefined) port.postMessage({ack: m.echo});
      else if (m.acked !== undefined) done(m);
    });
    port.onDisconnect.addListener(function () {
      const e = chrome.runtime.lastError;
      done({error: e ? e.message : 'disconnected'});
    });
    port.postMessage({ping: 'port'});
  });
}
async function nativeOneShot(host) {
  try { return await withTimeout(chrome.runtime.sendNativeMessage(host, {ping: 'one-shot'}), 8000, {error: 'timeout'}); }
  catch (e) { return {error: e.message}; }
}

chrome.runtime.onMessage.addListener(function (msg, sender, sendResponse) {
  if (msg.type === 'native-request' && typeof msg.host === 'string') {
    (async function () {
      const port = await nativePort(msg.host);
      const oneShot = await nativeOneShot(msg.host);
      sendResponse({id: chrome.runtime.id, port: port, oneShot: oneShot});
    })();
    return true;
  }
  if (msg.type === 'cs-hello') {
    if (msg.origin && /^https?:\/\/(127\.0\.0\.1|localhost)(:\d+)?$/.test(msg.origin)) {
      fixtureOrigin = msg.origin;
      chrome.storage.local.set({fixtureOrigin: msg.origin});
    }
    rec({ev: 'cs-hello', tabId: sender.tab && sender.tab.id, windowId: sender.tab && sender.tab.windowId, url: msg.url});
    sendResponse({tabId: sender.tab && sender.tab.id, windowId: sender.tab && sender.tab.windowId});
    return false;
  }
  if (msg.type === 'busy') {
    // quit-stress: the worker is running when the app quits: a storage write every 20 ms for |ms| (at most 120 s) and a
    // fetch to the fixture server's /hang, which never answers.
    const until = Date.now() + Math.min(Number(msg.ms) || 60000, 120000);
    (function tick() {
      chrome.storage.local.set({busyTick: Date.now()});
      if (Date.now() < until) setTimeout(tick, 20);
    })();
    if (fixtureOrigin) fetch(fixtureOrigin + '/hang').catch(function () {});
    sendResponse({busy: true, workerStarted: workerStarted, fetching: !!fixtureOrigin});
    return false;
  }
  if (msg.type === 'discard-tab') {
    // chrome.tabs.discard on the asking page's own tab: Dew alone frees pages (patch 0009), so Chrome refuses.
    const tabId = sender.tab && sender.tab.id;
    chrome.tabs.discard(tabId).then(function (t) { sendResponse({tabId: tabId, discarded: !!(t && t.discarded)}); },
                                    function (e) { sendResponse({tabId: tabId, error: e.message}); });
    return true;
  }
  if (msg.type === 'set-popup' && typeof msg.popup === 'string') {
    // The action's popup for the asking page only ('' = none: a click runs action.onClicked).
    const tabId = sender.tab && sender.tab.id;
    chrome.action.setPopup({tabId: tabId, popup: msg.popup}).then(function () { sendResponse({tabId: tabId, popup: msg.popup}); },
                                                                  function (e) { sendResponse({error: e.message}); });
    return true;
  }
  if (msg.type === 'open-popup') {
    // chrome.action.openPopup(): Chrome refused it in Dew ("Cannot show popup for an inactive window"); patch 0017
    // asks Dew, which shows its own popup for the page in front.
    chrome.action.openPopup().then(function () { sendResponse({opened: true}); }, function (e) { sendResponse({error: e.message}); });
    return true;
  }
  if (msg.type === 'window-types') {
    // What the worker is told about window types (patch 0064: Dew's pages are normal windows; its hosted popups aren't):
    // the asking page's window, the normal ones, the last focused normal one, tabs in normal windows, and the type of
    // each window showing this extension's own popup.
    (async function () {
      const windowId = sender.tab && sender.tab.windowId;
      const r = {windowId: windowId, tabId: sender.tab && sender.tab.id};
      try { r.type = (await chrome.windows.get(windowId)).type; } catch (e) { r.type = 'ERR ' + e.message; }
      try { r.normal = (await chrome.windows.getAll({windowTypes: ['normal']})).map(function (w) { return w.id; }); } catch (e) { r.normal = 'ERR ' + e.message; }
      try { r.lastFocusedNormal = (await chrome.windows.getLastFocused({windowTypes: ['normal']})).id; } catch (e) { r.lastFocusedNormal = 'ERR ' + e.message; }
      try { r.normalTabs = (await chrome.tabs.query({windowType: 'normal'})).map(function (t) { return t.id; }); } catch (e) { r.normalTabs = 'ERR ' + e.message; }
      const popup = chrome.runtime.getURL('popup.html');
      const all = await chrome.windows.getAll({populate: true});
      r.popupWindows = all.filter(function (w) { return (w.tabs || []).some(function (t) { return (t.url || '').startsWith(popup); }); })
        .map(function (w) { return {id: w.id, type: w.type}; });
      sendResponse(r);
    })();
    return true;
  }
  if (msg.type === 'tab-op' && typeof msg.op === 'string') {
    // An extension moving the asking page's tab, or adding one beside it (Chromium patch 0089): into a normal window
    // it makes (move-to-window, with msg.url), to index 1 of its own window (move-index), into a window of its own
    // (window-from-tab), a new tab asked for in its window (create-in-window, msg.url), a copy of it (duplicate) and a
    // group of it with a tab of one normal window, made in another (group-across, msg.url).
    // Where the tab was and is, as Chrome has it, and the API's error if any.
    (async function () {
      const tabId = sender.tab && sender.tab.id;
      async function where() {
        try {
          const t = await chrome.tabs.get(tabId);
          const w = await chrome.windows.get(t.windowId, {populate: true});
          return {windowId: t.windowId, index: t.index, windowType: w.type, windowTabs: (w.tabs || []).length};
        } catch (e) { return {error: e.message}; }
      }
      const r = {op: msg.op, tabId: tabId, before: await where()};
      try {
        if (msg.op === 'move-to-window') {
          const w = await chrome.windows.create({url: msg.url, focused: false});
          r.madeWindowId = w.id;
          r.result = await chrome.tabs.move(tabId, {windowId: w.id, index: -1});
        } else if (msg.op === 'move-index') {
          r.result = await chrome.tabs.move(tabId, {index: 1});
        } else if (msg.op === 'window-from-tab') {
          const w = await chrome.windows.create({tabId: tabId, focused: false});
          r.madeWindowId = w.id;
          r.result = {windowId: w.id, type: w.type};
        } else if (msg.op === 'create-in-window') {
          const t = await chrome.tabs.create({windowId: r.before.windowId, url: msg.url, active: false});
          r.result = {id: t.id, windowId: t.windowId};
        } else if (msg.op === 'group-across') {
          // tabs.group of a tab in a normal window A and the asking page's tab into another normal window B: refused
          // as a whole, so A's tab stays in A (`other`).
          const a = await chrome.windows.create({url: msg.url, focused: false});
          const b = await chrome.windows.create({url: msg.url, focused: false});
          r.madeWindowId = a.id;
          const aTab = a.tabs[0].id;
          try {
            r.result = await chrome.tabs.group({tabIds: [aTab, tabId], createProperties: {windowId: b.id}});
          } catch (e) {
            r.error = e.message;
          }
          const t = await chrome.tabs.get(aTab);
          r.other = {windowId: t.windowId, madeWindowId: a.id};
        } else if (msg.op === 'duplicate') {
          const t = await chrome.tabs.duplicate(tabId);
          r.result = t ? {id: t.id, windowId: t.windowId} : null;
        } else {
          r.error = 'unknown op';
        }
      } catch (e) {
        r.error = e.message;
      }
      r.after = await where();
      sendResponse(r);
    })();
    return true;
  }
  if (msg.type === 'open-tab' && typeof msg.url === 'string') {
    // chrome.tabs.create from the extension: Chrome creates the tab itself (keyboard E2E: Chrome-created tabs). An empty
    // url is Chrome's own blank tab (tabs.create({})).
    (msg.url === '' ? chrome.tabs.create({}) : chrome.tabs.create({url: msg.url}))
      .then(function (t) { sendResponse({tabId: t.id}); }, function (e) { sendResponse({error: e.message}); });
    return true;
  }
  if (msg.type === 'update-tab' && typeof msg.tabId === 'number' && typeof msg.url === 'string') {
    // chrome.tabs.update of one of its tabs to an address (dew pages E2E: DevTools' front end, which Chromium refuses).
    chrome.tabs.update(msg.tabId, {url: msg.url}).then(function (t) { sendResponse({tabId: t.id}); },
                                                      function (e) { sendResponse({error: e.message}); });
    return true;
  }
  if (msg.type === 'tab-url' && typeof msg.tabId === 'number') {
    // The address Chrome has for one of its tabs (dew pages E2E: the tab an extension made keeps its id).
    chrome.tabs.get(msg.tabId).then(function (t) { sendResponse({tabId: t.id, url: t.url, pendingUrl: t.pendingUrl || null}); },
                                    function (e) { sendResponse({error: e.message}); });
    return true;
  }
  if (msg.type === 'menu-open') {
    // Bitwarden's inline menu: the focused field's tab must be the active tab of the "current window"
    // (tabs.query({active, windowId: WINDOW_ID_CURRENT}), its ciphers are loaded for that tab only), the frame is looked
    // up with webNavigation, and the top frame is told to add the menu's extension iframe.
    (async function () {
      const tabId = sender.tab && sender.tab.id;
      const current = await withTimeout(chrome.tabs.query({active: true, windowId: chrome.windows.WINDOW_ID_CURRENT}), 2000, []);
      const lastFocused = await withTimeout(chrome.tabs.query({active: true, lastFocusedWindow: true}), 2000, []);
      let frame = null;
      try { frame = await withTimeout(chrome.webNavigation.getFrame({tabId: tabId, frameId: sender.frameId || 0}), 2000, TIMEOUT); } catch (e) { frame = 'ERR ' + e.message; }
      let appended = null;
      try { appended = await withTimeout(chrome.tabs.sendMessage(tabId, {type: 'menu-append'}, {frameId: 0}), 3000, TIMEOUT); } catch (e) { appended = 'ERR ' + e.message; }
      if (appended === 'present' && menuPorts[tabId]) positionMenu(menuPorts[tabId]);
      const r = {senderTabId: tabId, currentTabId: current[0] ? current[0].id : null, lastFocusedTabId: lastFocused[0] ? lastFocused[0].id : null,
                 frame: frame && frame.url ? {parentFrameId: frame.parentFrameId} : frame, appended: appended,
                 worker: workerStarted};
      report('menu', r);
      sendResponse(r);
    })();
    return true;
  }
  if (msg.type === 'open-window' && typeof msg.url === 'string') {
    // chrome.windows.create popup window, like a password manager's passkey / unlock window.
    chrome.windows.create({url: msg.url, type: 'popup', width: 400, height: 600}).then(function (w) {
      chrome.storage.local.set({openedWindowId: w.id});
      sendResponse({windowId: w.id});
    }, function (e) { sendResponse({error: e.message}); });
    return true;
  }
  if (msg.type === 'bw-unlock') {
    // Bitwarden's inline menu "Unlock account", as bitwarden/clients main runs it (overlay.background.ts unlockVault ->
    // auth-popout-window.ts openUnlockPopout -> browser-popup-utils.ts openPopout), each step's result recorded:
    // 1. tabs.query({windowType: 'popup'}); windows.remove (not awaited) of those whose URL is exactly
    //    popup/index.html#/lock or #/login (a popout's URL has a query, so this never matches one);
    // 2. windows.get(sender's window, {populate}) in callback form: an error resolves undefined, then `.left` throws;
    // 3. isSingleActionPopoutOpen: tabs.query({url: popup/index.html*}) with singleActionPopout=auth_unlockExtension:
    //    windows.update(that window, {focused, width, height, top, left}) and stop, no new window;
    // 4. windows.create({type: 'popup', focused: true, width: 380, height: 630, left, top, url}).
    (async function () {
      const key = 'auth_unlockExtension';
      const page = chrome.runtime.getURL('unlock.html');
      const exact = new Set([page + '#/lock', page + '#/login']);
      const r = {senderTabId: sender.tab ? sender.tab.id : null, senderWindowId: sender.tab ? sender.tab.windowId : null,
                 frameId: sender.frameId, steps: []};
      function step(name, v) { r.steps.push(Object.assign({step: name}, v)); }
      function done(result) { r.result = result; report('bwunlock', r); sendResponse(r); }
      function cb(fn) { return new Promise(function (res) { fn(function (v) { res({v: v, err: chrome.runtime.lastError ? chrome.runtime.lastError.message : null}); }); }); }
      try {
        const popups = await chrome.tabs.query({windowType: 'popup'});
        const old = popups.filter(function (t) { return exact.has(t.url); });
        step('tabs.query(popup)', {tabs: popups.map(function (t) { return {id: t.id, windowId: t.windowId, unlockPopout: !!(t.url && t.url.indexOf('singleActionPopout=' + key) >= 0)}; }),
                                   exactMatches: old.length});
        old.forEach(function (t) { chrome.windows.remove(t.windowId); });
      } catch (e) { step('tabs.query(popup)', {error: e.message}); }
      let w = null;
      if (!r.senderWindowId) {
        const g = await cb(function (k) { chrome.windows.getCurrent({populate: true}, k); });
        w = g.v; step('windows.getCurrent', {err: g.err, got: !!w});
      } else {
        const g = await withTimeout(cb(function (k) { chrome.windows.get(r.senderWindowId, {populate: true}, k); }), 3000, {v: undefined, err: 'timeout'});
        w = g.v;
        step('windows.get(sender)', w ? {id: w.id, type: w.type, state: w.state, focused: w.focused, left: w.left, top: w.top, width: w.width, height: w.height, tabs: (w.tabs || []).length, err: g.err}
                                      : {value: String(w), err: g.err});
      }
      if (!w) { done('threw before windows.create (senderWindow undefined)'); return; }
      const opts = {type: 'popup', focused: true, width: 380, height: 630,
                    left: w.left + w.width - 380 - 15, top: w.top + 90,
                    url: page + '?uilocation=popout&singleActionPopout=' + key + '#/lock'};
      const open = (await chrome.tabs.query({url: page + '*'})).filter(function (t) { return t.url.indexOf('singleActionPopout=' + key) >= 0; });
      step('isSingleActionPopoutOpen', {open: open.map(function (t) { return {tabId: t.id, windowId: t.windowId}; })});
      if (open.length) {
        const t = open.shift();
        const u = await withTimeout(cb(function (k) { chrome.windows.update(t.windowId, {focused: true, width: opts.width, height: opts.height, top: opts.top, left: opts.left}, k); }), 3000, {v: null, err: 'timeout'});
        step('windows.update(existing)', {windowId: t.windowId, err: u.err, focused: u.v ? u.v.focused : null, state: u.v ? u.v.state : null});
        open.forEach(function (x) { chrome.windows.remove(x.windowId); });
        r.existingWindowId = t.windowId;
        done('focused existing ' + t.windowId + ', no new window');
        return;
      }
      const c = await withTimeout(cb(function (k) { chrome.windows.create(opts, k); }), 5000, {v: null, err: 'timeout'});
      if (!c.v) { step('windows.create', {err: c.err}); done('create failed'); return; }
      step('windows.create', {id: c.v.id, type: c.v.type, focused: c.v.focused, left: c.v.left, top: c.v.top, width: c.v.width, height: c.v.height, err: c.err});
      chrome.storage.local.set({openedWindowId: c.v.id});
      r.windowId = c.v.id;
      done('created ' + c.v.id);
    })();
    return true;
  }
  if (msg.type === 'bw-popouts') {
    // What Bitwarden would find next time: its popout tabs Chrome still has, and their windows.
    (async function () {
      const page = chrome.runtime.getURL('unlock.html');
      const tabs = (await chrome.tabs.query({url: page + '*'}));
      const wins = await chrome.windows.getAll({populate: false});
      sendResponse({popouts: tabs.map(function (t) { return {tabId: t.id, windowId: t.windowId}; }),
                    windows: wins.map(function (x) { return {id: x.id, type: x.type, focused: x.focused, state: x.state}; })});
    })();
    return true;
  }
  if (msg.type === 'resize-window') {
    // The extension resizes the window it opened (chrome.windows.update), as a password manager's window grows.
    chrome.storage.local.get('openedWindowId').then(function (s) {
      if (s.openedWindowId === undefined) { sendResponse({error: 'no window'}); return; }
      return chrome.windows.update(s.openedWindowId, {width: msg.width, height: msg.height}).then(function (w) {
        sendResponse({width: w.width, height: w.height});
      });
    }).catch(function (e) { sendResponse({error: e.message}); });
    return true;
  }
  if (msg.type === 'window-bounds') {
    chrome.storage.local.get('openedWindowId').then(function (s) {
      sendResponse({supported: !!(chrome.windows && chrome.windows.onBoundsChanged),
                    bounds: windowBounds.filter(function (b) { return b.id === s.openedWindowId; })});
    });
    return true;
  }
  if (msg.type === 'close-window') {
    // The extension closes the window it opened (chrome.windows.remove, not the page's window.close()).
    chrome.storage.local.get('openedWindowId').then(function (s) {
      if (s.openedWindowId === undefined) { sendResponse({error: 'no window'}); return; }
      return chrome.windows.remove(s.openedWindowId).then(function () { sendResponse({closed: s.openedWindowId}); });
    }).catch(function (e) { sendResponse({error: e.message}); });
    return true;
  }
  if (msg.type === 'set-action') {
    // What a toolbar button shows (Bitwarden's locked icon and login count, Video Speed Controller's off icon): an icon
    // drawn in one color (imageData at 16 and 32 px), badge text and colors, for the asking tab (scope 'tab') or as
    // the default for every tab ('global'). A missing field is left as it is; icon 'manifest' goes back to the
    // manifest's icon (setIcon with its paths). Each call is bounded: a hang answers with the call that hung.
    (async function () {
      const details = msg.scope === 'tab' ? {tabId: sender.tab && sender.tab.id} : {};
      async function call(name, promise) {
        const r = await withTimeout(promise, 3000, TIMEOUT);
        if (r === TIMEOUT) throw new Error(name + ' did not answer');
        return r;
      }
      try {
        if (msg.icon === 'manifest') {
          await call('setIcon', chrome.action.setIcon(Object.assign({path: {16: 'icon16.png', 32: 'icon32.png'}}, details)));
        } else if (typeof msg.icon === 'string') {
          const imageData = {};
          for (const size of [16, 32]) {
            const canvas = new OffscreenCanvas(size, size);
            const g = canvas.getContext('2d');
            g.fillStyle = msg.icon;
            g.fillRect(0, 0, size, size);
            imageData[size] = g.getImageData(0, 0, size, size);
          }
          await call('setIcon', chrome.action.setIcon(Object.assign({imageData: imageData}, details)));
        }
        if (typeof msg.badge === 'string') await call('setBadgeText', chrome.action.setBadgeText(Object.assign({text: msg.badge}, details)));
        if (msg.color) await call('setBadgeBackgroundColor', chrome.action.setBadgeBackgroundColor(Object.assign({color: msg.color}, details)));
        if (msg.textColor) await call('setBadgeTextColor', chrome.action.setBadgeTextColor(Object.assign({color: msg.textColor}, details)));
        const read = msg.scope === 'tab' ? {tabId: details.tabId} : {};
        sendResponse({tabId: details.tabId || null, badge: await call('getBadgeText', chrome.action.getBadgeText(read))});
      } catch (e) {
        sendResponse({error: e.message});
      }
    })();
    return true;
  }
  if (msg.type === 'probe-request') {
    (async function () {
      const p = await probe();
      const tabId = sender.tab && sender.tab.id;
      p.sender = {tabId: tabId, windowId: sender.tab && sender.tab.windowId};
      if (tabId !== undefined) { p.sendToTab = await self.sendToTab(tabId); p.exec = await self.exec(tabId); }
      report('probe', p);
      sendResponse(p);
    })();
    return true;
  }
  return false;
});
