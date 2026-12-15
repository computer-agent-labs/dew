// The frame its content script last spoke from, and, when the top asks, script and CSS sent to it.
let frame = null;
const ran = () => { top.postMessage({ dewScopeRanIn: location.origin }, '*'); return location.origin; };
chrome.runtime.onMessage.addListener((m, sender, reply) => {
  if (m && m.frame) { frame = { tabId: sender.tab.id, frameId: sender.frameId }; return; }
  if (!(m && m.ask)) return;
  (async () => {
    const out = { frameId: frame && frame.frameId };
    const run = (target) => chrome.scripting.executeScript({ target, func: ran })
      .then((r) => r.map((x) => (x.result === undefined ? null : x.result)), (e) => 'error: ' + e.message);
    out.byFrameId = frame ? await run({ tabId: frame.tabId, frameIds: [frame.frameId] }) : 'no frame';
    out.mainWorld = frame ? await chrome.scripting.executeScript({ target: { tabId: frame.tabId, frameIds: [frame.frameId] }, world: 'MAIN', func: ran })
      .then((r) => r.map((x) => (x.result === undefined ? null : x.result)), (e) => 'error: ' + e.message) : 'no frame';
    out.allFrames = await run({ tabId: sender.tab.id, allFrames: true });
    // The top frame in the page's world: still the page that was checked, so it runs.
    out.topMain = await chrome.scripting.executeScript({ target: { tabId: sender.tab.id }, world: 'MAIN', func: () => location.origin })
      .then((r) => r.map((x) => (x.result === undefined ? null : x.result)), (e) => 'error: ' + e.message);
    out.css = frame ? await chrome.scripting.insertCSS({ target: { tabId: frame.tabId, frameIds: [frame.frameId] }, css: 'body { outline: 5px solid rgb(9, 8, 7) !important; }' })
      .then(() => 'inserted', (e) => 'error: ' + e.message) : 'no frame';
    return out;
  })().then(reply);
  return true;
});
