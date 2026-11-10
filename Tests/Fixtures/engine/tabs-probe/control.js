// Extension page opened in a Dew tab: the self-test evaluates calls here (extension APIs, this tab = current window).
window.events = [];
window.hellos = [];
chrome.tabs.onCreated.addListener(t => events.push({ev: 'created', id: t.id, windowId: t.windowId, url: t.pendingUrl || t.url || ''}));
chrome.tabs.onRemoved.addListener((id, info) => events.push({ev: 'removed', id: id, windowId: info.windowId}));
chrome.runtime.onMessage.addListener((m, sender) => {
  if (m && m.type === 'tabs-probe-hello') hellos.push({tabId: sender.tab && sender.tab.id, windowId: sender.tab && sender.tab.windowId, url: m.url});
});
window.tabInfo = async id => { try { const t = await chrome.tabs.get(id); const w = await chrome.windows.get(t.windowId); return {id: t.id, windowId: t.windowId, url: t.pendingUrl || t.url, windowType: w.type}; } catch (e) { return {error: String(e)}; } };
window.queryHas = async id => (await chrome.tabs.query({})).some(t => t.id === id);
// Zoom set by the extension: in a Chrome tabbed window (a Chrome-created tab's) Chrome shows its zoom bubble, anchored
// in the window's location bar.
window.zoomTab = async (tabId, factor) => { try { await chrome.tabs.setZoom(tabId, factor); return String(await chrome.tabs.getZoom(tabId)); } catch (e) { return 'ERR ' + e.message; } };
// chrome.windows / chrome.tabs on a Chrome-created tab's window (no Chrome UI around its page, patch 0019): what
// extensions see and can do with it.
window.windowAPIs = async tabId => {
  try {
    const t = await chrome.tabs.get(tabId);
    const w = await chrome.windows.get(t.windowId, {populate: true});
    const queried = (await chrome.tabs.query({windowId: t.windowId})).length;
    const url = (t.pendingUrl || t.url).split('#')[0] + '#api-update';
    const u = await chrome.tabs.update(tabId, {url});
    const f = await chrome.windows.update(t.windowId, {focused: true});
    return {type: w.type, tabs: w.tabs.length, queried, updated: u.id === tabId, focused: f.id === t.windowId, state: w.state};
  } catch (e) { return {error: String(e)}; }
};
