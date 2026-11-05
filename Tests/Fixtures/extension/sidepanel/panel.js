// Test hooks: the page in front as this panel sees it ("current window"), open/close for a page, the events.
const own = new URLSearchParams(location.search).get('own');
document.getElementById('title').textContent = own ? `Panel of page ${own}` : 'Default panel';
window.__current = async () => {
  const [tab] = await chrome.tabs.query({active: true, currentWindow: true});
  const self = await chrome.tabs.getCurrent();
  const win = await chrome.windows.getCurrent();
  return {id: tab ? tab.id : null, url: tab ? tab.url : null, windowId: tab ? tab.windowId : null, currentWindow: win ? win.id : null,
          self: self === undefined ? null : self.id};
};
window.__openFor = (tabId, path) => {
  chrome.sidePanel.setOptions({tabId, path, enabled: true});
  return chrome.sidePanel.open({tabId}).then(() => 'ok', e => String(e && e.message));
};
window.__closeFor = tabId => chrome.sidePanel.close({tabId}).then(() => 'ok', e => String(e && e.message));
window.__events = () => chrome.storage.local.get({events: []}).then(r => r.events);
const show = () => window.__current().then(t => { document.getElementById('tab').textContent = `For: ${t.url || '-'}`; });
show();
chrome.tabs.onActivated.addListener(show);
chrome.windows.onFocusChanged.addListener(show);
