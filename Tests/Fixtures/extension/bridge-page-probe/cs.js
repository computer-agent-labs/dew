// The page asks by window message; answers go on the root element's dataset as JSON. `chrome` is Dew's on a bridged
// WebKit page (Dew's shim, first in this list).
const out = (k, v) => { document.documentElement.dataset[k] = JSON.stringify(v === undefined ? null : v); };
const send = (m) => chrome.runtime.sendMessage(m);
window.addEventListener('message', async (event) => {
  if (event.source !== window || !event.data || !event.data.bpp) return;
  const d = event.data;
  try {
    if (d.bpp === 'listen') {
      chrome.runtime.onMessage.addListener((m, sender, reply) => {
        if (m && m.fromBg) { out('bppBg', m.fromBg); reply({ got: m.fromBg }); }
        // Answered later (a message to every frame, where the others don't answer).
        if (m && m.fromBgLate) { setTimeout(() => reply({ late: m.fromBgLate, top: window === window.top }), 300); return true; }
      });
      chrome.storage.onChanged.addListener((changes, area) => { if (changes.k) out('bppChanged', area + ':' + changes.k.newValue); });
      // A port the worker opens to every frame: the top keeps it until the worker says bye.
      chrome.runtime.onConnect.addListener((port) => { port.onMessage.addListener((m) => { if (m === 'bye') port.disconnect(); }); });
      out('bppListening', true);
    } else if (d.bpp === 'ping') { out('bppPong', await send({ ping: d.n }));
    } else if (d.bpp === 'set') { await chrome.storage.local.set({ k: d.v }); out('bppSet', d.v);
    } else if (d.bpp === 'get') { out('bppGet', (await chrome.storage.local.get('k')).k);
    } else if (d.bpp === 'port') {
      const port = chrome.runtime.connect({ name: 'echo' });
      port.onMessage.addListener((m) => { out('bppPort', m); port.disconnect(); });
      port.postMessage({ hi: d.v });
    } else if (['activeTabs', 'bgSet', 'push', 'pushAll', 'connectAll', 'exec', 'execAll', 'css', 'capture', 'tabs', 'lastFrame', 'badge', 'tabCall'].includes(d.bpp)) {
      if (d.bpp === 'tabCall') document.documentElement.dataset.bppSent = String(Number(document.documentElement.dataset.bppSent || 0) + 1);
      out('bpp_' + d.bpp, await send({ [d.bpp]: d.v === undefined ? true : d.v }));
    }
  } catch (e) {
    out('bppError', d.bpp + ': ' + e);
  }
});
// A frame's own message that failed (it tells its top document, which keeps it for the test).
window.addEventListener('message', (event) => {
  if (window === window.top && event.data && event.data.bppFrameError) out('bppFrameError', event.data.bppFrameError);
});
out('bppProbe', window === window.top ? 'top' : 'frame');
// How many copies of this script run in the document, and how many tab calls they sent (a test's count).
document.documentElement.dataset.bppCopies = String(Number(document.documentElement.dataset.bppCopies || 0) + 1);
// A frame leaves a port the worker opens to every frame at once (inside its own onConnect).
if (window !== window.top) chrome.runtime.onConnect.addListener((port) => port.disconnect());
// A frame says hello to the worker as it starts, once, as an extension's content script would (the page reads what the
// worker was told: `lastFrame`; a failure goes to the top document).
if (window !== window.top) {
  send({ ping: 'frame' }).catch((e) => window.top.postMessage({ bppFrameError: String(e && e.message || e) }, '*'));
}
