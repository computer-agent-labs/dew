// The action opens the default side panel (Chrome's toolbar would; Dew's pinned icon does the same).
chrome.sidePanel.setPanelBehavior({openPanelOnActionClick: true});

// sidePanel.onOpened / onClosed, kept for the test (read from a panel page).
// One at a time: two events at once (a page's panel and the default one closing together) would each read the list
// before the other wrote it.
let chain = Promise.resolve();
const record = (type, info) => {
  chain = chain.then(() => chrome.storage.local.get({events: []})).then(r =>
    chrome.storage.local.set({events: r.events.concat([{type, tabId: info.tabId ?? null, windowId: info.windowId, path: info.path}])}));
  return chain;
};
if (chrome.sidePanel.onOpened) chrome.sidePanel.onOpened.addListener(info => record('opened', info));
if (chrome.sidePanel.onClosed) chrome.sidePanel.onClosed.addListener(info => record('closed', info));
