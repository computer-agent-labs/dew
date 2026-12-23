// `start` (from page.html): the offscreen document opens `url`, from a site framed in it when `site` is given, with no size when `plain`.
let tabs = [];
chrome.tabs.onUpdated.addListener((id, change, tab) => { if (change.url) tabs.push({url: change.url, windowId: tab.windowId}); });
chrome.runtime.onMessage.addListener((m, _, reply) => {
  if (m.tabs) { reply(tabs); return; }
  if (!m.start) return;
  tabs = [];
  chrome.offscreen.closeDocument().catch(() => {})
    .then(() => chrome.offscreen.createDocument({url: 'offscreen.html', reasons: ['DOM_SCRAPING'], justification: 'test'}))
    .then(() => chrome.runtime.sendMessage({open: m.start}));
});
