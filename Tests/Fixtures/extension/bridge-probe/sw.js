// The webNavigation events of the tab's frames, as the worker gets them, in order (`nav`).
const navEvents = [];
for (const name of ['onBeforeNavigate', 'onCommitted', 'onDOMContentLoaded', 'onCompleted']) {
  chrome.webNavigation[name].addListener((d) => {
    navEvents.push({ event: name, frameId: d.frameId, parentFrameId: d.parentFrameId, url: d.url, documentId: d.documentId || null,
      parentDocumentId: d.parentDocumentId || null });
  });
}
// What the worker was told about the sender, with a storage read; and a message sent back to the sender's tab, its
// answer kept in storage for the test to read.
chrome.runtime.onMessage.addListener((m, sender, reply) => {
  if (m && m.ping !== undefined) {
    chrome.storage.local.get('k').then((r) => reply({
      pong: m.ping, tab: sender.tab ? sender.tab.id : null, tabUrl: sender.tab ? sender.tab.url : null,
      frameId: sender.frameId, documentId: sender.documentId || null, url: sender.url || null,
      origin: sender.origin || null, id: sender.id || null, k: r.k === undefined ? null : r.k,
    }));
    return true;
  }
  if (m && m.frames) {
    chrome.webNavigation.getAllFrames({ tabId: sender.tab.id }).then((frames) => reply({ frames }), (e) => reply({ error: String(e) }));
    return true;
  }
  if (m && m.getFrame) {
    chrome.webNavigation.getFrame(Object.assign({ tabId: sender.tab.id }, m.getFrame)).then((frame) => reply({ frame }), (e) => reply({ error: String(e) }));
    return true;
  }
  if (m && m.nav) { reply({ events: navEvents }); return true; }
  if (m && m.state) {
    // What an extension sets up at run time (rules, a ruleset turned on, a static rule turned off, a registered content
    // script), or takes back.
    const on = m.state === 'on';
    const block = (id, what) => ({ id, priority: 1, action: { type: 'block' },
                                   condition: { urlFilter: 'dew-state=' + what, resourceTypes: ['xmlhttprequest'] } });
    (async () => {
      await chrome.declarativeNetRequest.updateDynamicRules({ removeRuleIds: [1], addRules: on ? [block(1, 'dynamic')] : [] });
      await chrome.declarativeNetRequest.updateSessionRules({ removeRuleIds: [2], addRules: on ? [block(2, 'session')] : [] });
      await chrome.declarativeNetRequest.updateEnabledRulesets(on ? { enableRulesetIds: ['later'] } : { disableRulesetIds: ['later'] });
      await chrome.declarativeNetRequest.updateStaticRules(on ? { rulesetId: 'base', disableRuleIds: [1] } : { rulesetId: 'base', enableRuleIds: [1] });
      if ((await chrome.scripting.getRegisteredContentScripts()).length) await chrome.scripting.unregisterContentScripts();
      if (on) await chrome.scripting.registerContentScripts([{ id: 'registered', matches: ['<all_urls>'], js: ['registered.js'] }]);
      return { ok: true };
    })().then(reply, (e) => reply({ error: String((e && e.message) || e) }));
    return true;
  }
  if (m && m.tabCall) {
    // A tab call on the sender's tab (a stand-in: the app does it to its page), or on the tab at `onUrl` (a normal tab);
    // its outcome kept for the test.
    const run = async () => {
    const id = m.onUrl ? ((await chrome.tabs.query({})).find((t) => t.url === m.onUrl) || {}).id : sender.tab.id;
    const calls = {
      navigate: () => chrome.tabs.update(id, { url: m.url }),
      activate: () => chrome.tabs.update(id, { active: true }),
      mute: () => chrome.tabs.update(id, { muted: true }),
      reload: () => chrome.tabs.reload(id, { bypassCache: true }),
      back: () => chrome.tabs.goBack(id),
      forward: () => chrome.tabs.goForward(id),
      duplicate: () => chrome.tabs.duplicate(id),
      discard: () => chrome.tabs.discard(id),
      get: () => chrome.tabs.get(id),
      // A discard with no tab named (Chrome picks the least important tab; a hidden stand-in would be first).
      discardAny: () => chrome.tabs.discard(),
    };
    return calls[m.tabCall]().then(
      (tab) => chrome.storage.local.set({ tabCall: { ok: true, id: tab ? tab.id : null, url: tab ? tab.url : null,
                                                     autoDiscardable: tab ? tab.autoDiscardable : null,
                                                     muted: tab && tab.mutedInfo ? tab.mutedInfo.muted : null, of: id } }),
      (error) => chrome.storage.local.set({ tabCall: { error: error.message } }));
    };
    run();
    reply({ ok: true });
    return;
  }
  if (m && m.exec) {
    // scripting.executeScript on the sender's tab (a stand-in: the app runs it on its page).
    chrome.scripting.executeScript({ target: { tabId: sender.tab.id }, func: (a, b) => a + b, args: [2, 3] }).then(
      (results) => chrome.storage.local.set({ exec: results }),
      (error) => chrome.storage.local.set({ exec: 'error: ' + error.message }));
    reply({ ok: true });
    return;
  }
  if (m && (m.css || m.uncss)) {
    const call = m.css ? chrome.scripting.insertCSS : chrome.scripting.removeCSS;
    call({ target: { tabId: sender.tab.id }, css: 'body { color: rgb(1, 2, 3); }' }).then(
      () => chrome.storage.local.set({ [m.css ? 'css' : 'uncss']: 'ok' }),
      (error) => chrome.storage.local.set({ [m.css ? 'css' : 'uncss']: 'error: ' + error.message }));
    reply({ ok: true });
    return;
  }
  if (m && m.capture) {
    chrome.tabs.captureVisibleTab(sender.tab.windowId, { format: 'png' }).then(
      (url) => chrome.storage.local.set({ capture: url.slice(0, 22) }),
      (error) => chrome.storage.local.set({ capture: 'error: ' + error.message }));
    reply({ ok: true });
    return;
  }
  if (m && m.normalHello) {
    chrome.storage.local.set({ normalTab: sender.tab.id }).then(() => reply({ ok: true }));
    return true;
  }
  if (m && m.normal) {
    // A normal tab (a page in Chromium) takes Chromium's own path: its content script answers, executeScript runs there.
    chrome.storage.local.get('normalTab').then(async ({ normalTab }) => {
      const result = {};
      try { result.answer = await chrome.tabs.sendMessage(normalTab, { hello: true }); } catch (e) { result.answer = 'error: ' + e.message; }
      try { result.exec = (await chrome.scripting.executeScript({ target: { tabId: normalTab }, func: () => 'ran in Chromium' }))[0].result; } catch (e) { result.exec = 'error: ' + e.message; }
      await chrome.storage.local.set({ normal: result });
    });
    reply({ ok: true });
    return;
  }
  if (m && m.execFrame) {
    // executeScript aimed at one frame of the stand-in's page, by frame id or document id.
    const target = m.documentId ? { tabId: sender.tab.id, documentIds: [m.documentId] } : { tabId: sender.tab.id, frameIds: [m.execFrame] };
    chrome.scripting.executeScript({ target, func: () => location.href }).then(
      (results) => chrome.storage.local.set({ execFrame: results }),
      (error) => chrome.storage.local.set({ execFrame: 'error: ' + error.message }));
    reply({ ok: true });
    return;
  }
  if (m && m.push) {
    chrome.tabs.sendMessage(sender.tab.id, { push: m.push }, { frameId: m.frameId || 0 }).then(
      (answer) => chrome.storage.local.set({ pushed: answer === undefined ? null : answer }),
      (error) => chrome.storage.local.set({ pushed: 'error: ' + error.message }));
    reply({ ok: true });
  }
});
