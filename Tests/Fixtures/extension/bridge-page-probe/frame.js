// Were the worker's tab messages to reach this frame (they mustn't: they're for content scripts), it would say so.
chrome.runtime.onMessage.addListener((m, sender, reply) => { if (m && m.whoami) { reply('extension frame'); } return false; });
chrome.runtime.onConnect.addListener((port) => { if (port.name === 'who') port.postMessage('extension frame'); });
// On its page's word, a port the worker keeps posting on ('nav'): what its page must never read once it puts a document
// of its own in this frame.
addEventListener('message', (e) => {
  if (!e.data || !e.data.bppNavPort) return;
  const port = chrome.runtime.connect({ name: 'nav' });
  port.onMessage.addListener((m) => { if (m.tick === 1) parent.postMessage({ bppNavReady: e.data.bppNavPort }, '*'); });
});
// The extension's own page in a page's frame (as a password manager's inline menu): what it reaches, told to the page.
(async () => {
  const out = { shim: typeof globalThis.__dewBridge, connectNative: typeof chrome.runtime.connectNative,
                sendNativeMessage: typeof chrome.runtime.sendNativeMessage, id: chrome.runtime.id };
  const step = async (name, fn) => { try { out[name] = await fn(); } catch (e) { out[name] = { error: String((e && e.message) || e) }; } };
  await step('ping', () => chrome.runtime.sendMessage({ ping: 9 }));
  await step('set', () => chrome.storage.local.set({ k: 'from-frame' }).then(() => true));
  // What Chromium's worker was told of this frame as the ping's sender.
  await step('sender', () => chrome.runtime.sendMessage({ senderinfo: true }));
  // An extension page's storage, not a content script's: the session area without opening it to content scripts.
  await step('session', () => chrome.storage.session.set({ s: 'frame' }).then(() => chrome.storage.session.get('s')).then((r) => r.s));
  await step('port', () => new Promise((resolve) => {
    const port = chrome.runtime.connect({ name: 'echo' });
    port.onMessage.addListener((m) => { resolve(m); port.disconnect(); });
    port.postMessage({ hi: 'frame' });
  }));
  await step('tab', () => chrome.tabs.getCurrent().then((t) => (t ? t.id : null)));
  await step('portSender', () => new Promise((resolve) => {
    const port = chrome.runtime.connect({ name: 'senderinfo' });
    port.onMessage.addListener((m) => { resolve(m); port.disconnect(); });
  }));
  parent.postMessage({ bppOwnFrame: out }, '*');
})();
