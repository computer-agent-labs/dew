// A click: does what the page's `data-bef-ask` says, and leaves the answer in its `data-bef-answer`.
const CSS = 'body { outline: 4px solid rgb(4, 5, 6) !important; }';
// Names the frame it runs in (the page hears of it too, so a frame whose answer Chromium leaves out still shows), and in
// the extension's world asks the worker who it is there.
const visit = async (world) => {
  const name = window === top ? 'top' : location.protocol === 'blob:' ? 'blob' : new URLSearchParams(location.search).get('k') || (location.pathname.endsWith('/every-frame.html') ? 'written' : location.href);
  top.postMessage({ befRan: world + ' ' + name }, '*');
  const said = world === 'ISOLATED' ? await chrome.runtime.sendMessage({ visit: name }) : null;
  return { name, sender: said, outline: getComputedStyle(document.body).outlineColor };
};
const run = (target, world) => chrome.scripting.executeScript({ target, world, func: visit, args: [world] }).then(
  (results) => ({ frames: results.map((r) => Object.assign({ frameId: r.frameId, documentId: r.documentId || null }, r.result)) }),
  (error) => ({ error: error.message }));

const answer = async (tabId, ask) => {
  const target = Object.assign({ tabId }, ask.frameIds ? { frameIds: ask.frameIds } : ask.documentIds ? { documentIds: ask.documentIds } : { allFrames: true });
  switch (ask.op) {
    case 'script': return run(target, ask.world);
    case 'insertCSS': case 'removeCSS':
      return chrome.scripting[ask.op]({ target, css: CSS }).then(() => ({ done: true }), (error) => ({ error: error.message }));
    case 'frames': return { frames: await chrome.webNavigation.getAllFrames({ tabId }) };
  }
};
chrome.action.onClicked.addListener(async (tab) => {
  const target = { tabId: tab.id };
  const [{ result }] = await chrome.scripting.executeScript({ target, func: () => document.documentElement.dataset.befAsk });
  const value = await answer(tab.id, JSON.parse(result)).catch((error) => ({ error: String(error) }));
  await chrome.scripting.executeScript({ target, args: [JSON.stringify(value)],
    func: (text) => { document.documentElement.dataset.befAnswer = text; } });
});
chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (message && message.visit) reply({ frameId: sender.frameId, documentId: sender.documentId || null });
});
