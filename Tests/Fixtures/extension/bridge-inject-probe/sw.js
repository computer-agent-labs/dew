// A click injects inject.js into the page; its message back is kept for the test.
chrome.action.onClicked.addListener((tab) => {
  chrome.scripting.executeScript({ target: { tabId: tab.id }, files: ['inject.js'] }).catch(
    (error) => chrome.storage.local.set({ injected: 'error: ' + error.message }));
});
chrome.runtime.onMessage.addListener((m, sender, reply) => {
  if (m && m.injected) {
    chrome.storage.local.set({ injected: { title: m.injected, tabUrl: sender.tab ? sender.tab.url : null } }).then(() => reply({ ok: true }));
    return true;
  }
});
