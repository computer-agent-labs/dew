// Which engine's worker answers: Chromium has tab groups, WebKit's extension engine doesn't.
const engine = () => (chrome.tabs && typeof chrome.tabs.group === 'function') ? 'chromium' : 'webkit';
chrome.runtime.onMessage.addListener((m, sender, reply) => {
  const tab = sender.tab || {};
  if (m && 'ping' in m && sender.frameId > 0) {
    // A frame of the page said hello: what Chromium was told about it, for the page to read.
    chrome.storage.local.set({ lastFrame: { frameId: sender.frameId, url: sender.url, tabUrl: tab.url || null, documentId: sender.documentId || null } })
      .then(() => reply({ ok: true }));
    return true;
  }
  if (m && m.lastFrame) { chrome.storage.local.get('lastFrame').then((r) => reply(r.lastFrame || null)); return true; }
  if (m && 'ping' in m) {
    chrome.storage.local.get('k').then((r) => reply({ pong: m.ping, engine: engine(), tabUrl: tab.url || null, tabId: tab.id || null,
      frameId: sender.frameId, url: sender.url || null, k: r.k === undefined ? null : r.k }));
    return true;
  }
  if (m && m.bgSet) { chrome.storage.local.set({ k: m.bgSet }).then(() => reply({ ok: true })); return true; }
  if (m && m.push) {
    chrome.tabs.sendMessage(tab.id, { fromBg: m.push }, { frameId: sender.frameId }).then(
      (answer) => reply({ answer }), (error) => reply({ error: String(error && error.message || error) }));
    return true;
  }
  // What the worker takes as the current tab: the current window's and the last-focused window's active tab.
  if (m && m.activeTabs) {
    const brief = (t) => (t ? { id: t.id, url: t.url || null } : null);
    Promise.all([chrome.tabs.query({ active: true, currentWindow: true }), chrome.tabs.query({ active: true, lastFocusedWindow: true }),
                 chrome.windows.getLastFocused({ populate: true })]).then(([current, lastFocused, w]) => reply({
      current: brief(current[0]), lastFocused: brief(lastFocused[0]), window: brief((w.tabs || []).find((t) => t.active)) }),
      (error) => reply({ error: String(error && error.message || error) }));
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
chrome.runtime.onConnect.addListener((port) => {
  port.onMessage.addListener((m) => port.postMessage({ echo: m, name: port.name }));
});
