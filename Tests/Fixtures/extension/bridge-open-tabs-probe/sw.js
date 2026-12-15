// As it installs: every open web tab gets cover.js; its result (the page's address) is handed back to the page by a second
// injection, so the page shows that the worker got it.
chrome.runtime.onInstalled.addListener(async () => {
  for (const tab of await chrome.tabs.query({})) {
    if (!tab.url || !/^https?:/.test(tab.url)) continue;
    let back;
    try {
      const results = await chrome.scripting.executeScript({ target: { tabId: tab.id }, files: ['cover.js'] });
      back = results.map((r) => r.result);
    } catch (error) {
      back = 'error: ' + error.message;
    }
    chrome.scripting.executeScript({ target: { tabId: tab.id }, func: (value) => {
      document.documentElement.dataset.botResult = JSON.stringify(value);
    }, args: [back] }).catch(() => {});
  }
});
chrome.runtime.onMessage.addListener((m, sender, reply) => {
  if (m && m.covered) {
    reply({ ok: true, tabUrl: sender.tab ? sender.tab.url : null });
  }
});
