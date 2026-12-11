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
