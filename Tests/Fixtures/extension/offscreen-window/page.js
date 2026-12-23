// What became of the window the offscreen document opened: `made`, `answer`, `closed`.
window.seen = {};
chrome.runtime.onMessage.addListener((m) => { if (m.seen) Object.assign(seen, m.seen); });
window.start = (url, site, plain) => { seen = {}; chrome.runtime.sendMessage({start: {url, site, plain}}); };
window.tabsSeen = () => chrome.runtime.sendMessage({tabs: true});
