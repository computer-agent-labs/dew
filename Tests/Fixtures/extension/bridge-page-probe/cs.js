// The page asks by window message; answers go on the root element's dataset as JSON. `chrome` is Dew's on a bridged
// WebKit page (Dew's shim, first in this list).
const out = (k, v) => { document.documentElement.dataset[k] = JSON.stringify(v === undefined ? null : v); };
const send = (m) => chrome.runtime.sendMessage(m);
const heard = [];
const kindListeners = [];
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
      chrome.storage.onChanged.addListener((changes, area) => { if (changes.k) out('bppChanged', area + ':' + (Array.isArray(changes.k.newValue) ? 'filters:' + changes.k.newValue.length : changes.k.newValue)); });
      // A port the worker opens to every frame: the top keeps it until the worker says bye.
      chrome.runtime.onConnect.addListener((port) => { port.onMessage.addListener((m) => { if (m === 'bye') port.disconnect(); }); });
      out('bppListening', true);
    } else if (d.bpp === 'listenKind') {
      // A listener on storage.onChanged ('any') or an area's onChanged: what it hears, as kind:area:value.
      const f = (changes, area) => { if (changes.k) { heard.push(d.v + ':' + (area || d.v) + ':' + changes.k.newValue); out('bppHeard', heard); } };
      kindListeners.push([d.v, f]);
      (d.v === 'any' ? chrome.storage.onChanged : chrome.storage[d.v].onChanged).addListener(f);
      out('bppListenKind', d.v);
    } else if (d.bpp === 'order') {
      // Which comes first (`rounds` times, the worker's change padded to `pad` characters): a change the worker made and
      // waited for, or the tab message it sent after; and this script's own change, or its set's answer.
      const seen = new Set();
      const f = (changes) => { if (changes.ord) seen.add(changes.ord.newValue); };
      chrome.storage.onChanged.addListener(f);
      const rounds = [];
      for (let i = 0; i < d.v.rounds; i++) {
        const tag = 'r' + i + ':' + Date.now();
        const message = new Promise((resolve) => {
          const m = (msg, sender, reply) => {
            if (!msg || msg.ordered !== tag) return false;
            chrome.runtime.onMessage.removeListener(m);
            resolve(seen.has(tag));
            reply(true);
            return false;
          };
          chrome.runtime.onMessage.addListener(m);
        });
        await send({ orderSet: { v: tag, pad: d.v.pad } });
        const changeFirst = await message;
        await chrome.storage.local.set({ ord: tag + ':own' });
        rounds.push({ changeBeforeMessage: changeFirst, changeBeforeAnswer: seen.has(tag + ':own') });
      }
      chrome.storage.onChanged.removeListener(f);
      out('bppOrder', rounds);
    } else if (d.bpp === 'unlistenAll') {
      for (const [k, f] of kindListeners) (k === 'any' ? chrome.storage.onChanged : chrome.storage[k].onChanged).removeListener(f);
      kindListeners.length = 0;
      out('bppUnlisten', true);
    } else if (d.bpp === 'listenRounds') {
      // A listener added and taken off again, `rounds` times, each held `hold` ms: what each heard of `t`, and when it was
      // added (right after addListener returned) and taken off.
      // Timers, as a page's own code waits (an off-screen page's are held back to a second or more: the rounds then take
      // longer, and the test waits on them finishing, reported round by round, not a fixed time).
      const pause = (ms) => new Promise((res) => setTimeout(res, ms));
      const rounds = [];
      for (let r = 0; r < d.v.rounds; r++) {
        await pause(40 + (r * 17) % 60);
        const got = [];
        const f = (changes) => { if (changes.t) got.push(changes.t.newValue); };
        chrome.storage.onChanged.addListener(f);
        const from = Date.now();
        await pause(d.v.hold);
        chrome.storage.onChanged.removeListener(f);
        rounds.push({ from, to: Date.now(), got });
        out('bppRoundsDone', r + 1);
      }
      out('bppRounds', rounds);
    } else if (d.bpp === 'countFlood') {
      // Every `f` change heard: how many, the distinct numbers, and when the last arrived.
      const seen = new Set();
      let count = 0;
      chrome.storage.onChanged.addListener((changes) => {
        if (!changes.f) return;
        count++; seen.add(changes.f.newValue);
        out('bppFlood', { count, distinct: seen.size, last: Date.now() });
      });
      out('bppFlood', { count: 0, distinct: 0, last: 0 });
    } else if (d.bpp === 'received') {
      // How many storage changes Dew sent this document (Dew's shim counts what it's sent).
      out('bppReceived', (globalThis.__dewBridge && globalThis.__dewBridge.received.storage) || 0);
    } else if (d.bpp === 'ping') { out('bppPong', await send({ ping: d.n }));
    } else if (d.bpp === 'frames') { out('bppFrames', await send({ frames: true }));
    } else if (d.bpp === 'set') { await chrome.storage.local.set({ k: d.v }); out('bppSet', d.v);
    } else if (d.bpp === 'get') { out('bppGet', (await chrome.storage.local.get('k')).k);
    } else if (d.bpp === 'port') {
      const port = chrome.runtime.connect({ name: 'echo' });
      port.onMessage.addListener((m) => { out('bppPort', m); port.disconnect(); });
      port.postMessage({ hi: d.v });
    } else if (['pushLater', 'pushResult', 'activeTabs', 'navState', 'whoami', 'whoconnect', 'bgSet', 'push', 'pushAll', 'connectAll', 'exec', 'execAll', 'css', 'cssCall', 'capture', 'tabs', 'lastFrame', 'badge', 'tabCall', 'navEvents', 'clearNav', 'frameCounts', 'bigSet', 'areaSet', 'burst', 'ticks', 'flood'].includes(d.bpp)) {
      if (d.bpp === 'whoami' || d.bpp === 'whoconnect') listenWho();
      if (d.bpp === 'tabCall') document.documentElement.dataset.bppSent = String(Number(document.documentElement.dataset.bppSent || 0) + 1);
      out('bpp_' + d.bpp, await send({ [d.bpp]: d.v === undefined ? true : d.v }));
    }
  } catch (e) {
    out('bppError', d.bpp + ': ' + e);
  }
});
// The top document's content script answers who it is, to a tab message or a port (the extension's own frame answers
// otherwise: it must never hear them). Set up only by the test that asks (`whoami`, `whoconnect`).
let whoListening = false;
const listenWho = () => {
  if (whoListening) return;
  whoListening = true;
  chrome.runtime.onMessage.addListener((m, sender, reply) => { if (m && m.whoami) { reply('content script'); } return false; });
  chrome.runtime.onConnect.addListener((port) => { if (port.name === 'who') port.postMessage('content script'); });
};
// A frame's own message that failed (it tells its top document, which keeps it for the test); and what a frame that
// listens for tab messages (`listenFrame=1` in its address) got, kept by its top document in order.
const frameGot = [];
window.addEventListener('message', (event) => {
  if (window === window.top && event.data && event.data.bppFrameError) out('bppFrameError', event.data.bppFrameError);
  if (window === window.top && event.data && event.data.bppFrameGot) { frameGot.push(event.data.bppFrameGot); out('bppFrameGot', frameGot); }
});
if (window !== window.top && new URLSearchParams(location.search).get('listenFrame') === '1') {
  chrome.runtime.onMessage.addListener((m, sender, reply) => {
    if (m && m.toFrame) { window.top.postMessage({ bppFrameGot: location.search + ' ' + m.toFrame }, '*'); reply(true); }
  });
}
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
