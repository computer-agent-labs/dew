// The popup's current tab (over a bridged WebKit page: the page's stand-in) and a script run on it, as most extensions'
// popups do; the answer goes on the root element's dataset for the test.
(async () => {
  const out = (v) => { document.documentElement.dataset.bppPopup = JSON.stringify(v); };
  try {
    const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
    const results = await chrome.scripting.executeScript({ target: { tabId: tab.id }, func: () => document.title });
    out({ url: tab.url, id: tab.id, title: results[0] && results[0].result });
  } catch (e) {
    out({ error: String(e && e.message || e) });
  }
})();
